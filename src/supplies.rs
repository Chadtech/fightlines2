//! Finite stock, explicit crate cargo, and automatic end-of-turn replenishment.
use crate::{
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{ResourceKind, Scenario, Unit, UnitId, UnitKind},
};
use juniper::GraphQLObject;
use serde::{Deserialize, Serialize};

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

#[derive(Clone, Debug, Default)]
pub enum SupplyOrder {
    #[default]
    None,
    LoadCrates(usize),
    PickUpGroundFreight {
        position: Coordinate,
        kind: ResourceKind,
    },
    UnloadCrates(Vec<CrateUnload>),
    UnloadFuelAndLoadSupplies {
        position: Coordinate,
        unloads: Vec<CrateUnload>,
        load_crates: usize,
    },
}

impl SupplyOrder {
    pub fn occupied_berths_after(&self, occupied: usize) -> usize {
        match self {
            Self::None => occupied,
            Self::LoadCrates(count) => occupied + count,
            Self::PickUpGroundFreight { .. } => occupied + 1,
            Self::UnloadCrates(unloads) => occupied - unloads.len(),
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

/// Competing orders alternate their player priority each turn. Actual positions
/// and stock decide success; blocked deliveries leave the cargo aboard.
pub(crate) fn resolve_orders(
    scenario: &mut Scenario,
    orders: &[(UnitId, SupplyOrder)],
    turn_number: i32,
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
        let required_depot_resource = match order {
            SupplyOrder::UnloadFuelAndLoadSupplies { position, .. } => {
                if origin != position {
                    continue;
                }
                Some(ResourceKind::Supply)
            }
            _ => None,
        };
        let player = scenario.units[index].player_number();
        let changes = &mut freight_changes[player.index()];
        // Remove from the highest slot first so input slots keep their identity.
        let unloads = match &mut order {
            SupplyOrder::UnloadCrates(unloads)
            | SupplyOrder::UnloadFuelAndLoadSupplies { unloads, .. } => unloads.as_mut_slice(),
            SupplyOrder::None
            | SupplyOrder::LoadCrates(_)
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
        // Only successful passenger and freight exits open berths for loading.
        let room = (scenario.units[index].cargo_capacity() as usize)
            .saturating_sub(occupied_berths(scenario, &scenario.units[index]));
        // Only collect the requested resource at the actual arrival square.
        // Either player can collect ground freight, and the stock is preserved.
        if room > 0
            && let SupplyOrder::PickUpGroundFreight { position, kind } = order
            && origin == position
            && let Some(crate_index) = scenario.supply_crates.iter().position(|supply_crate| {
                supply_crate.position == origin && supply_crate.stock.kind == kind
            })
        {
            let supply_crate = scenario.supply_crates.remove(crate_index);
            scenario.units[index].supply_cargo.push(supply_crate.stock);
            changes.push(GroundFreightChange::PickedUp(origin));
        }
        let depot_loads = match order {
            SupplyOrder::LoadCrates(count)
            | SupplyOrder::UnloadFuelAndLoadSupplies {
                load_crates: count, ..
            } => count,
            SupplyOrder::None
            | SupplyOrder::PickUpGroundFreight { .. }
            | SupplyOrder::UnloadCrates(_) => 0,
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

/// Depots and ground freight serve both players; truck cargo serves its own side.
/// Each source delivers directly to units up to their individual capacity.
pub fn replenish(scenario: &mut Scenario, turn_number: i32) {
    for index in 0..scenario.buildings.len() {
        if scenario.buildings[index].is_destroyed() {
            continue;
        }
        let Some(kind) = scenario.buildings[index].kind.resource_kind() else {
            continue;
        };
        let origin = scenario.buildings[index].position;
        let mut stock = scenario.buildings[index].stock.clone();
        distribute(
            scenario,
            origin,
            &mut stock.current,
            turn_number,
            kind,
            None,
        );
        scenario.buildings[index].stock = stock;
    }
    for index in 0..scenario.supply_crates.len() {
        let origin = scenario.supply_crates[index].position;
        let mut stock = scenario.supply_crates[index].stock.clone();
        distribute(
            scenario,
            origin,
            &mut stock.current,
            turn_number,
            stock.kind,
            None,
        );
        scenario.supply_crates[index].stock = stock;
    }
    let trucks: Vec<_> = scenario
        .units
        .iter()
        .filter(|unit| unit.is_alive() && unit.kind() == UnitKind::Truck)
        .map(Unit::unit_id)
        .collect();
    for id in trucks {
        let Some(index) = scenario.units.iter().position(|unit| unit.unit_id() == id) else {
            continue;
        };
        let Some(origin) = scenario.units[index].board_position() else {
            continue;
        };
        let player = scenario.units[index].player_number();
        for slot in 0..scenario.units[index].supply_cargo.len() {
            let mut stock = scenario.units[index].supply_cargo[slot].clone();
            distribute(
                scenario,
                origin,
                &mut stock.current,
                turn_number,
                stock.kind,
                Some(player),
            );
            scenario.units[index].supply_cargo[slot] = stock;
        }
        scenario.units[index]
            .supply_cargo
            .retain(|stock| stock.current > 0);
    }
    scenario
        .supply_crates
        .retain(|supply_crate| supply_crate.stock.current > 0);
}

fn distribute(
    scenario: &mut Scenario,
    origin: Coordinate,
    stock: &mut i32,
    turn_number: i32,
    kind: ResourceKind,
    recipient_player: Option<PlayerNumber>,
) {
    let mut recipients: Vec<_> = scenario
        .units
        .iter()
        .filter(|unit| {
            unit.is_alive()
                && recipient_player.is_none_or(|player| unit.player_number() == player)
                && match kind {
                    ResourceKind::Supply => true,
                    ResourceKind::Fuel => unit.fuel().is_some(),
                }
                && unit.carrier_id().is_none_or(|id| {
                    scenario
                        .units
                        .iter()
                        .any(|carrier| carrier.unit_id() == id && carrier.is_alive())
                })
                && scenario
                    .physical_position(unit)
                    .is_some_and(|position| adjacent(origin, position))
        })
        .map(Unit::unit_id)
        .collect();
    recipients.sort();
    if !recipients.is_empty() {
        let offset = (turn_number.max(1) as usize - 1) % recipients.len();
        // Deterministic fairness: rotate first access to scarce stock each turn.
        recipients.rotate_left(offset);
    }
    while *stock > 0 {
        let mut delivered = false;
        for id in &recipients {
            if *stock == 0 {
                break;
            }
            let Some(unit) = scenario.units.iter_mut().find(|unit| unit.unit_id() == *id) else {
                continue;
            };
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
mod tests {
    use super::*;
    use crate::{
        map::Map,
        map_definition::MapDefinition,
        scenario::{Building, BuildingKind, ResourceKind},
        test_support::{FixtureValue, TestResult},
    };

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
        resolve_orders(&mut board, &[(truck_id, SupplyOrder::LoadCrates(2))], 1);
        assert_eq!(board.buildings.first().fixture()?.stock.current, 0);
        assert_eq!(
            board.units.first().fixture()?.supply_cargo,
            vec![
                CargoStock::new(ResourceKind::Fuel, 1024),
                CargoStock::new(ResourceKind::Fuel, 24)
            ]
        );
        resolve_orders(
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
        resolve_orders(
            &mut board,
            &[(
                truck_id,
                SupplyOrder::PickUpGroundFreight {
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
        resolve_orders(&mut board, &[(truck_id, SupplyOrder::None)], 1);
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
            assert_eq!(
                unit.fuel().fixture()?.current,
                if unit.id() == "9" { 0 } else { 512 }
            );
        }
        assert!(!board.units.iter().any(|unit| unit.id() == "10"));
        assert_eq!(board.buildings.first().fixture()?.stock.current, 2560);
        board.finish_turn_resources(2);
        assert_eq!(board.buildings.first().fixture()?.stock.current, 2560);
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
            ("4", truck_position, 482),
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
        for (id, fuel) in [("4", 512), ("11", 512), ("14", 292)] {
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
        truck.set_fuel_for_test(502);

        board.supply_crates.push(GroundSupplyCrate {
            position: truck_position,
            stock: CargoStock::new(ResourceKind::Fuel, 230),
        });
        board.finish_turn_resources(2);
        assert!(board.supply_crates.is_empty());
        for unit in &board.units {
            assert_eq!(unit.fuel().fixture()?.current, 512, "unit {}", unit.id());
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
        resolve_orders(&mut board, &[(truck_id, SupplyOrder::LoadCrates(2))], 1);
        assert_eq!(board.buildings.get_mut(0).fixture()?.stock.current, 0);
        let truck = board.units.iter().find(|unit| unit.id() == "4").fixture()?;
        assert_eq!(occupied_berths(&board, truck), 2);
        assert_eq!(truck.supply_cargo.first().fixture()?.current, 20);
        resolve_orders(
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
            let changes = resolve_orders(
                &mut board,
                &[(
                    id,
                    SupplyOrder::PickUpGroundFreight {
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
                    position: Coordinate::new(3, 1),
                    kind,
                },
                SupplyOrder::PickUpGroundFreight {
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
                resolve_orders(&mut board, &[(id, action)], 1);
                assert_eq!(board.supply_crates.len(), 1);
                assert!(board.units.first().fixture()?.supply_cargo.is_empty());
            }
        }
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
        resolve_orders(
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
        resolve_orders(
            &mut board,
            &[(
                id,
                SupplyOrder::PickUpGroundFreight {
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
        resolve_orders(&mut board, &[(id, SupplyOrder::LoadCrates(1))], 1);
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
        resolve_orders(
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
