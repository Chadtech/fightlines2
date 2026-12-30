//! Finite stock, explicit crate cargo, and automatic end-of-turn replenishment.
use crate::{
    factory::{self, FactoryCargo},
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{Building, BuildingKind, ResourceKind, Scenario, Unit, UnitId, UnitKind},
    turns::ResolutionIssue,
};
use juniper::GraphQLObject;
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

pub(crate) const CITY_SUPPLY_BONUS: i32 = 1;

/// Default capacities for newly created sources; existing stocks retain their own maximum.
#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLObject)]
pub struct SupplyRules {
    pub depot_capacity: i32,
    pub crate_capacity: i32,
    pub fuel_depot_capacity: i32,
    pub fuel_drum_capacity: i32,
}

pub fn rules() -> SupplyRules {
    SupplyRules {
        depot_capacity: 768,
        crate_capacity: 256,
        fuel_depot_capacity: 4096,
        fuel_drum_capacity: 1024,
    }
}

impl SupplyRules {
    pub fn depot_capacity_for(&self, kind: ResourceKind) -> i32 {
        match kind {
            ResourceKind::Supply => self.depot_capacity,
            ResourceKind::Fuel => self.fuel_depot_capacity,
        }
    }

    pub fn cargo_capacity(&self, kind: ResourceKind) -> i32 {
        match kind {
            ResourceKind::Supply => self.crate_capacity,
            ResourceKind::Fuel => self.fuel_drum_capacity,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, GraphQLObject, Serialize, Deserialize)]
pub struct ResourceStock {
    pub current: i32,
    pub maximum: i32,
}

impl ResourceStock {
    pub fn depot(kind: ResourceKind) -> Self {
        Self {
            current: rules().depot_capacity_for(kind),
            maximum: rules().depot_capacity_for(kind),
        }
    }
}

/// A freight load whose resource identity survives loading and delivery.
#[derive(Clone, Debug, PartialEq, Eq, GraphQLObject, Serialize, Deserialize)]
pub struct CargoStock {
    pub kind: ResourceKind,
    pub current: i32,
    pub maximum: i32,
}

impl CargoStock {
    pub fn new(kind: ResourceKind, current: i32) -> Self {
        Self {
            kind,
            current,
            maximum: rules().cargo_capacity(kind),
        }
    }

    #[cfg(test)]
    fn supply(current: i32) -> Self {
        Self::new(ResourceKind::Supply, current)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, GraphQLObject, Serialize, Deserialize)]
pub struct GroundSupplyCrate {
    pub position: Coordinate,
    pub stock: CargoStock,
}

/// Successful freight handling known to the player who performed it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) enum GroundFreightChange {
    DroppedSupply(GroundSupplyCrate),
    PickedUp(Coordinate),
}

#[derive(Clone, Debug)]
pub enum BuildingLoad {
    Depot(usize),
    /// The exact reservation survives changes in the order of settlement.
    Refinery {
        fuel: i32,
    },
    Factory(FactoryCargo),
}

impl BuildingLoad {
    fn berths(&self) -> usize {
        match self {
            Self::Depot(count) => *count,
            Self::Refinery { fuel } => {
                (*fuel as usize).div_ceil(rules().fuel_drum_capacity as usize)
            }
            Self::Factory(cargo) => cargo.berths(),
        }
    }
}

#[derive(Clone, Debug, Default)]
pub enum SupplyOrder {
    #[default]
    None,
    LoadBuilding {
        position: Coordinate,
        source: BuildingLoad,
    },
    UnloadAndLoadFactory {
        position: Coordinate,
        unloads: Vec<CrateUnload>,
        cargo: FactoryCargo,
    },
    PickUpGroundFreight {
        position: Coordinate,
        kind: ResourceKind,
        building: Option<BuildingLoad>,
    },
    UnloadCrates(Vec<CrateUnload>),
    UnloadFuelAndLoadSupplies {
        position: Coordinate,
        unloads: Vec<CrateUnload>,
        load_crates: usize,
    },
}

impl SupplyOrder {
    fn required_destination(&self) -> Option<Coordinate> {
        match self {
            // A standalone depot order can load from a depot on a shortened route.
            Self::LoadBuilding {
                source: BuildingLoad::Depot(_),
                ..
            }
            | Self::None
            | Self::UnloadCrates(_) => None,
            Self::LoadBuilding { position, .. }
            | Self::PickUpGroundFreight { position, .. }
            | Self::UnloadAndLoadFactory { position, .. }
            | Self::UnloadFuelAndLoadSupplies { position, .. } => Some(*position),
        }
    }

    fn building_load(&self) -> Option<&BuildingLoad> {
        match self {
            Self::LoadBuilding { source, .. } => Some(source),
            Self::PickUpGroundFreight { building, .. } => building.as_ref(),
            _ => None,
        }
    }

    pub(crate) fn load_count(&self) -> usize {
        if let Self::UnloadFuelAndLoadSupplies { load_crates, .. } = self {
            return *load_crates;
        }
        match self.building_load() {
            Some(source @ (BuildingLoad::Depot(_) | BuildingLoad::Refinery { .. })) => {
                source.berths()
            }
            _ => 0,
        }
    }

    pub(crate) fn refinery_fuel(&self) -> Option<i32> {
        match self.building_load() {
            Some(BuildingLoad::Refinery { fuel }) => Some(*fuel),
            _ => None,
        }
    }

    pub(crate) fn ground_freight(&self) -> Option<ResourceKind> {
        match self {
            Self::PickUpGroundFreight { kind, .. } => Some(*kind),
            _ => None,
        }
    }

    pub(crate) fn factory_cargo(&self) -> Option<&FactoryCargo> {
        if let Self::UnloadAndLoadFactory { cargo, .. } = self {
            return Some(cargo);
        }
        match self.building_load() {
            Some(BuildingLoad::Factory(cargo)) => Some(cargo),
            _ => None,
        }
    }

    pub fn occupied_berths_after(&self, occupied: usize) -> usize {
        match self {
            Self::None => occupied,
            Self::LoadBuilding { source, .. } => occupied + source.berths(),
            Self::PickUpGroundFreight { building, .. } => {
                occupied + 1 + building.as_ref().map_or(0, BuildingLoad::berths)
            }
            Self::UnloadCrates(unloads) => occupied - unloads.len(),
            Self::UnloadAndLoadFactory { unloads, cargo, .. } => {
                occupied - unloads.len() + cargo.berths()
            }
            Self::UnloadFuelAndLoadSupplies {
                unloads,
                load_crates,
                ..
            } => occupied - unloads.len() + load_crates,
        }
    }
}

#[derive(Clone, Debug)]
pub struct CrateUnload {
    pub cargo_index: usize,
    pub destination: Coordinate,
}

pub fn adjacent(origin: Coordinate, destination: Coordinate) -> bool {
    (origin.x() - destination.x()).abs() + (origin.y() - destination.y()).abs() <= 1
}

pub fn occupied_berths(scenario: &Scenario, truck: &Unit) -> usize {
    truck.supply_cargo.len()
        + scenario
            .units
            .iter()
            .filter(|unit| unit.carrier_id() == Some(truck.unit_id()))
            .count()
}

pub fn legal_crate_exit(
    scenario: &Scenario,
    player_number: PlayerNumber,
    origin: Coordinate,
    exit: Coordinate,
) -> bool {
    origin != exit
        && adjacent(origin, exit)
        && scenario.map.contains(exit)
        && !scenario.units.iter().any(|unit| {
            unit.is_alive()
                && unit.player_number() != player_number
                && unit.board_position() == Some(exit)
        })
        && !scenario
            .supply_crates
            .iter()
            .any(|supply_crate| supply_crate.position == exit)
}

fn friendly_refinery(building: &Building, player: PlayerNumber) -> bool {
    building.kind == BuildingKind::Refinery
        && building.owner == Some(player)
        && !building.is_destroyed()
}

pub(crate) fn refinery_fuel_available(building: &Building, player: PlayerNumber) -> Option<i32> {
    friendly_refinery(building, player).then_some(building.stock.current)
}

pub(crate) fn refinery_fuel_at(
    scenario: &Scenario,
    position: Coordinate,
    player: PlayerNumber,
) -> Option<i32> {
    let building = scenario
        .buildings
        .iter()
        .find(|building| building.position == position)?;
    refinery_fuel_available(building, player)
}

/// Count-only orders fill the last drum up to the opening stock at this refinery.
pub(crate) fn drum_fuel(
    available: i32,
    count: i32,
    requested: Option<i32>,
) -> Result<i32, &'static str> {
    let capacity = rules().fuel_drum_capacity;
    let maximum = capacity.checked_mul(count).ok_or("too many fuel drums.")?;
    let minimum = maximum - capacity + 1;
    let fuel = requested.unwrap_or(available.min(maximum));
    if available < minimum || fuel > available {
        return Err("this refinery does not have enough fuel for these drums.");
    }
    if !(minimum..=maximum).contains(&fuel) {
        return Err("the reserved fuel must match the number of drums.");
    }
    Ok(fuel)
}

/// Competing orders alternate their player priority each turn. Actual positions
/// and stock decide success; blocked deliveries leave the cargo aboard.
pub(crate) fn resolve_orders(
    scenario: &mut Scenario,
    orders: &[(UnitId, SupplyOrder)],
    turn_number: i32,
    issues: &mut Vec<ResolutionIssue>,
) -> [Vec<GroundFreightChange>; 2] {
    let mut freight_changes = [Vec::new(), Vec::new()];
    let mut scheduled = orders.to_vec();
    scheduled.sort_by_key(|(id, _)| {
        let player_number = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == *id)
            .map(Unit::player_number);
        let preferred = if turn_number % 2 == 1 {
            PlayerNumber::Player1
        } else {
            PlayerNumber::Player2
        };
        (player_number != Some(preferred), *id)
    });
    for (id, mut order) in scheduled {
        let Some(index) = scenario.units.iter().position(|unit| {
            unit.unit_id() == id && unit.is_alive() && unit.kind() == UnitKind::Truck
        }) else {
            continue;
        };
        let Some(origin) = scenario.units[index].board_position() else {
            continue;
        };
        if order
            .required_destination()
            .is_some_and(|position| position != origin)
        {
            continue;
        }
        let player = scenario.units[index].player_number();
        let changes = &mut freight_changes[player.index()];
        // Remove from the highest slot first so input slots keep their identity.
        let unloads = match &mut order {
            SupplyOrder::UnloadCrates(unloads)
            | SupplyOrder::UnloadAndLoadFactory { unloads, .. }
            | SupplyOrder::UnloadFuelAndLoadSupplies { unloads, .. } => unloads.as_mut_slice(),
            SupplyOrder::None
            | SupplyOrder::LoadBuilding { .. }
            | SupplyOrder::PickUpGroundFreight { .. } => &mut [],
        };
        unloads.sort_by_key(|unload| std::cmp::Reverse(unload.cargo_index));
        for unload in unloads {
            if unload.cargo_index < scenario.units[index].supply_cargo.len()
                && legal_crate_exit(scenario, player, origin, unload.destination)
            {
                let stock = scenario.units[index]
                    .supply_cargo
                    .remove(unload.cargo_index);
                if stock.kind == ResourceKind::Supply && stock.current > 0 {
                    changes.push(GroundFreightChange::DroppedSupply(GroundSupplyCrate {
                        position: unload.destination,
                        stock: stock.clone(),
                    }));
                }
                scenario.supply_crates.push(GroundSupplyCrate {
                    position: unload.destination,
                    stock,
                });
            }
        }
        // A blocked exit can leave fewer berths than planned. Board factory
        // passengers first, then collect ground freight, then draw building stock.
        let occupied = occupied_berths(scenario, &scenario.units[index]);
        let truck = &mut scenario.units[index];
        let mut room = (truck.cargo_capacity() as usize).saturating_sub(occupied);
        let factory_cargo = order.factory_cargo();
        let boarded = if let Some(cargo) = factory_cargo {
            factory::load_passengers(
                truck,
                &scenario.buildings,
                &mut scenario.factory_units,
                origin,
                cargo,
                room,
                issues,
            )
        } else {
            Vec::new()
        };
        room -= boarded.len();
        // Only collect the requested resource at the actual arrival square.
        // Either player can collect ground freight, and the stock is preserved.
        if room > 0
            && let SupplyOrder::PickUpGroundFreight { kind, .. } = order
            && let Some(crate_index) = scenario.supply_crates.iter().position(|supply_crate| {
                supply_crate.position == origin && supply_crate.stock.kind == kind
            })
        {
            let supply_crate = scenario.supply_crates.remove(crate_index);
            truck.supply_cargo.push(supply_crate.stock);
            changes.push(GroundFreightChange::PickedUp(origin));
            room -= 1;
        }
        if let Some(cargo) = factory_cargo {
            factory::load_crates(
                truck,
                &scenario.buildings,
                &mut scenario.factory_crates,
                origin,
                cargo.crates.min(room),
            );
            scenario.units.extend(boarded);
            continue;
        }
        if let Some(reserved) = order.refinery_fuel() {
            let Some(refinery) = scenario.buildings.iter_mut().find(|building| {
                building.position == origin && friendly_refinery(building, player)
            }) else {
                continue;
            };
            let mut remaining = reserved.min(refinery.stock.current);
            for _ in 0..room {
                let amount = remaining.min(rules().fuel_drum_capacity);
                if amount <= 0 {
                    break;
                }
                refinery.stock.current -= amount;
                remaining -= amount;
                truck
                    .supply_cargo
                    .push(CargoStock::new(ResourceKind::Fuel, amount));
            }
            continue;
        }
        let (depot_loads, required_depot_resource) = match (&order, order.building_load()) {
            (SupplyOrder::UnloadFuelAndLoadSupplies { load_crates, .. }, _) => {
                (*load_crates, Some(ResourceKind::Supply))
            }
            (_, Some(BuildingLoad::Depot(count))) => (*count, None),
            _ => continue,
        };
        for _ in 0..depot_loads.min(room) {
            let Some(depot) = scenario.buildings.iter_mut().find(|depot| {
                origin == depot.position
                    && !depot.is_destroyed()
                    && depot.stock.current > 0
                    && required_depot_resource
                        .is_none_or(|kind| depot.kind.resource_kind() == Some(kind))
            }) else {
                break;
            };
            let Some(kind) = depot.kind.resource_kind() else {
                break;
            };
            let amount = depot.stock.current.min(rules().cargo_capacity(kind));
            depot.stock.current -= amount;
            scenario.units[index]
                .supply_cargo
                .push(CargoStock::new(kind, amount));
        }
    }
    freight_changes
}

pub(crate) fn city_supply_at(
    buildings: &[Building],
    player: PlayerNumber,
    position: Coordinate,
) -> i32 {
    if buildings
        .iter()
        .any(|building| building.position == position && building.is_friendly_city(player))
    {
        CITY_SUPPLY_BONUS
    } else {
        0
    }
}

/// Depots and ground freight serve both players. Truck cargo, cities and
/// refineries serve their own side.
/// A full unit uses the city's supply directly for upkeep, without overfilling.
pub(crate) fn replenish(scenario: &mut Scenario, turn_number: i32) -> BTreeSet<UnitId> {
    // Replenishment changes resources only. Resolve passengers' positions
    // before borrowing the fixed unit slice for all sources.
    let positions: Vec<_> = scenario
        .units
        .iter()
        .map(|unit| {
            let carrier_alive = unit.carrier_id().is_none_or(|id| {
                scenario
                    .units
                    .iter()
                    .any(|carrier| carrier.unit_id() == id && carrier.is_alive())
            });
            if !unit.is_alive() || !carrier_alive {
                return None;
            }
            scenario.physical_position(unit)
        })
        .collect();
    let units = scenario.units.as_mut_slice();
    // Give the free supply first so it saves finite stock near capacity.
    let mut full_city_units = BTreeSet::new();
    for (unit, position) in units.iter_mut().zip(&positions) {
        let Some(tile) = position else {
            continue;
        };
        let bonus = city_supply_at(&scenario.buildings, unit.player_number(), *tile);
        if bonus == 0 {
            continue;
        }
        if unit.supplies().current() == unit.supplies().maximum() {
            full_city_units.insert(unit.unit_id());
        } else {
            unit.receive_supplies(bonus);
        }
    }
    for building in &mut scenario.buildings {
        if building.is_destroyed() {
            continue;
        }
        let Some(kind) = building.kind.resource_kind() else {
            continue;
        };
        distribute(
            units,
            &positions,
            building.position,
            &mut building.stock.current,
            turn_number,
            kind,
            Source::Shared,
        );
    }
    for freight in &mut scenario.supply_crates {
        distribute(
            units,
            &positions,
            freight.position,
            &mut freight.stock.current,
            turn_number,
            freight.stock.kind,
            Source::Shared,
        );
    }
    for index in 0..units.len() {
        let truck = &mut units[index];
        if !truck.is_alive() || truck.kind() != UnitKind::Truck {
            continue;
        }
        let Some(origin) = truck.board_position() else {
            continue;
        };
        let player = truck.player_number();
        // The truck can also receive resources from its own cargo.
        let mut cargo = std::mem::take(&mut truck.supply_cargo);
        for stock in &mut cargo {
            distribute(
                units,
                &positions,
                origin,
                &mut stock.current,
                turn_number,
                stock.kind,
                Source::Friendly(player),
            );
        }
        cargo.retain(|stock| stock.current > 0);
        units[index].supply_cargo = cargo;
    }
    scenario
        .supply_crates
        .retain(|supply_crate| supply_crate.stock.current > 0);
    // Depots and freight refill first. Factory fueling already happened at deployment.
    for refinery in &mut scenario.buildings {
        if refinery.kind != BuildingKind::Refinery || refinery.is_destroyed() {
            continue;
        }
        let Some(owner) = refinery.owner else {
            continue;
        };
        distribute(
            units,
            &positions,
            refinery.position,
            &mut refinery.stock.current,
            turn_number,
            ResourceKind::Fuel,
            Source::Friendly(owner),
        );
    }
    full_city_units
}

enum Source {
    Shared,
    Friendly(PlayerNumber),
}

impl Source {
    fn reaches(&self, origin: Coordinate, unit: &Unit, position: Coordinate) -> bool {
        match self {
            Self::Shared => adjacent(origin, position),
            Self::Friendly(owner) => unit.player_number() == *owner && adjacent(origin, position),
        }
    }
}

fn distribute(
    units: &mut [Unit],
    positions: &[Option<Coordinate>],
    origin: Coordinate,
    stock: &mut i32,
    turn_number: i32,
    kind: ResourceKind,
    source: Source,
) {
    let mut recipients: Vec<_> = units
        .iter_mut()
        .zip(positions)
        .filter(|(unit, position)| {
            let accepts = match kind {
                ResourceKind::Supply => true,
                ResourceKind::Fuel => unit.fuel().is_some(),
            };
            accepts && position.is_some_and(|location| source.reaches(origin, unit, location))
        })
        .map(|(unit, _)| unit)
        .collect();
    recipients.sort_by_key(|unit| unit.unit_id());
    if !recipients.is_empty() {
        let offset = (turn_number.max(1) as usize - 1) % recipients.len();
        // Deterministic fairness: rotate first access to scarce stock each turn.
        recipients.rotate_left(offset);
    }
    while *stock > 0 {
        let mut delivered = false;
        for unit in &mut recipients {
            if *stock == 0 {
                break;
            }
            let needs_resource = match kind {
                ResourceKind::Supply => unit.supplies().current() < unit.supplies().maximum(),
                ResourceKind::Fuel => unit.fuel().is_some_and(|fuel| fuel.current < fuel.maximum),
            };
            if needs_resource {
                match kind {
                    ResourceKind::Supply => unit.receive_supplies(1),
                    ResourceKind::Fuel => unit.receive_fuel(1),
                }
                *stock -= 1;
                delivered = true;
            }
        }
        if !delivered {
            break;
        }
    }
}

#[cfg(test)]
pub(crate) fn resolve_without_issues(
    scenario: &mut Scenario,
    orders: &[(UnitId, SupplyOrder)],
    turn_number: i32,
) -> [Vec<GroundFreightChange>; 2] {
    let mut issues = Vec::new();
    let changes = resolve_orders(scenario, orders, turn_number, &mut issues);
    assert!(issues.is_empty(), "{issues:?}");
    changes
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map::Map,
        map_definition::MapDefinition,
        scenario::{Building, BuildingKind, ResourceKind},
        test_support::{FixtureValue, TestResult},
    };

    #[test]
    fn refinery_loads_draw_only_from_the_planned_intact_friendly_square() -> TestResult<()> {
        let definition = MapDefinition::parse(
            r#"{
                "width": 4, "height": 3, "theme": "GreenForest", "features": [],
                "depots": [
                    {"position": {"x": 0, "y": 1}, "kind": "Refinery", "owner": "Player1"},
                    {"position": {"x": 1, "y": 1}, "kind": "Refinery", "owner": "Player1"},
                    {"position": {"x": 2, "y": 1}, "kind": "Refinery", "owner": "Player2"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 3, "position": {"x": 2, "y": 1}, "playerNumber": "Player1", "kind": "Truck"}
                ]
            }"#,
        )
        .fixture()?;
        let mut board = definition.scenario().fixture()?;
        let first_refinery = Coordinate::new(0, 1);
        let second_refinery = Coordinate::new(1, 1);
        let enemy_refinery = Coordinate::new(2, 1);
        let red = PlayerNumber::Player1;
        let blue = PlayerNumber::Player2;
        let load = |position| SupplyOrder::LoadBuilding {
            position,
            source: BuildingLoad::Refinery { fuel: 96 },
        };
        let first = UnitId::parse("1").fixture()?;
        let second = UnitId::parse("2").fixture()?;
        let third = UnitId::parse("3").fixture()?;

        resolve_without_issues(
            &mut board,
            &[
                (first, load(second_refinery)),
                (third, load(enemy_refinery)),
            ],
            1,
        );
        assert!(
            board
                .units
                .iter()
                .all(|truck| truck.supply_cargo.is_empty())
        );
        assert_eq!(refinery_fuel_at(&board, first_refinery, red), Some(256));
        assert_eq!(refinery_fuel_at(&board, second_refinery, red), Some(256));
        assert_eq!(refinery_fuel_at(&board, enemy_refinery, blue), Some(256));

        resolve_without_issues(
            &mut board,
            &[
                (second, load(second_refinery)),
                (first, load(first_refinery)),
            ],
            1,
        );
        for truck in board.units.iter().take(2) {
            assert_eq!(
                truck.supply_cargo,
                vec![CargoStock::new(ResourceKind::Fuel, 96)]
            );
        }
        assert_eq!(refinery_fuel_at(&board, first_refinery, red), Some(160));
        assert_eq!(refinery_fuel_at(&board, second_refinery, red), Some(160));

        board.buildings.get_mut(1).fixture()?.sabotage();
        board.produce_refinery_fuel();
        assert_eq!(refinery_fuel_at(&board, first_refinery, red), Some(224));
        assert_eq!(board.buildings.get(1).fixture()?.stock.current, 0);
        assert_eq!(refinery_fuel_at(&board, second_refinery, red), None);
        assert_eq!(refinery_fuel_at(&board, enemy_refinery, blue), Some(320));
        resolve_without_issues(&mut board, &[(second, load(second_refinery))], 2);
        assert_eq!(refinery_fuel_at(&board, first_refinery, red), Some(224));
        assert_eq!(board.units.get(1).fixture()?.supply_cargo.len(), 1);
        Ok(())
    }

    #[test]
    fn nearby_vehicles_share_only_their_own_intact_refineries() -> TestResult<()> {
        let definition = MapDefinition::parse(
            r#"{
                "width": 7, "height": 4, "theme": "GreenForest", "features": [],
                "depots": [
                    {"position": {"x": 1, "y": 1}, "kind": "Refinery", "owner": "Player1"},
                    {"position": {"x": 2, "y": 2}, "kind": "Refinery", "owner": "Player1"},
                    {"position": {"x": 6, "y": 0}, "kind": "Refinery", "owner": "Player2"},
                    {"position": {"x": 6, "y": 3}, "kind": "Refinery", "owner": "Player1"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 2, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 3, "position": {"x": 3, "y": 2}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 4, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 5, "position": {"x": 6, "y": 2}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 6, "position": {"x": 1, "y": 0}, "playerNumber": "Player2", "kind": "Truck"},
                    {"id": 7, "position": {"x": 6, "y": 1}, "playerNumber": "Player2", "kind": "Truck"}
                ]
            }"#,
        )
        .fixture()?;
        let mut board = definition.scenario().fixture()?;
        let red = PlayerNumber::Player1;
        let blue = PlayerNumber::Player2;
        board.buildings.last_mut().fixture()?.sabotage();
        board.buildings.first_mut().fixture()?.stock.current = 1;
        board.buildings.get_mut(1).fixture()?.stock.current = 3;
        for unit in &mut board.units {
            unit.set_fuel_for_test(0);
        }
        let blue_truck = board.units.last_mut().fixture()?;
        blue_truck.set_fuel_for_test(244);
        blue_truck
            .supply_cargo
            .push(CargoStock::new(ResourceKind::Fuel, 5));

        // Distribution priority depends on unit IDs even on an unsorted board.
        board.units.rotate_left(1);
        replenish(&mut board, 2);
        board.units.rotate_right(1);

        // Turn two gives unit 2 the first refinery's only fuel. Unit 3 gets
        // first pick of the second refinery, splitting its three fuel 2:1.
        let fuel_levels = board
            .units
            .iter()
            .map(|unit| Ok(unit.fuel().fixture()?.current))
            .collect::<TestResult<Vec<_>>>()?;
        assert_eq!(fuel_levels, [0, 2, 2, 0, 0, 0, 256]);
        assert_eq!(
            refinery_fuel_at(&board, Coordinate::new(1, 1), red),
            Some(0)
        );
        assert_eq!(
            refinery_fuel_at(&board, Coordinate::new(2, 2), red),
            Some(0)
        );
        // The truck drew five fuel from its own drum and seven from its refinery.
        assert!(board.units.last().fixture()?.supply_cargo.is_empty());
        assert_eq!(
            refinery_fuel_at(&board, Coordinate::new(6, 0), blue),
            Some(249)
        );
        Ok(())
    }

    #[test]
    fn fortresses_do_not_replenish_either_side_or_vehicle_resource() -> TestResult<()> {
        let definition = MapDefinition::parse(r#"{
            "width": 3, "height": 2, "theme": "GreenForest", "features": [],
            "depots": [{"position": {"x": 0, "y": 0}, "kind": "Fortress"}],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck", "direction": null},
                {"id": 2, "position": {"x": 1, "y": 0}, "playerNumber": "Player2", "kind": "Tank", "direction": "West"}
            ]
        }"#).fixture()?;
        let mut scenario = definition.scenario().fixture()?;
        for unit in &mut scenario.units {
            unit.set_supplies_for_test(64);
            unit.set_fuel_for_test(32);
        }
        // Resource identity prevents distribution even for malformed old stock.
        scenario.buildings.first_mut().fixture()?.stock =
            ResourceStock::depot(ResourceKind::Supply);
        let before = scenario.units.clone();
        replenish(&mut scenario, 1);
        assert_eq!(scenario.units, before);
        Ok(())
    }

    fn board() -> TestResult<Scenario> {
        let mut board = Scenario::combined_arms_fixture().fixture()?;
        board.map = Map::from_ascii(".......\n.......\n.......").fixture()?;
        board.buildings.clear();
        board
            .units
            .retain(|unit| ["1", "2", "4", "9"].contains(&unit.id().as_str()));
        for (index, unit) in board.units.iter_mut().enumerate() {
            unit.move_to(Coordinate::new(index as u16, 1));
            unit.set_supplies_for_test(10);
        }
        Ok(board)
    }

    #[test]
    fn new_sources_use_resource_specific_capacities() {
        for (kind, depot_capacity, cargo_capacity) in [
            (ResourceKind::Supply, 768, 256),
            (ResourceKind::Fuel, 4096, 1024),
        ] {
            let depot = ResourceStock::depot(kind);
            assert_eq!(depot.current, depot_capacity);
            assert_eq!(depot.maximum, depot_capacity);
            let cargo = CargoStock::new(kind, cargo_capacity);
            assert_eq!(cargo.maximum, cargo_capacity);
        }
    }

    #[test]
    fn fuel_drums_load_partial_stock_unload_and_preserve_pickup_identity() -> TestResult<()> {
        let mut board = board()?;
        board.units.retain(|unit| unit.id() == "4");
        let truck_id = UnitId::parse("4").fixture()?;
        board.buildings.push(Building {
            kind: BuildingKind::Fuel,
            owner: None,
            position: Coordinate::new(2, 1),
            stock: ResourceStock {
                current: 1048,
                maximum: 4096,
            },
            stock_visible: true,
            damage: 0,
        });
        let load = SupplyOrder::LoadBuilding {
            position: Coordinate::new(2, 1),
            source: BuildingLoad::Depot(2),
        };
        resolve_without_issues(&mut board, &[(truck_id, load)], 1);
        assert_eq!(board.buildings.first().fixture()?.stock.current, 0);
        assert_eq!(
            board.units.first().fixture()?.supply_cargo,
            vec![
                CargoStock::new(ResourceKind::Fuel, 1024),
                CargoStock::new(ResourceKind::Fuel, 24)
            ]
        );
        resolve_without_issues(
            &mut board,
            &[(
                truck_id,
                SupplyOrder::UnloadCrates(vec![CrateUnload {
                    cargo_index: 1,
                    destination: Coordinate::new(3, 1),
                }]),
            )],
            2,
        );
        assert_eq!(
            board.supply_crates.first().fixture()?.stock,
            CargoStock::new(ResourceKind::Fuel, 24)
        );
        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(3, 1));
        resolve_without_issues(
            &mut board,
            &[(
                truck_id,
                SupplyOrder::PickUpGroundFreight {
                    building: None,
                    position: Coordinate::new(3, 1),
                    kind: ResourceKind::Fuel,
                },
            )],
            3,
        );
        assert!(board.supply_crates.is_empty());
        assert_eq!(
            board
                .units
                .first()
                .fixture()?
                .supply_cargo
                .last()
                .fixture()?
                .kind,
            ResourceKind::Fuel
        );
        assert_eq!(
            board
                .units
                .first()
                .fixture()?
                .supply_cargo
                .last()
                .fixture()?
                .current,
            24
        );
        Ok(())
    }

    #[test]
    fn mixed_freight_shares_capacity_and_delivers_only_its_resource() -> TestResult<()> {
        let mut board = board()?;
        let truck_id = UnitId::parse("4").fixture()?;
        let truck = board
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        truck.set_fuel_for_test(0);
        truck.supply_cargo = vec![
            CargoStock::supply(3),
            CargoStock::new(ResourceKind::Fuel, 3),
        ];
        board.supply_crates.push(GroundSupplyCrate {
            position: Coordinate::new(2, 1),
            stock: CargoStock::new(ResourceKind::Fuel, 12),
        });
        resolve_without_issues(&mut board, &[(truck_id, SupplyOrder::None)], 1);
        assert_eq!(board.supply_crates.len(), 1);
        assert_eq!(
            occupied_berths(
                &board,
                board
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == truck_id)
                    .fixture()?
            ),
            2
        );
        board.supply_crates.clear();
        board
            .units
            .retain(|unit| unit.unit_id() == truck_id || unit.id() == "2");
        replenish(&mut board, 1);
        let truck = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        assert_eq!(truck.fuel().fixture()?.current, 3);
        assert_eq!(truck.supplies().current(), 11);
        assert_eq!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "2")
                .fixture()?
                .supplies()
                .current(),
            12
        );
        assert!(truck.supply_cargo.is_empty());
        // Ground drums also serve only vehicle fuel, regardless of player.
        board.supply_crates.push(GroundSupplyCrate {
            position: Coordinate::new(2, 1),
            stock: CargoStock::new(ResourceKind::Fuel, 2),
        });
        replenish(&mut board, 2);
        assert!(board.supply_crates.is_empty());
        let truck = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        assert_eq!(truck.fuel().fixture()?.current, 5);
        assert_eq!(truck.supplies().current(), 11);
        Ok(())
    }

    #[test]
    fn fuel_depots_share_finite_stock_without_provisions() -> TestResult<()> {
        let mut board = board()?;
        board.buildings.push(Building {
            kind: BuildingKind::Fuel,
            owner: None,
            position: Coordinate::new(2, 1),
            stock: ResourceStock {
                current: 3,
                maximum: 1024,
            },
            stock_visible: true,
            damage: 0,
        });
        for unit in &mut board.units {
            unit.set_fuel_for_test(0);
        }
        replenish(&mut board, 1);
        assert_eq!(board.buildings.first().fixture()?.stock.current, 0);
        assert_eq!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "4")
                .fixture()?
                .fuel()
                .fixture()?
                .current,
            2
        );
        assert_eq!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "9")
                .fixture()?
                .fuel()
                .fixture()?
                .current,
            1
        );
        assert!(
            board
                .units
                .iter()
                .all(|unit| unit.supplies().current() == 10 && unit.supply_cargo.is_empty())
        );
        board.buildings.first_mut().fixture()?.stock.current = 3;
        replenish(&mut board, 2);
        assert_eq!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "4")
                .fixture()?
                .fuel()
                .fixture()?
                .current,
            3
        );
        assert_eq!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "9")
                .fixture()?
                .fuel()
                .fixture()?
                .current,
            3
        );
        Ok(())
    }

    #[test]
    fn fuel_refills_to_capacity_only_in_cardinal_range_and_skips_dead_vehicles() -> TestResult<()> {
        let mut board = Scenario::combined_arms_fixture().fixture()?;
        board.buildings = vec![Building {
            kind: BuildingKind::Fuel,
            owner: None,
            position: Coordinate::new(8, 8),
            stock: ResourceStock::depot(ResourceKind::Fuel),
            stock_visible: true,
            damage: 0,
        }];
        board
            .units
            .retain(|unit| ["4", "5", "9", "10", "11"].contains(&unit.id().as_str()));
        for (unit, position) in board
            .units
            .iter_mut()
            .zip([(8, 8), (8, 9), (9, 9), (7, 8), (9, 8)])
        {
            unit.set_fuel_for_test(0);
            unit.move_to(Coordinate::new(position.0, position.1));
            if unit.id() == "10" {
                unit.take_damage(16);
            }
        }
        board.finish_turn_resources(1);
        for unit in &board.units {
            let fuel = unit.fuel().fixture()?;
            let expected = if unit.id() == "9" { 0 } else { fuel.maximum };
            assert_eq!(fuel.current, expected);
        }
        assert!(!board.units.iter().any(|unit| unit.id() == "10"));
        assert_eq!(board.buildings.first().fixture()?.stock.current, 3072);
        board.finish_turn_resources(2);
        assert_eq!(board.buildings.first().fixture()?.stock.current, 3072);
        Ok(())
    }

    #[test]
    fn limited_stock_is_shared_without_player_number_ownership_or_overfill() -> TestResult<()> {
        let mut board = board()?;
        board
            .units
            .retain(|unit| unit.id() == "1" || unit.id() == "9");
        board
            .units
            .get_mut(0)
            .fixture()?
            .move_to(Coordinate::new(2, 1));
        board
            .units
            .get_mut(1)
            .fixture()?
            .move_to(Coordinate::new(4, 1));
        board.supply_crates.push(GroundSupplyCrate {
            position: Coordinate::new(3, 1),
            stock: CargoStock::supply(5),
        });
        replenish(&mut board, 1);
        assert_eq!(board.units.get_mut(0).fixture()?.supplies().current(), 13);
        assert_eq!(board.units.get_mut(1).fixture()?.supplies().current(), 12);
        assert!(board.supply_crates.is_empty());
        board.supply_crates.push(GroundSupplyCrate {
            position: Coordinate::new(3, 1),
            stock: CargoStock::supply(5),
        });
        replenish(&mut board, 2);
        assert_eq!(board.units.get_mut(0).fixture()?.supplies().current(), 15);
        assert_eq!(board.units.get_mut(1).fixture()?.supplies().current(), 15);
        Ok(())
    }

    #[test]
    fn overlapping_sources_fill_capacity_and_do_not_refill_each_other() -> TestResult<()> {
        let mut board = board()?;
        board.units.retain(|unit| unit.id() == "1");
        board.supply_crates = vec![
            GroundSupplyCrate {
                position: Coordinate::new(0, 0),
                stock: CargoStock::supply(256),
            },
            GroundSupplyCrate {
                position: Coordinate::new(0, 2),
                stock: CargoStock::supply(2),
            },
        ];
        replenish(&mut board, 1);
        assert_eq!(board.units.get_mut(0).fixture()?.supplies().current(), 192);
        assert_eq!(board.supply_crates.get_mut(0).fixture()?.stock.current, 74);
        assert_eq!(board.supply_crates.get_mut(1).fixture()?.stock.current, 2);
        board.units.get_mut(0).fixture()?.set_supplies_for_test(191);
        replenish(&mut board, 2);
        assert_eq!(board.units.get_mut(0).fixture()?.supplies().current(), 192);
        assert_eq!(board.supply_crates.get_mut(0).fixture()?.stock.current, 73);
        Ok(())
    }

    #[test]
    fn depleted_sources_combine_to_fill_a_unit_in_one_turn() -> TestResult<()> {
        let mut board = board()?;
        board.units.retain(|unit| unit.id() == "1");
        board.supply_crates = vec![
            GroundSupplyCrate {
                position: Coordinate::new(0, 0),
                stock: CargoStock::supply(80),
            },
            GroundSupplyCrate {
                position: Coordinate::new(0, 2),
                stock: CargoStock::supply(160),
            },
        ];
        replenish(&mut board, 1);
        assert_eq!(board.units.first().fixture()?.supplies().current(), 192);
        assert_eq!(board.supply_crates.len(), 1);
        assert_eq!(board.supply_crates.first().fixture()?.stock.current, 58);
        Ok(())
    }

    #[test]
    fn truck_crates_supply_the_truck_and_its_allies() -> TestResult<()> {
        let mut board = board()?;
        let truck_id = UnitId::parse("4").fixture()?;
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "1")
            .fixture()?
            .board(truck_id);
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "2")
            .fixture()?
            .move_to(Coordinate::new(2, 0));
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "9")
            .fixture()?
            .move_to(Coordinate::new(3, 1));
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "4")
            .fixture()?
            .supply_cargo
            .push(CargoStock::supply(64));
        replenish(&mut board, 1);
        for (id, expected) in [("1", 32), ("2", 31), ("4", 31), ("9", 10)] {
            let unit = board.units.iter().find(|unit| unit.id() == id).fixture()?;
            assert_eq!(unit.supplies().current(), expected, "unit {id}");
        }
        assert!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "4")
                .fixture()?
                .supply_cargo
                .is_empty()
        );
        Ok(())
    }

    #[test]
    fn truck_drums_refuel_only_allies_and_ground_drums_refuel_both_sides() -> TestResult<()> {
        let mut board = Scenario::combined_arms_fixture().fixture()?;
        let truck_position = Coordinate::new(3, 6);
        board.buildings.clear();
        board
            .units
            .retain(|unit| ["4", "11", "14"].contains(&unit.id().as_str()));
        for (id, position, fuel) in [
            ("4", truck_position, 226),
            ("11", Coordinate::new(3, 5), 392),
            ("14", Coordinate::new(4, 6), 292),
        ] {
            let unit = board
                .units
                .iter_mut()
                .find(|unit| unit.id() == id)
                .fixture()?;
            unit.set_fuel_for_test(fuel);
            unit.move_to(position);
        }
        let truck = board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "4")
            .fixture()?;
        truck
            .supply_cargo
            .push(CargoStock::new(ResourceKind::Fuel, 1024));

        board.finish_turn_resources(1);
        for (id, fuel) in [("4", 256), ("11", 512), ("14", 292)] {
            let unit = board.units.iter().find(|unit| unit.id() == id).fixture()?;
            assert_eq!(unit.fuel().fixture()?.current, fuel, "unit {id}");
        }
        let truck = board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "4")
            .fixture()?;
        let remaining_cargo = vec![CargoStock::new(ResourceKind::Fuel, 874)];
        assert_eq!(truck.supply_cargo, remaining_cargo);
        truck.set_fuel_for_test(246);

        board.supply_crates.push(GroundSupplyCrate {
            position: truck_position,
            stock: CargoStock::new(ResourceKind::Fuel, 230),
        });
        board.finish_turn_resources(2);
        assert!(board.supply_crates.is_empty());
        for unit in &board.units {
            let fuel = unit.fuel().fixture()?;
            assert_eq!(fuel.current, fuel.maximum, "unit {}", unit.id());
        }
        let truck = board.units.iter().find(|unit| unit.id() == "4").fixture()?;
        assert_eq!(truck.supply_cargo, remaining_cargo);
        Ok(())
    }

    #[test]
    fn depot_rescues_exhaustion_but_never_resurrects_combat_deaths_or_loads_cargo() -> TestResult<()>
    {
        let mut board = board()?;
        board.buildings.push(Building {
            kind: BuildingKind::Supply,
            owner: None,
            position: Coordinate::new(1, 1),
            stock: ResourceStock::depot(ResourceKind::Supply),
            stock_visible: true,
            damage: 0,
        });
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "1")
            .fixture()?
            .set_supplies_for_test(1);
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "2")
            .fixture()?
            .take_damage(16);
        board.finish_turn_resources(1);
        assert!(
            board
                .units
                .iter()
                .any(|unit| unit.id() == "1" && unit.supplies().current() == 188)
        );
        assert!(!board.units.iter().any(|unit| unit.id() == "2"));
        assert!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "4")
                .fixture()?
                .supply_cargo
                .is_empty()
        );
        assert_eq!(board.buildings.first().fixture()?.stock.current, 491);
        Ok(())
    }

    #[test]
    fn loading_uses_finite_stock_and_shared_berths_then_unloading_keeps_quantity() -> TestResult<()>
    {
        let mut board = board()?;
        let truck_id = UnitId::parse("4").fixture()?;
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "1")
            .fixture()?
            .board(truck_id);
        board.buildings.push(Building {
            kind: BuildingKind::Supply,
            owner: None,
            position: Coordinate::new(2, 1),
            stock: ResourceStock {
                current: 20,
                maximum: 64,
            },
            stock_visible: true,
            damage: 0,
        });
        let load = SupplyOrder::LoadBuilding {
            position: Coordinate::new(2, 1),
            source: BuildingLoad::Depot(2),
        };
        resolve_without_issues(&mut board, &[(truck_id, load)], 1);
        assert_eq!(board.buildings.get_mut(0).fixture()?.stock.current, 0);
        let truck = board.units.iter().find(|unit| unit.id() == "4").fixture()?;
        assert_eq!(occupied_berths(&board, truck), 2);
        assert_eq!(truck.supply_cargo.first().fixture()?.current, 20);
        resolve_without_issues(
            &mut board,
            &[(
                truck_id,
                SupplyOrder::UnloadCrates(vec![CrateUnload {
                    cargo_index: 0,
                    destination: Coordinate::new(2, 2),
                }]),
            )],
            2,
        );
        assert_eq!(board.supply_crates.get_mut(0).fixture()?.stock.current, 20);
        assert!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "4")
                .fixture()?
                .supply_cargo
                .is_empty()
        );
        Ok(())
    }

    #[test]
    fn either_player_number_can_collect_neutral_ground_crates_without_refilling_stock()
    -> TestResult<()> {
        for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let mut board = Scenario::combined_arms_fixture().fixture()?;
            board.units.retain(|unit| {
                unit.kind() == UnitKind::Truck && unit.player_number() == player_number
            });
            let truck = board.units.first_mut().fixture()?;
            let id = truck.unit_id();
            let position = Coordinate::new(8, 8);
            truck.move_to(position);
            board.supply_crates.push(GroundSupplyCrate {
                position,
                stock: CargoStock::supply(23),
            });
            let changes = resolve_without_issues(
                &mut board,
                &[(
                    id,
                    SupplyOrder::PickUpGroundFreight {
                        building: None,
                        position,
                        kind: ResourceKind::Supply,
                    },
                )],
                1,
            );
            assert!(changes[player_number.opponent().index()].is_empty());
            assert_eq!(
                changes[player_number.index()].as_slice(),
                [GroundFreightChange::PickedUp(position)]
            );
            assert!(board.supply_crates.is_empty());
            assert_eq!(
                board
                    .units
                    .first()
                    .fixture()?
                    .supply_cargo
                    .first()
                    .fixture()?
                    .current,
                23
            );
        }
        Ok(())
    }

    #[test]
    fn ground_pickup_requires_confirmation_matching_resource_and_arrival() -> TestResult<()> {
        for kind in [ResourceKind::Supply, ResourceKind::Fuel] {
            for action in [
                SupplyOrder::None,
                SupplyOrder::PickUpGroundFreight {
                    building: None,
                    position: Coordinate::new(3, 1),
                    kind,
                },
                SupplyOrder::PickUpGroundFreight {
                    building: None,
                    position: Coordinate::new(2, 1),
                    kind: match kind {
                        ResourceKind::Supply => ResourceKind::Fuel,
                        ResourceKind::Fuel => ResourceKind::Supply,
                    },
                },
            ] {
                let mut board = board()?;
                board.units.retain(|unit| unit.id() == "4");
                let id = board.units.first().fixture()?.unit_id();
                board.supply_crates.push(GroundSupplyCrate {
                    position: Coordinate::new(2, 1),
                    stock: CargoStock::new(kind, 23),
                });
                resolve_without_issues(&mut board, &[(id, action)], 1);
                assert_eq!(board.supply_crates.len(), 1);
                assert!(board.units.first().fixture()?.supply_cargo.is_empty());
            }
        }
        Ok(())
    }

    #[test]
    fn mixed_pickup_skips_both_sources_when_stopped_on_another_depot() -> TestResult {
        let mut board = board()?;
        board.units.retain(|unit| unit.id() == "4");
        let truck = board.units.first().fixture()?;
        let origin = truck.board_position().fixture()?;
        let id = truck.unit_id();
        board
            .buildings
            .push(Building::new(BuildingKind::Supply, origin, None));
        board.supply_crates.push(GroundSupplyCrate {
            position: origin,
            stock: CargoStock::supply(23),
        });
        let pickup = SupplyOrder::PickUpGroundFreight {
            position: Coordinate::new(4, 1),
            kind: ResourceKind::Supply,
            building: Some(BuildingLoad::Depot(1)),
        };
        let before = board.clone();
        resolve_without_issues(&mut board, &[(id, pickup)], 1);
        assert_eq!(board, before);
        Ok(())
    }

    #[test]
    fn fuel_unload_and_supply_load_require_the_planned_arrival() -> TestResult<()> {
        let mut board = board()?;
        board.units.retain(|unit| unit.id() == "4");
        let truck = board.units.first_mut().fixture()?;
        let id = truck.unit_id();
        let drum = CargoStock::new(ResourceKind::Fuel, 512);
        truck.supply_cargo.push(drum.clone());
        let stock = ResourceStock::depot(ResourceKind::Fuel);
        board.buildings.push(Building {
            kind: BuildingKind::Fuel,
            owner: None,
            position: truck.board_position().fixture()?,
            stock: stock.clone(),
            stock_visible: true,
            damage: 0,
        });
        resolve_without_issues(
            &mut board,
            &[(
                id,
                SupplyOrder::UnloadFuelAndLoadSupplies {
                    position: Coordinate::new(4, 1),
                    unloads: vec![CrateUnload {
                        cargo_index: 0,
                        destination: Coordinate::new(3, 1),
                    }],
                    load_crates: 1,
                },
            )],
            1,
        );
        assert_eq!(board.units.first().fixture()?.supply_cargo, vec![drum]);
        assert_eq!(board.buildings.first().fixture()?.stock, stock);
        assert!(board.supply_crates.is_empty());
        Ok(())
    }

    #[test]
    fn full_truck_leaves_ground_crate_and_adjacent_truck_cannot_load_depot() -> TestResult<()> {
        let mut board = board()?;
        let truck = board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "4")
            .fixture()?;
        let id = truck.unit_id();
        let position = truck.board_position().fixture()?;
        truck.supply_cargo = vec![CargoStock::supply(12), CargoStock::supply(34)];
        board.supply_crates.push(GroundSupplyCrate {
            position,
            stock: CargoStock::supply(23),
        });
        resolve_without_issues(
            &mut board,
            &[(
                id,
                SupplyOrder::PickUpGroundFreight {
                    building: None,
                    position,
                    kind: ResourceKind::Supply,
                },
            )],
            1,
        );
        assert_eq!(board.supply_crates.first().fixture()?.stock.current, 23);
        board
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == id)
            .fixture()?
            .supply_cargo
            .clear();
        board.supply_crates.clear();
        board.buildings.push(Building {
            kind: BuildingKind::Supply,
            owner: None,
            position: Coordinate::new(2, 0),
            stock: ResourceStock::depot(ResourceKind::Supply),
            stock_visible: true,
            damage: 0,
        });
        let load = SupplyOrder::LoadBuilding {
            position,
            source: BuildingLoad::Depot(1),
        };
        resolve_without_issues(&mut board, &[(id, load)], 1);
        assert!(
            board
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?
                .supply_cargo
                .is_empty()
        );
        assert_eq!(board.buildings.first().fixture()?.stock.current, 768);
        Ok(())
    }

    #[test]
    fn blocked_exits_preserve_cargo_and_destroyed_trucks_cannot_deliver() -> TestResult<()> {
        let mut board = board()?;
        let truck_id = UnitId::parse("4").fixture()?;
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "4")
            .fixture()?
            .supply_cargo
            .push(CargoStock::supply(64));
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "2")
            .fixture()?
            .move_to(Coordinate::new(6, 2));
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "9")
            .fixture()?
            .move_to(Coordinate::new(1, 1));
        resolve_without_issues(
            &mut board,
            &[(
                truck_id,
                SupplyOrder::UnloadCrates(vec![CrateUnload {
                    cargo_index: 0,
                    destination: Coordinate::new(1, 1),
                }]),
            )],
            1,
        );
        assert!(board.supply_crates.is_empty());
        assert_eq!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "4")
                .fixture()?
                .supply_cargo
                .len(),
            1
        );
        board
            .units
            .iter_mut()
            .find(|unit| unit.id() == "4")
            .fixture()?
            .take_damage(16);
        replenish(&mut board, 1);
        assert_eq!(
            board
                .units
                .iter()
                .find(|unit| unit.id() == "2")
                .fixture()?
                .supplies()
                .current(),
            10
        );
        Ok(())
    }
}

#[cfg(test)]
mod visibility_tests {
    use super::*;
    use crate::{
        map::Map,
        scenario::{Building, BuildingKind, ResourceKind},
        test_support::{FixtureValue, TestResult},
        visibility,
    };

    #[test]
    fn unseen_depot_stock_and_ground_crates_are_concealed() -> TestResult<()> {
        let mut board = Scenario::combined_arms_fixture().fixture()?;
        board.map = Map::from_ascii("....................").fixture()?;
        board.units.retain(|unit| unit.id() == "4");
        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(0, 0));
        board.buildings = vec![
            Building {
                kind: BuildingKind::Fuel,
                owner: None,
                position: Coordinate::new(1, 0),
                stock: ResourceStock::depot(ResourceKind::Fuel),
                stock_visible: true,
                damage: 0,
            },
            Building {
                kind: BuildingKind::Fuel,
                owner: None,
                position: Coordinate::new(19, 0),
                stock: ResourceStock::depot(ResourceKind::Fuel),
                stock_visible: true,
                damage: 0,
            },
        ];
        board.supply_crates = vec![
            GroundSupplyCrate {
                position: Coordinate::new(1, 0),
                stock: CargoStock::new(ResourceKind::Fuel, 256),
            },
            GroundSupplyCrate {
                position: Coordinate::new(19, 0),
                stock: CargoStock::new(ResourceKind::Fuel, 256),
            },
        ];
        let visible = visibility::visible_tiles(&board, PlayerNumber::Player1);
        let observed = visibility::observed_scenario(&board, PlayerNumber::Player1, &visible);
        assert!(observed.buildings.first().fixture()?.stock_visible);
        assert!(!observed.buildings.last().fixture()?.stock_visible);
        assert_eq!(observed.supply_crates.len(), 1);
        assert_eq!(board.supply_crates.len(), 2);
        assert!(board.buildings.iter().all(|depot| depot.stock_visible));
        Ok(())
    }
}
