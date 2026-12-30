//! Factory orders are accepted with the turn and settled on the authoritative board.
mod fuel;

use crate::{
    map::Coordinate,
    movement,
    player_number::PlayerNumber,
    scenario::{
        Building, BuildingKind, Direction, FactoryIdSeat, ResourceKind, Scenario, Supplies, Unit,
        UnitId, UnitKind,
    },
    supplies::{self, CargoStock, GroundSupplyCrate, SupplyOrder},
    turns::{
        CoordinateInput, CrateUnloadInput, ResolutionIssue, TurnReport, UnitOrderInput,
        UnloadOrderInput,
    },
    unit_order::{Journey, OrderAction, UnitOrder, UnitOrderKind},
};
pub(crate) use fuel::deployment_fuel;
use fuel::{FuelDraw, RefineryStock};
use juniper::{GraphQLEnum, GraphQLInputObject, GraphQLObject, graphql_object};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

const BUILD_TURNS: i32 = 2;
pub(crate) const PRODUCTION_SLOTS: i32 = 4;
const SUPPLY_CRATE_COST: i32 = 64;

#[derive(Clone, Copy)]
pub(crate) enum CrateDelivery {
    Immediate,
    LegacyProduction,
}

#[derive(Clone, GraphQLObject)]
struct FactoryPrice {
    kind: UnitKind,
    cost: i32,
}

fn unit_cost(kind: UnitKind) -> i32 {
    let base_cost = match kind {
        UnitKind::Infantry => 1_024,
        UnitKind::Truck => 2_048,
        UnitKind::FieldGun => 4_096,
        UnitKind::Tank => 8_192,
    };
    let starting_supplies = Supplies::for_kind(kind).current();
    let supply_cost = starting_supplies * SUPPLY_CRATE_COST / supplies::rules().crate_capacity;
    base_cost + supply_cost
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub(crate) enum FactoryProduct {
    Infantry,
    Truck,
    FieldGun,
    Tank,
    SupplyCrate,
}

impl FactoryProduct {
    pub(crate) fn unit_kind(self) -> Option<UnitKind> {
        match self {
            Self::Infantry => Some(UnitKind::Infantry),
            Self::Truck => Some(UnitKind::Truck),
            Self::FieldGun => Some(UnitKind::FieldGun),
            Self::Tank => Some(UnitKind::Tank),
            Self::SupplyCrate => None,
        }
    }

    pub(crate) fn cost(self) -> i32 {
        self.unit_kind().map_or(SUPPLY_CRATE_COST, unit_cost)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct FactoryUnit {
    pub(crate) id: UnitId,
    pub(crate) factory: Coordinate,
    pub(crate) kind: UnitKind,
    pub(crate) turns_left: i32,
}

impl FactoryUnit {
    pub(crate) fn belongs_to(self, buildings: &[Building], player: PlayerNumber) -> bool {
        factory_owner(buildings, self.factory) == Some(player)
    }

    pub(crate) fn deployed_unit(
        self,
        player: PlayerNumber,
        destination: Coordinate,
        fuel: i32,
    ) -> Unit {
        Unit::starting(
            self.id,
            player,
            self.kind,
            destination,
            Some(deployment_facing(player, self.factory, destination)),
        )
        .with_starting_fuel(fuel)
    }
}

#[graphql_object]
impl FactoryUnit {
    fn id(&self) -> String {
        self.id.to_string()
    }

    fn factory(&self) -> Coordinate {
        self.factory
    }

    fn kind(&self) -> UnitKind {
        self.kind
    }

    fn turns_left(&self) -> i32 {
        self.turns_left
    }
}

#[derive(Clone, Default, GraphQLInputObject, Serialize, Deserialize)]
pub struct FactoryOrdersInput {
    pub(crate) purchases: Vec<FactoryPurchaseInput>,
    pub(crate) deployments: Vec<FactoryDeploymentInput>,
    // Older clients and recordings omit this part of a factory plan.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) crate_deployments: Option<Vec<FactoryCrateDeploymentInput>>,
}

impl FactoryOrdersInput {
    pub(crate) fn is_empty(&self) -> bool {
        self.purchases.is_empty()
            && self.deployments.is_empty()
            && self.crate_deployments.as_ref().is_none_or(Vec::is_empty)
    }
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct FactoryPurchaseInput {
    pub(crate) factory: CoordinateInput,
    pub(crate) product: FactoryProduct,
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct FactoryCrateDeploymentInput {
    pub(crate) factory: CoordinateInput,
    pub(crate) destination: CoordinateInput,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub(crate) enum ExitCrate {
    Load,
    Leave,
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct FactoryDeploymentInput {
    /// Loaded at the factory before the first movement or ambush.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) preload: Option<DeploymentCargoInput>,
    /// Destinations for cargo loaded before departure.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) unloads: Option<Vec<UnloadOrderInput>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) crate_unloads: Option<Vec<CrateUnloadInput>>,
    /// Choice when deploying a truck onto a visible or planned supply crate.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) exit_crate: Option<ExitCrate>,
    pub(crate) unit_id: String,
    pub(crate) destination: CoordinateInput,
    /// Starts at the deployment square. Use just that square and an
    /// attack direction to attack in place.
    pub(crate) path: Option<Vec<CoordinateInput>>,
    pub(crate) attack_direction: Option<Direction>,
    /// Crates or drums to load at the final depot or friendly refinery.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) load_crates: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) refinery_fuel: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) pickup_ground_freight: Option<ResourceKind>,
}

impl FactoryDeploymentInput {
    pub(crate) fn stationary(unit_id: UnitId, destination: CoordinateInput) -> Self {
        Self {
            unit_id: unit_id.to_string(),
            preload: None,
            unloads: None,
            crate_unloads: None,
            exit_crate: None,
            destination,
            path: None,
            attack_direction: None,
            load_crates: None,
            refinery_fuel: None,
            pickup_ground_freight: None,
        }
    }
}

#[derive(Clone, Copy, Debug, GraphQLObject)]
struct FactoryPurchase {
    factory: Coordinate,
    product: FactoryProduct,
}

#[derive(Clone, Copy, Debug, GraphQLObject)]
struct FactoryCrateDeployment {
    #[graphql(ignore)]
    truck: Option<UnitId>,
    factory: Coordinate,
    destination: Coordinate,
}

#[derive(Clone, Debug)]
struct FactoryDeployment {
    preload: Option<DeploymentCargo>,
    exit_crate: Option<ExitCrate>,
    unit: Unit,
    destination: Coordinate,
    fuel: FuelDraw,
    order: UnitOrder,
}

#[graphql_object]
impl FactoryDeployment {
    fn preload(&self) -> Option<&DeploymentCargo> {
        self.preload.as_ref()
    }

    fn exit_crate(&self) -> Option<ExitCrate> {
        self.exit_crate
    }

    fn unit_id(&self) -> String {
        self.unit.unit_id().to_string()
    }

    fn destination(&self) -> Coordinate {
        self.destination
    }

    fn path(&self) -> &[Coordinate] {
        // A deployment hold has no route, even when the truck loads freight.
        if self.order.kind() == UnitOrderKind::Hold {
            &[]
        } else {
            self.order.path()
        }
    }

    fn attack_direction(&self) -> Option<Direction> {
        self.order.arrival_direction()
    }

    fn load_crates(&self) -> i32 {
        self.order.supply().map_or(0, SupplyOrder::load_count) as i32
    }

    fn refinery_fuel(&self) -> Option<i32> {
        self.order.supply().and_then(SupplyOrder::refinery_fuel)
    }

    fn pickup_ground_freight(&self) -> Option<ResourceKind> {
        self.order.supply().and_then(SupplyOrder::ground_freight)
    }
}

#[derive(Clone, Debug, Default, GraphQLObject)]
pub(crate) struct FactoryOrders {
    purchases: Vec<FactoryPurchase>,
    deployments: Vec<FactoryDeployment>,
    crate_deployments: Vec<FactoryCrateDeployment>,
}

#[derive(Clone, Debug, PartialEq, Eq, GraphQLObject, Serialize, Deserialize)]
pub(crate) struct FactoryCrateStock {
    pub(crate) factory: Coordinate,
    /// Only completed crates can be deployed or loaded.
    pub(crate) count: i32,
    /// One countdown per crate still in production.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) turns_left: Vec<i32>,
}

impl FactoryCrateStock {
    pub(crate) fn belongs_to(&self, buildings: &[Building], player: PlayerNumber) -> bool {
        factory_owner(buildings, self.factory) == Some(player)
    }
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct FactoryCargoInput {
    pub(crate) crates: i32,
    pub(crate) passengers: Vec<String>,
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct DeploymentCargoInput {
    pub(crate) crates: i32,
    pub(crate) passengers: Vec<String>,
    /// Individual contents, including a possible partially filled drum.
    pub(crate) drums: Vec<i32>,
}

#[derive(Clone, Debug)]
struct DeploymentCargo {
    crates: i32,
    passengers: Vec<Unit>,
    dismounts: Vec<UnitOrder>,
    drums: Vec<i32>,
}

#[graphql_object]
impl DeploymentCargo {
    fn crates(&self) -> i32 {
        self.crates
    }

    fn passengers(&self) -> Vec<String> {
        self.passengers
            .iter()
            .map(|unit| unit.unit_id().to_string())
            .collect()
    }

    fn drums(&self) -> &[i32] {
        &self.drums
    }
}

#[derive(Clone, Debug)]
pub struct FactoryCargo {
    pub(crate) crates: usize,
    pub(crate) passengers: Vec<UnitId>,
}

impl FactoryCargo {
    pub(crate) fn berths(&self) -> usize {
        self.crates + self.passengers.len()
    }
}

#[derive(GraphQLObject)]
pub(crate) struct FactorySnapshot {
    build_turns: i32,
    production_slots: i32,
    catalog: Vec<FactoryPrice>,
    units: Vec<FactoryUnit>,
    crate_price: i32,
    crate_stock: Vec<FactoryCrateStock>,
    submitted: FactoryOrders,
}

impl FactorySnapshot {
    pub(crate) fn new(scenario: &Scenario, player: PlayerNumber, submitted: FactoryOrders) -> Self {
        let units = scenario
            .factory_units
            .iter()
            .filter(|unit| unit.belongs_to(&scenario.buildings, player))
            .copied()
            .collect();
        Self {
            build_turns: BUILD_TURNS,
            production_slots: PRODUCTION_SLOTS,
            catalog: [
                UnitKind::Infantry,
                UnitKind::Truck,
                UnitKind::FieldGun,
                UnitKind::Tank,
            ]
            .into_iter()
            .map(|kind| FactoryPrice {
                kind,
                cost: unit_cost(kind),
            })
            .collect(),
            units,
            crate_price: SUPPLY_CRATE_COST,
            crate_stock: scenario
                .factory_crates
                .iter()
                .filter(|stock| stock.belongs_to(&scenario.buildings, player))
                .cloned()
                .collect(),
            submitted,
        }
    }
}

fn factory_owner(buildings: &[Building], position: Coordinate) -> Option<PlayerNumber> {
    buildings
        .iter()
        .find(|building| {
            building.kind == BuildingKind::Factory
                && building.position == position
                && !building.is_destroyed()
        })
        .and_then(|building| building.owner)
}

pub(crate) fn can_supply_combat_units(scenario: &Scenario, player: PlayerNumber) -> bool {
    let has_deployable_reinforcement = scenario.factory_units.iter().any(|unit| {
        unit.kind.is_combat()
            && unit.belongs_to(&scenario.buildings, player)
            && has_deployment_square(scenario, unit.factory, unit.kind)
    });
    if has_deployable_reinforcement {
        return true;
    }

    let can_fund_infantry = scenario.purse(player).dollars() >= unit_cost(UnitKind::Infantry)
        || scenario
            .cash_income(player)
            .is_some_and(|income| income.dollars() > 0);
    if !can_fund_infantry {
        return false;
    }

    scenario.buildings.iter().any(|building| {
        building.kind == BuildingKind::Factory
            && building.owner == Some(player)
            && !building.is_destroyed()
            && has_deployment_square(scenario, building.position, UnitKind::Infantry)
    }) && scenario
        .available_factory_unit_ids(factory_id_seat(player))
        .is_ok_and(|mut ids| ids.next().is_some())
}

pub(crate) fn factory_id_seat(player: PlayerNumber) -> FactoryIdSeat {
    FactoryIdSeat {
        index: player.index(),
        count: PlayerNumber::ALL.len(),
    }
}

fn coordinate(input: &CoordinateInput) -> Result<Coordinate, &'static str> {
    let x = u16::try_from(input.x).map_err(|_| "factory order is outside the map.")?;
    let y = u16::try_from(input.y).map_err(|_| "factory order is outside the map.")?;
    Ok(Coordinate::new(x, y))
}

pub(crate) fn passable(scenario: &Scenario, kind: UnitKind, destination: Coordinate) -> bool {
    let Some(terrain) = scenario.map.tile_at(destination) else {
        return false;
    };
    movement::rules().into_iter().any(|rule| {
        rule.kind == kind
            && rule
                .entry_cost(terrain)
                .is_some_and(|cost| cost <= rule.budget)
    })
}

/// A refinery in any of the eight neighboring squares serves every factory exit.
pub(crate) fn refinery_in_range(factory: Coordinate, refinery: Coordinate) -> bool {
    (factory.x() - refinery.x()).abs() <= 1 && (factory.y() - refinery.y()).abs() <= 1
}

fn has_deployment_square(scenario: &Scenario, factory: Coordinate, kind: UnitKind) -> bool {
    // Occupancy can change. Only terrain rules permanently rule out deployment.
    [(0, 0), (-1, 0), (1, 0), (0, -1), (0, 1)]
        .into_iter()
        .filter_map(|(dx, dy)| {
            let x = u16::try_from(factory.x() + dx).ok()?;
            let y = u16::try_from(factory.y() + dy).ok()?;
            Some(Coordinate::new(x, y))
        })
        .any(|destination| passable(scenario, kind, destination))
}

#[derive(Default)]
pub(crate) struct FactoryPlanDraft {
    purchases: Vec<FactoryPurchase>,
    pub(crate) deployments: Vec<DeploymentDraft>,
    crate_deployments: Vec<FactoryCrateDeployment>,
    pub(crate) reservations: CargoReservations,
}

/// A single plan shares factory inventory and freight exits with truck orders.
#[derive(Default)]
pub(crate) struct CargoReservations {
    passengers: BTreeSet<UnitId>,
    remaining_crates: BTreeMap<Coordinate, i32>,
    pub(crate) crate_exits: BTreeSet<Coordinate>,
}

impl CargoReservations {
    /// Start with opening stock, credit purchases, then reserve from the same
    /// balance for placements, departing trucks and destination pickups.
    fn available_crates(&mut self, scenario: &Scenario, factory: Coordinate) -> &mut i32 {
        self.remaining_crates.entry(factory).or_insert_with(|| {
            scenario
                .factory_crates
                .iter()
                .find(|stock| stock.factory == factory)
                .map_or(0, |stock| stock.count)
        })
    }

    fn reserve_crates(
        &mut self,
        scenario: &Scenario,
        factory: Coordinate,
        count: i32,
    ) -> Result<(), &'static str> {
        if count == 0 {
            return Ok(());
        }
        let available = self.available_crates(scenario, factory);
        if count > *available {
            return Err("the factory does not have enough ready supply crates.");
        }
        *available -= count;
        Ok(())
    }
}

pub(crate) struct DeploymentDraft {
    preload: Option<DeploymentCargo>,
    exit_crate: Option<ExitCrate>,
    pub(crate) unit: Unit,
    pub(crate) destination: Coordinate,
    fuel: FuelDraw,
    pub(crate) legacy_origin: Option<Coordinate>,
    pub(crate) input: UnitOrderInput,
}

impl DeploymentDraft {
    pub(crate) fn carries(&self, id: UnitId) -> bool {
        self.preload
            .as_ref()
            .is_some_and(|load| load.passengers.iter().any(|unit| unit.unit_id() == id))
    }

    pub(crate) fn preloaded_freight(&self) -> usize {
        self.preload
            .as_ref()
            .map_or(0, |load| load.crates as usize + load.drums.len())
    }

    fn new(
        player: PlayerNumber,
        queued: FactoryUnit,
        destination: Coordinate,
        input: FactoryDeploymentInput,
        fuel: FuelDraw,
    ) -> Result<Self, &'static str> {
        let (path, legacy_origin) = match input.path {
            Some(path) => {
                let origin = match path.first().map(coordinate).transpose()? {
                    Some(start) if start == destination => None,
                    // Older clients routed through the chosen square from the factory.
                    Some(start)
                        if start == queued.factory
                            && path.get(1).map(coordinate).transpose()? == Some(destination) =>
                    {
                        Some(start)
                    }
                    _ => return Err("the route must start at the chosen deployment square."),
                };
                (path, origin)
            }
            None if input.attack_direction.is_none() => (vec![input.destination], None),
            None => return Err("a factory attack move needs a route."),
        };
        Ok(Self {
            preload: None,
            exit_crate: input.exit_crate,
            unit: queued.deployed_unit(player, destination, fuel.total()),
            fuel,
            destination,
            legacy_origin,
            input: UnitOrderInput {
                unit_id: input.unit_id,
                path,
                direction: input.attack_direction,
                attack_move: input.attack_direction.map(|_| true),
                ambush: None,
                stand_ground: None,
                dig_in: None,
                sabotage: None,
                indirect_fire: None,
                unloads: input.unloads,
                load_crates: input.load_crates,
                refinery_fuel: input.refinery_fuel,
                pickup_ground_freight: input.pickup_ground_freight,
                factory_cargo: None,
                crate_unloads: input.crate_unloads,
            },
        })
    }
}

/// Older routes included deployment as their first step. Validate that input
/// before trimming it, and preserve attack readiness at the deployed position.
pub(crate) fn normalize_deployment_order(
    unit_id: UnitId,
    destination: Coordinate,
    order: Option<UnitOrder>,
) -> Result<UnitOrder, &'static str> {
    let Some(mut order) = order else {
        return Ok(UnitOrder::hold(unit_id, destination));
    };
    if order.path().first() != Some(&destination) {
        let path = order
            .path()
            .get(1..)
            .ok_or("a factory deployment needs a route.")?;
        if path.first() != Some(&destination) {
            return Err("the route must start at the chosen deployment square.");
        }
        let journey = Journey::from_path(path.to_vec())?;
        order.action = match order.action {
            OrderAction::AttackMove { facing, .. } => OrderAction::AttackMove { journey, facing },
            OrderAction::Transport(mut plan) => {
                plan.journey = journey;
                OrderAction::Transport(plan)
            }
            _ => match journey {
                Journey::Moving(route) => OrderAction::Move(route),
                Journey::Stationary(position) => OrderAction::Hold(position),
            },
        };
    }
    Ok(order)
}

fn deployment_facing(
    player: PlayerNumber,
    factory: Coordinate,
    destination: Coordinate,
) -> Direction {
    Direction::between(factory, destination).unwrap_or(match player {
        PlayerNumber::Player1 => Direction::East,
        PlayerNumber::Player2 => Direction::West,
    })
}

impl FactoryPlanDraft {
    pub(crate) fn prepare(
        scenario: &Scenario,
        observed: &Scenario,
        player: PlayerNumber,
        orders: &[UnitOrderInput],
        input: FactoryOrdersInput,
    ) -> Result<Self, &'static str> {
        let mut draft = Self::default();
        let mut balance = scenario.purse(player);
        let mut occupied_slots = BTreeMap::<Coordinate, i32>::new();
        for unit in &scenario.factory_units {
            if unit.turns_left > 0 {
                *occupied_slots.entry(unit.factory).or_default() += 1;
            }
        }
        let mut unit_count = 0_usize;
        for FactoryPurchaseInput { factory, product } in input.purchases {
            let factory = coordinate(&factory)?;
            if factory_owner(&scenario.buildings, factory) != Some(player) {
                return Err(match product.unit_kind() {
                    Some(_) => "you can only purchase units at your own intact factories.",
                    None => "you can only purchase supply crates at your own intact factories.",
                });
            }
            if product.unit_kind().is_some() {
                let used = occupied_slots.entry(factory).or_default();
                if *used >= PRODUCTION_SLOTS {
                    return Err("all unit production slots at this factory are in use.");
                }
                *used += 1;
                unit_count += 1;
            } else {
                let available = draft.reservations.available_crates(scenario, factory);
                *available = available
                    .checked_add(1)
                    .ok_or("the factory cannot hold more supply crates.")?;
            }
            balance.debit(product.cost())?;
            draft.purchases.push(FactoryPurchase { factory, product });
        }
        if let Some(last_unit) = unit_count.checked_sub(1)
            && scenario
                .available_factory_unit_ids(factory_id_seat(player))?
                .nth(last_unit)
                .is_none()
        {
            return Err("no more unit ids are available.");
        }
        for deployment in input.crate_deployments.unwrap_or_default() {
            let factory = coordinate(&deployment.factory)?;
            if factory_owner(&scenario.buildings, factory) != Some(player) {
                return Err("you can only deploy crates from your own intact factories.");
            }
            let destination = coordinate(&deployment.destination)?;
            if !supplies::legal_crate_exit(observed, player, factory, destination)
                || !draft.reservations.crate_exits.insert(destination)
            {
                return Err(
                    "choose a distinct square beside the factory without enemies or freight.",
                );
            }
            draft.reservations.reserve_crates(scenario, factory, 1)?;
            let truck = observed.units.iter().find(|unit| {
                unit.kind() == UnitKind::Truck
                    && unit.player_number() == player
                    && unit.board_position() == Some(destination)
            });
            draft.crate_deployments.push(FactoryCrateDeployment {
                truck: truck.map(Unit::unit_id),
                factory,
                destination,
            });
        }
        if input.deployments.is_empty() {
            return Ok(draft);
        }
        let mut stock = RefineryStock::for_plan(observed, player, orders, &input.deployments)?;
        let occupied: BTreeMap<_, _> = observed
            .units
            .iter()
            .filter_map(|unit| unit.board_position().map(|position| (position, unit)))
            .collect();
        let mut exits = BTreeSet::new();
        for mut deployment in input.deployments {
            let unit_id = UnitId::parse(&deployment.unit_id).ok_or("invalid factory unit id.")?;
            let unit = scenario
                .factory_units
                .iter()
                .find(|unit| {
                    unit.id == unit_id
                        && unit.turns_left == 0
                        && unit.belongs_to(&scenario.buildings, player)
                })
                .ok_or("you can only deploy units ready at your own intact factories.")?;
            let destination = coordinate(&deployment.destination)?;
            let at_factory = destination == unit.factory;
            let adjacent = Direction::between(unit.factory, destination).is_some();
            if !(at_factory || adjacent) || !passable(scenario, unit.kind, destination) {
                return Err("choose a passable square on or beside the factory.");
            }
            if !draft.reservations.passengers.insert(unit_id) {
                return Err("a factory unit can only be deployed or loaded once per turn.");
            }
            let preload = deployment.preload.take();
            let mut spawn =
                DeploymentDraft::new(player, *unit, destination, deployment, stock.draw(unit))?;
            if let Some(load) = preload {
                let cargo = DeploymentCargo::prepare(
                    scenario,
                    unit.factory,
                    &mut spawn.unit,
                    load,
                    &mut draft.reservations,
                )?;
                stock.fill_drums(unit.factory, &mut spawn.fuel, &cargo.drums)?;
                spawn.preload = Some(cargo);
            }
            let placement = draft
                .crate_deployments
                .iter_mut()
                .find(|order| order.destination == destination);
            if unit.kind == UnitKind::Truck {
                if let Some(placement) = placement {
                    // A crate placed onto a truck loads by default. Placing the
                    // truck second lets the player leave that crate on the ground.
                    if spawn.exit_crate != Some(ExitCrate::Leave) {
                        placement.truck = Some(unit_id);
                    }
                } else if let Some(choice) = spawn.exit_crate {
                    let freight = observed
                        .supply_crates
                        .iter()
                        .find(|freight| {
                            freight.position == destination
                                && freight.stock.kind == ResourceKind::Supply
                        })
                        .ok_or("deployment requires a visible supply crate at the exit.")?;
                    if choice == ExitCrate::Load {
                        spawn.unit.supply_cargo.push(freight.stock.clone());
                    }
                }
            } else if spawn.exit_crate.is_some() {
                return Err("only a truck can choose a crate at deployment.");
            }
            if spawn.exit_crate.is_some()
                && spawn.input.pickup_ground_freight.is_some()
                && spawn.input.path.last().map(coordinate).transpose()? == Some(destination)
            {
                return Err("choose the exit crate only once.");
            }
            let loading = spawn.input.load_crates.is_some_and(|count| count > 0)
                || spawn.input.pickup_ground_freight.is_some();
            if loading {
                let pickup = spawn
                    .input
                    .path
                    .last()
                    .ok_or("a deployment pickup needs a destination.")?;
                let position = coordinate(pickup)?;
                let depot = observed.buildings.iter().any(|building| {
                    building.position == position
                        && !building.is_destroyed()
                        && building.kind.resource_kind().is_some()
                });
                if !depot && supplies::refinery_fuel_at(observed, position, player).is_none() {
                    return Err("deployment pickup must end on a depot or friendly refinery.");
                }
            }
            if let Some(truck) = occupied.get(&destination) {
                // A stationary deployment beside the factory can reserve a berth
                // instead of a map exit. Validate the truck's order with the plan.
                if !adjacent
                    || unit.kind != UnitKind::Infantry
                    || spawn.input.path.len() != 1
                    || spawn.input.direction.is_some()
                    || observed.loading_pair(&spawn.unit, truck).is_none()
                {
                    return Err("each factory deployment needs its own available exit.");
                }
                spawn.unit.board(truck.unit_id());
            } else if !exits.insert(destination) {
                return Err("each factory deployment needs its own available exit.");
            }
            draft.deployments.push(spawn);
        }
        Ok(draft)
    }

    /// Project opening cargo for fuel costs and both berth checks. Resolve
    /// against the actual board only after contested exits have settled.
    pub(crate) fn project(&self, scenario: &Scenario) -> Option<Scenario> {
        if self.deployments.is_empty()
            && self
                .crate_deployments
                .iter()
                .all(|drop| drop.truck.is_none())
        {
            return None;
        }
        let mut board = scenario.clone();
        board
            .units
            .extend(self.deployments.iter().map(|spawn| spawn.unit.clone()));
        for load in self
            .deployments
            .iter()
            .filter_map(|spawn| spawn.preload.as_ref())
        {
            board.units.extend(load.passengers.iter().cloned());
        }
        for id in self.crate_deployments.iter().filter_map(|drop| drop.truck) {
            if let Some(truck) = board.units.iter_mut().find(|unit| unit.unit_id() == id) {
                truck.supply_cargo.push(full_supply_crate());
            }
        }
        Some(board)
    }

    pub(crate) fn accept(
        mut self,
        orders: Vec<UnitOrder>,
        battlefield: &mut Vec<UnitOrder>,
    ) -> Result<FactoryOrders, &'static str> {
        if orders.len() != self.deployments.len() {
            return Err("a factory deployment needs an order.");
        }
        // A follow-up belongs to the spawn. If its exit is contested neither
        // the passenger nor its order may enter the movement timeline.
        for spawn in &mut self.deployments {
            if let Some(load) = &mut spawn.preload {
                load.dismounts = battlefield
                    .extract_if(.., |order| {
                        load.passengers
                            .iter()
                            .any(|unit| unit.unit_id() == order.unit_id)
                    })
                    .collect();
            }
        }
        let deployments = self
            .deployments
            .into_iter()
            .zip(orders)
            .map(|(deployment, order)| FactoryDeployment {
                preload: deployment.preload,
                exit_crate: deployment.exit_crate,
                unit: deployment.unit,
                destination: deployment.destination,
                fuel: deployment.fuel,
                order,
            })
            .collect();
        Ok(FactoryOrders {
            purchases: self.purchases,
            deployments,
            crate_deployments: self.crate_deployments,
        })
    }
}

impl FactoryOrders {
    /// The waiting player sees the same transport orders as during planning.
    pub(crate) fn unloading_orders(&self) -> impl Iterator<Item = &UnitOrder> {
        self.deployments.iter().flat_map(|deployment| {
            let truck = &deployment.order;
            let unloading = !truck.unloads().is_empty() || !truck.crate_unloads().is_empty();
            let dismounts = deployment.preload.iter().flat_map(|load| &load.dismounts);
            unloading.then_some(truck).into_iter().chain(dismounts)
        })
    }

    pub(crate) fn apply_purchases(
        &self,
        scenario: &mut Scenario,
        player: PlayerNumber,
        crate_delivery: CrateDelivery,
    ) -> Result<(), &'static str> {
        let seat = factory_id_seat(player);
        for &FactoryPurchase { factory, product } in &self.purchases {
            scenario.debit_purse(player, product.cost())?;
            if let Some(kind) = product.unit_kind() {
                let id = scenario.allocate_factory_unit_id(seat)?;
                scenario.factory_units.push(FactoryUnit {
                    id,
                    factory,
                    kind,
                    turns_left: BUILD_TURNS,
                });
            } else {
                purchase_supply_crate(scenario, factory, crate_delivery);
            }
        }
        Ok(())
    }
}

fn purchase_supply_crate(scenario: &mut Scenario, factory: Coordinate, delivery: CrateDelivery) {
    let (count, countdown) = match delivery {
        CrateDelivery::Immediate => (1, None),
        CrateDelivery::LegacyProduction => (0, Some(BUILD_TURNS)),
    };
    if let Some(stock) = scenario
        .factory_crates
        .iter_mut()
        .find(|stock| stock.factory == factory)
    {
        stock.count = stock.count.saturating_add(count);
        stock.turns_left.extend(countdown);
    } else {
        scenario.factory_crates.push(FactoryCrateStock {
            factory,
            count,
            turns_left: countdown.into_iter().collect(),
        });
    }
}

#[derive(Default)]
pub(crate) struct Deployments {
    pub(crate) ids: BTreeSet<UnitId>,
    pub(crate) orders: Vec<UnitOrder>,
}

pub(crate) fn deploy(
    scenario: &mut Scenario,
    orders: &mut [FactoryOrders],
    issues: &mut Vec<ResolutionIssue>,
) -> Deployments {
    let occupied: BTreeSet<_> = scenario
        .units
        .iter()
        .filter_map(Unit::board_position)
        .collect();
    let mut exits = BTreeMap::new();
    let mut passengers = Vec::new();
    for deployment in orders
        .iter_mut()
        .flat_map(|plan| plan.deployments.drain(..))
    {
        let unit = &deployment.unit;
        let Some(queued) = scenario.factory_units.iter().find(|queued| {
            queued.id == unit.unit_id()
                && queued.kind == unit.kind()
                && queued.turns_left == 0
                && queued.belongs_to(&scenario.buildings, unit.player_number())
        }) else {
            issues.push(ResolutionIssue::DeploymentUnavailable(unit.unit_id()));
            continue;
        };
        if unit.carrier_id().is_some() {
            if scenario.physical_position(unit) == Some(deployment.destination) {
                passengers.push((deployment, queued.factory));
            }
            continue;
        }
        if occupied.contains(&deployment.destination) {
            continue;
        }
        // Neither side deploys through a contested exit.
        exits
            .entry(deployment.destination)
            .and_modify(|claim| *claim = None)
            .or_insert(Some((deployment, queued.factory)));
    }

    let mut deployed = Deployments::default();
    for (deployment, factory) in exits.into_values().flatten().chain(passengers) {
        let unit = deployment.unit;
        let id = unit.unit_id();
        if let Some(load) = &deployment.preload
            && !load.available(scenario, factory)
        {
            issues.push(ResolutionIssue::DeploymentUnavailable(id));
            continue;
        }
        if !deployment
            .fuel
            .withdraw(scenario, unit.player_number(), factory)
        {
            issues.push(ResolutionIssue::DeploymentUnavailable(id));
            continue;
        }
        if let Some(load) = deployment.preload {
            if let Some(stock) = scenario
                .factory_crates
                .iter_mut()
                .find(|stock| stock.factory == factory)
            {
                stock.count -= load.crates;
            }
            for passenger in load.passengers {
                deployed.ids.insert(passenger.unit_id());
                if !load
                    .dismounts
                    .iter()
                    .any(|order| order.unit_id == passenger.unit_id())
                {
                    deployed
                        .orders
                        .push(UnitOrder::hold(passenger.unit_id(), deployment.destination));
                }
                scenario.units.push(passenger);
            }
            deployed.orders.extend(load.dismounts);
        }
        // A preload alone never collects ground freight. A planned exit crate
        // is settled separately by deploy_crates, even on a concealed blocker.
        if deployment.exit_crate == Some(ExitCrate::Load)
            && !orders
                .iter()
                .flat_map(|p| &p.crate_deployments)
                .any(|drop| drop.truck == Some(id))
        {
            scenario
                .supply_crates
                .retain(|freight| freight.position != deployment.destination);
        }
        deployed.ids.insert(id);
        scenario.units.push(unit);
        deployed.orders.push(deployment.order);
    }
    scenario
        .factory_units
        .retain(|unit| !deployed.ids.contains(&unit.id));
    deployed
}

/// Resolve after unit deployment, so an opposing reinforcement can block a drop.
pub(crate) fn deploy_crates(
    scenario: &mut Scenario,
    orders: &[FactoryOrders],
    reports: &mut [TurnReport; 2],
) {
    let mut exits = BTreeMap::new();
    for order in orders.iter().flat_map(|plan| &plan.crate_deployments) {
        // Contested squares leave both factories' crates ready.
        exits
            .entry(order.destination)
            .and_modify(|claim| *claim = None)
            .or_insert(Some(order));
    }
    for (destination, claim) in exits {
        let Some(order) = claim else {
            continue;
        };
        let factory = order.factory;
        let Some(player) = factory_owner(&scenario.buildings, factory) else {
            continue;
        };
        if !supplies::legal_crate_exit(scenario, player, factory, destination) {
            continue;
        }
        if let Some(id) = order.truck {
            if let Some(truck) = scenario
                .units
                .iter_mut()
                .find(|unit| unit.unit_id() == id && unit.board_position() == Some(destination))
            {
                load_crates(
                    truck,
                    &scenario.buildings,
                    &mut scenario.factory_crates,
                    factory,
                    1,
                );
            }
            continue;
        }
        let Some(stock) = scenario
            .factory_crates
            .iter_mut()
            .find(|stock| stock.factory == factory && stock.count > 0)
        else {
            continue;
        };
        stock.count -= 1;
        let freight = GroundSupplyCrate {
            position: destination,
            stock: full_supply_crate(),
        };
        reports[player.index()]
            .deployed_crates
            .push(freight.clone());
        scenario.supply_crates.push(freight);
    }
}

fn full_supply_crate() -> CargoStock {
    CargoStock::new(ResourceKind::Supply, supplies::rules().crate_capacity)
}

pub(crate) fn finish_production(scenario: &mut Scenario) {
    scenario.factory_crates.retain_mut(|stock| {
        if factory_owner(&scenario.buildings, stock.factory).is_none() {
            return false;
        }
        // Only format 5 replays have crates in production.
        stock.turns_left.retain_mut(|turns| {
            *turns -= 1;
            if *turns == 0 {
                stock.count = stock.count.saturating_add(1);
            }
            *turns > 0
        });
        stock.count > 0 || !stock.turns_left.is_empty()
    });
    scenario
        .factory_units
        .retain(|unit| factory_owner(&scenario.buildings, unit.factory).is_some());
    for unit in &mut scenario.factory_units {
        unit.turns_left = (unit.turns_left - 1).max(0);
    }
}

fn ready_passenger(unit: &FactoryUnit, factory: Coordinate) -> bool {
    let can_board = match unit.kind {
        UnitKind::Infantry | UnitKind::FieldGun => true,
        UnitKind::Truck | UnitKind::Tank => false,
    };
    unit.factory == factory && unit.turns_left == 0 && can_board
}

impl DeploymentCargo {
    fn prepare(
        scenario: &Scenario,
        factory: Coordinate,
        truck: &mut Unit,
        input: DeploymentCargoInput,
        reservations: &mut CargoReservations,
    ) -> Result<Self, &'static str> {
        if truck.kind() != UnitKind::Truck {
            return Err("only a deploying truck can start with cargo.");
        }
        let room = truck.cargo_capacity() as usize;
        if input.drums.len() > room
            || input
                .drums
                .iter()
                .any(|amount| !(1..=supplies::rules().fuel_drum_capacity).contains(amount))
        {
            return Err("choose fuel drums that fit in the truck.");
        }
        let mut passengers = Vec::new();
        if input.crates == 0 && input.passengers.is_empty() {
            if input.drums.is_empty() {
                return Err("choose cargo before loading the truck.");
            }
        } else {
            let cargo = validate_cargo(
                scenario,
                truck.player_number(),
                factory,
                room - input.drums.len(),
                FactoryCargoInput {
                    crates: input.crates,
                    passengers: input.passengers,
                },
                reservations,
            )?;
            for id in cargo.passengers {
                let queued = scenario
                    .factory_units
                    .iter()
                    .find(|unit| unit.id == id)
                    .ok_or("the factory passenger is missing.")?;
                let mut passenger = queued.deployed_unit(truck.player_number(), factory, 0);
                passenger.board(truck.unit_id());
                passengers.push(passenger);
            }
            truck
                .supply_cargo
                .extend((0..cargo.crates).map(|_| full_supply_crate()));
        }
        truck.supply_cargo.extend(
            input
                .drums
                .iter()
                .map(|&amount| CargoStock::new(ResourceKind::Fuel, amount)),
        );
        Ok(Self {
            crates: input.crates,
            passengers,
            dismounts: Vec::new(),
            drums: input.drums,
        })
    }

    fn available(&self, board: &Scenario, factory: Coordinate) -> bool {
        (self.crates == 0
            || board
                .factory_crates
                .iter()
                .any(|stock| stock.factory == factory && stock.count >= self.crates))
            && self.passengers.iter().all(|passenger| {
                board.factory_units.iter().any(|queued| {
                    queued.id == passenger.unit_id()
                        && queued.kind == passenger.kind()
                        && ready_passenger(queued, factory)
                })
            })
    }
}

pub(crate) fn validate_cargo(
    scenario: &Scenario,
    player: PlayerNumber,
    factory: Coordinate,
    room: usize,
    input: FactoryCargoInput,
    reservations: &mut CargoReservations,
) -> Result<FactoryCargo, &'static str> {
    if factory_owner(&scenario.buildings, factory) != Some(player) {
        return Err("loading factory cargo requires your own intact factory at the destination.");
    }
    let crates = usize::try_from(input.crates).map_err(|_| "crate count cannot be negative.")?;
    let selected = crates + input.passengers.len();
    if selected == 0 || selected > room {
        return Err("choose factory cargo that fits in the truck's free berths.");
    }
    reservations.reserve_crates(scenario, factory, input.crates)?;
    let mut passengers = Vec::new();
    for id in input.passengers {
        let id = UnitId::parse(&id).ok_or("invalid factory unit id.")?;
        if !scenario
            .factory_units
            .iter()
            .any(|unit| unit.id == id && ready_passenger(unit, factory))
        {
            return Err("choose infantry or field guns ready at the destination factory.");
        }
        if !reservations.passengers.insert(id) {
            return Err("a factory unit can only be deployed or loaded once per turn.");
        }
        passengers.push(id);
    }
    Ok(FactoryCargo { crates, passengers })
}

pub(crate) fn load_passengers(
    truck: &Unit,
    buildings: &[Building],
    queue: &mut Vec<FactoryUnit>,
    factory: Coordinate,
    cargo: &FactoryCargo,
    room: usize,
    issues: &mut Vec<ResolutionIssue>,
) -> Vec<Unit> {
    let player = truck.player_number();
    if factory_owner(buildings, factory) != Some(player) {
        return Vec::new();
    }
    let mut boarded = Vec::new();
    for &id in &cargo.passengers {
        if boarded.len() == room {
            break;
        }
        let Some(index) = queue
            .iter()
            .position(|unit| unit.id == id && ready_passenger(unit, factory))
        else {
            issues.push(ResolutionIssue::PassengerUnavailable(id));
            continue;
        };
        let queued = queue.remove(index);
        let mut passenger = queued.deployed_unit(player, factory, 0);
        passenger.board(truck.unit_id());
        boarded.push(passenger);
    }
    boarded
}

pub(crate) fn load_crates(
    truck: &mut Unit,
    buildings: &[Building],
    stocks: &mut [FactoryCrateStock],
    factory: Coordinate,
    count: usize,
) {
    if factory_owner(buildings, factory) != Some(truck.player_number()) {
        return;
    }
    if let Some(stock) = stocks.iter_mut().find(|stock| stock.factory == factory) {
        let loaded = count.min(stock.count as usize);
        truck
            .supply_cargo
            .extend(std::iter::repeat_n(full_supply_crate(), loaded));
        stock.count -= loaded as i32;
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        combat::CombatKind,
        map::{Map, Terrain},
        map_definition::{BuildingPlacement, MapDefinition, TerrainPlacement},
        scenario::{FUEL_PER_REFINERY_PER_TURN, ResourceKind},
        supplies::{CargoStock, GroundSupplyCrate},
        test_support::{FixtureValue, TestResult},
        turns::{
            self, AcceptedTurnPlan, CrateUnloadInput, GameOutcome, Turns, UnitOrderInput,
            UnloadOrderInput,
        },
        visibility,
    };
    use serde_json::json;

    const RED: PlayerNumber = PlayerNumber::Player1;
    const BLUE: PlayerNumber = PlayerNumber::Player2;
    const WEST: Coordinate = Coordinate::new(1, 1);
    const CENTER: Coordinate = Coordinate::new(3, 1);
    const EAST: Coordinate = Coordinate::new(5, 1);

    fn board() -> TestResult<Scenario> {
        definition()?.scenario().fixture()
    }

    fn definition() -> TestResult<MapDefinition> {
        MapDefinition::parse(r#"{
            "width": 8, "height": 5, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 1, "y": 1}, "kind": "Factory", "owner": "Player1"},
                {"position": {"x": 3, "y": 1}, "kind": "Factory", "owner": "Player1"},
                {"position": {"x": 5, "y": 1}, "kind": "Factory", "owner": "Player2"},
                {"position": {"x": 0, "y": 0}, "kind": "City", "owner": "Player1"},
                {"position": {"x": 1, "y": 0}, "kind": "City", "owner": "Player1"},
                {"position": {"x": 2, "y": 0}, "kind": "City", "owner": "Player1"},
                {"position": {"x": 0, "y": 3}, "kind": "City", "owner": "Player1"},
                {"position": {"x": 1, "y": 4}, "kind": "City", "owner": "Player1"},
                {"position": {"x": 7, "y": 0}, "kind": "City", "owner": "Player2"}
            ],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 4}, "kind": "Infantry", "direction": "East", "playerNumber": "Player1"},
                {"id": 2, "position": {"x": 7, "y": 4}, "kind": "Infantry", "direction": "West", "playerNumber": "Player2"}
            ]
        }"#).fixture()
    }

    fn input(position: Coordinate) -> CoordinateInput {
        CoordinateInput {
            x: position.x(),
            y: position.y(),
        }
    }

    fn buy(factory: Coordinate, product: FactoryProduct) -> FactoryPurchaseInput {
        FactoryPurchaseInput {
            factory: input(factory),
            product,
        }
    }

    fn deploy(unit: FactoryUnit, destination: Coordinate) -> FactoryDeploymentInput {
        FactoryDeploymentInput::stationary(unit.id, input(destination))
    }

    fn drop_crates(factory: Coordinate, exits: &[Coordinate]) -> FactoryOrdersInput {
        let deployments = exits
            .iter()
            .map(|&exit| FactoryCrateDeploymentInput {
                factory: input(factory),
                destination: input(exit),
            })
            .collect();
        FactoryOrdersInput {
            crate_deployments: Some(deployments),
            ..Default::default()
        }
    }

    fn holds(board: &Scenario, player: PlayerNumber) -> TestResult<Vec<UnitOrderInput>> {
        board
            .units
            .iter()
            .filter(|unit| unit.player_number() == player)
            .map(|unit| -> TestResult<UnitOrderInput> {
                let position = board.physical_position(unit).fixture()?;
                Ok(serde_json::from_value(json!({
                    "unit_id": unit.unit_id().to_string(),
                    "path": [{"x": position.x(), "y": position.y()}],
                }))?)
            })
            .collect()
    }

    fn submit(
        turns: &mut Turns,
        board: &mut Scenario,
        player: PlayerNumber,
        factories: FactoryOrdersInput,
    ) -> TestResult {
        let issues = turns
            .submit_with_factories(
                board,
                player,
                turns.number,
                holds(board, player)?,
                factories,
            )
            .fixture()?;
        assert!(issues.is_empty(), "{issues:?}");
        Ok(())
    }

    fn accept_factories(
        board: &Scenario,
        player: PlayerNumber,
        input: FactoryOrdersInput,
    ) -> TestResult<FactoryOrders> {
        let plan =
            AcceptedTurnPlan::validate(board, player, holds(board, player)?, input).fixture()?;
        Ok(plan.factory_orders)
    }

    #[test]
    fn broken_deployments_preserve_other_reinforcements_and_purchases() -> TestResult {
        let mut board = board()?;
        let missing = FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        let unready = FactoryUnit {
            id: UnitId::parse("5").fixture()?,
            factory: CENTER,
            ..missing
        };
        let ready = FactoryUnit {
            id: UnitId::parse("6").fixture()?,
            ..unready
        };
        board.factory_units.extend([ready, unready, missing]);
        let mut turns = Turns::default();
        submit(
            &mut turns,
            &mut board,
            RED,
            FactoryOrdersInput {
                purchases: vec![buy(CENTER, FactoryProduct::SupplyCrate)],
                deployments: vec![
                    deploy(missing, Coordinate::new(1, 2)),
                    deploy(unready, Coordinate::new(3, 2)),
                    deploy(ready, CENTER),
                ],
                ..Default::default()
            },
        )?;

        // Break each guarantee after acceptance, before the second submission.
        board.factory_units.pop().fixture()?;
        board.factory_units.last_mut().fixture()?.turns_left = 1;
        let blue_orders = holds(&board, BLUE)?;
        let issues = turns.submit(&mut board, BLUE, 1, blue_orders)?;
        assert_eq!(
            issues,
            [
                ResolutionIssue::DeploymentUnavailable(missing.id),
                ResolutionIssue::DeploymentUnavailable(unready.id),
            ]
        );
        assert_eq!(turns.number, 2);
        assert!(turns.last_resolution.is_some());
        assert_eq!(board.units.len(), 3);
        assert!(board.units.iter().any(|unit| unit.unit_id() == ready.id));
        // Normal production still applies after skipping the broken deployments.
        assert_eq!(board.factory_units, [unready]);
        assert_eq!(board.factory_crates.first().fixture()?.count, 1);
        Ok(())
    }

    #[test]
    fn missing_factory_passenger_leaves_the_last_berth_for_the_next_passenger() -> TestResult {
        let mut board = board()?;
        let truck_id = UnitId::parse("20").fixture()?;
        let mut truck = Unit::starting(truck_id, RED, UnitKind::Truck, WEST, None);
        let drum = CargoStock::new(ResourceKind::Fuel, 128);
        truck.supply_cargo.push(drum.clone());
        board.units.push(truck);
        for id in ["21", "22"] {
            board.factory_units.push(FactoryUnit {
                id: UnitId::parse(id).fixture()?,
                factory: WEST,
                kind: UnitKind::Infantry,
                turns_left: 0,
            });
        }
        let mut orders = holds(&board, RED)?;
        let pickup = orders
            .iter_mut()
            .find(|order| order.unit_id == truck_id.to_string())
            .fixture()?;
        let exit = Coordinate::new(1, 2);
        pickup.crate_unloads = Some(vec![CrateUnloadInput::new(0, exit)]);
        pickup.factory_cargo = Some(FactoryCargoInput {
            crates: 0,
            passengers: board.factory_units.iter().map(FactoryUnit::id).collect(),
        });
        let mut turns = Turns::default();
        turns.submit(&mut board, RED, turns.number, orders)?;
        // A blocked unload leaves one berth. The missing passenger must not consume it.
        board.supply_crates.push(GroundSupplyCrate {
            position: exit,
            stock: drum.clone(),
        });
        let missing = *board.factory_units.first().fixture()?;
        board.factory_units.retain(|unit| unit.id != missing.id);
        let ready = board.factory_units.first().fixture()?.id;
        let blue_orders = holds(&board, BLUE)?;
        let issues = turns.submit(&mut board, BLUE, 1, blue_orders)?;
        assert_eq!(issues, [ResolutionIssue::PassengerUnavailable(missing.id)]);
        assert_eq!(turns.number, 2);
        assert!(board.factory_units.is_empty());
        let passenger = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == ready)
            .fixture()?;
        assert_eq!(passenger.carrier_id(), Some(truck_id));
        let carrier = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        assert_eq!(carrier.supply_cargo, [drum]);
        Ok(())
    }

    #[test]
    fn factory_snapshot_lists_prices_and_production_capacity() -> TestResult {
        let board = board()?;
        let snapshot = FactorySnapshot::new(&board, RED, FactoryOrders::default());
        let prices: Vec<_> = snapshot
            .catalog
            .iter()
            .map(|price| (price.kind, price.cost))
            .collect();
        assert_eq!(
            prices,
            [
                (UnitKind::Infantry, 1_072),
                (UnitKind::Truck, 2_072),
                (UnitKind::FieldGun, 4_224),
                (UnitKind::Tank, 8_224),
            ]
        );
        assert_eq!(snapshot.crate_price, 64);
        assert_eq!(snapshot.production_slots, 4);
        Ok(())
    }

    #[test]
    fn new_crates_can_deploy_alongside_a_finished_unit_before_movement() -> TestResult {
        let mut board = board()?;
        let mut turns = Turns::default();
        let purchases = FactoryOrdersInput {
            purchases: vec![buy(WEST, FactoryProduct::Infantry)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, purchases)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.factory_units.first().fixture()?.turns_left, 1);
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;

        // A crate may share a square with an allied reinforcement.
        let infantry = *board.factory_units.first().fixture()?;
        let exit = Coordinate::new(1, 2);
        let mut orders = drop_crates(WEST, &[exit, Coordinate::new(2, 1)]);
        orders.purchases = vec![buy(WEST, FactoryProduct::SupplyCrate); 2];
        orders.deployments.push(deploy(infantry, exit));
        let balance = board.purse(RED).dollars();
        submit(&mut turns, &mut board, RED, orders.clone())?;
        // A retry must not debit cash or create a second copy of the stock.
        submit(&mut turns, &mut board, RED, orders)?;
        let accepted = turns.accepted_plan(RED).fixture()?.factory_orders.clone();
        let waiting = FactorySnapshot::new(&board, RED, accepted);
        assert_eq!(waiting.submitted.crate_deployments.len(), 2);
        assert_eq!(waiting.submitted.purchases.len(), 2);
        assert!(waiting.crate_stock.is_empty());
        assert_eq!(board.purse(RED).dollars(), balance);
        assert!(board.supply_crates.is_empty());
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.purse(RED).dollars(), balance - 2 * 64 + 2_560);
        assert!(board.factory_crates.is_empty());
        let first = turns
            .last_resolution
            .as_ref()
            .fixture()?
            .frames
            .first()
            .fixture()?;
        assert_eq!(first.supply_crates.len(), 2);
        assert!(
            first
                .supply_crates
                .iter()
                .all(|c| c.stock == full_supply_crate())
        );
        assert!(first.supply_crates.iter().any(|c| c.position == exit));
        assert!(
            first.units.iter().any(|unit| {
                unit.unit_id() == infantry.id && unit.board_position() == Some(exit)
            })
        );
        Ok(())
    }

    #[test]
    fn new_and_stored_crates_share_reservations_at_the_purchasing_factory() -> TestResult {
        let mut board = board()?;
        let exit = Coordinate::new(4, 1);
        let truck = ready_truck_at_refinery(&mut board, exit)?;
        let pickup = UnitId::parse("4").fixture()?;
        board
            .units
            .push(Unit::starting(pickup, RED, UnitKind::Truck, CENTER, None));
        board.factory_crates.push(FactoryCrateStock {
            factory: CENTER,
            count: 1,
            turns_left: vec![],
        });
        let mut orders = holds(&board, RED)?;
        orders.last_mut().fixture()?.factory_cargo = Some(FactoryCargoInput {
            crates: 1,
            passengers: vec![],
        });
        let drop = Coordinate::new(3, 2);
        let mut plan = drop_crates(CENTER, &[drop]);
        plan.deployments.push(FactoryDeploymentInput {
            preload: Some(DeploymentCargoInput {
                crates: 1,
                passengers: vec![],
                drums: vec![],
            }),
            ..deploy(truck, exit)
        });
        // One placement and two truck loads need three crates at CENTER.
        plan.purchases = vec![
            buy(CENTER, FactoryProduct::SupplyCrate),
            buy(WEST, FactoryProduct::SupplyCrate),
        ];
        let mut turns = Turns::default();
        let before = board.clone();
        assert_eq!(
            turns.submit_with_factories(&mut board, RED, 1, orders.clone(), plan.clone()),
            Err("the factory does not have enough ready supply crates.")
        );
        assert!(turns.accepted_plan(RED).is_none());
        assert_eq!(board, before);

        plan.purchases.last_mut().fixture()?.factory = input(CENTER);
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let issues = turns.submit_with_factories(&mut board, RED, 1, orders, plan)?;
        assert!(issues.is_empty());
        assert!(board.factory_crates.is_empty());
        assert_eq!(board.supply_crates.first().fixture()?.position, drop);
        for id in [truck.id, pickup] {
            let carrier = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?;
            assert_eq!(carrier.supply_cargo, [full_supply_crate()]);
        }
        Ok(())
    }

    #[test]
    fn crate_deployment_loads_a_departing_truck_and_reserves_its_berth() -> TestResult {
        let mut board = board()?;
        let truck_id = UnitId::parse("3").fixture()?;
        let exit = Coordinate::new(1, 2);
        let mut truck = Unit::starting(truck_id, RED, UnitKind::Truck, exit, None);
        truck.supply_cargo = vec![full_supply_crate(); 2];
        board.units.push(truck);
        board.factory_crates.push(FactoryCrateStock {
            factory: WEST,
            count: 1,
            turns_left: vec![],
        });
        let drops = drop_crates(WEST, &[exit]);
        assert!(accept_factories(&board, RED, drops.clone()).is_err());
        let mut orders = holds(&board, RED)?;
        orders
            .last_mut()
            .fixture()?
            .path
            .push(input(Coordinate::new(2, 2)));
        let truck = board.units.last_mut().fixture()?;
        truck.supply_cargo.clear();
        truck.set_fuel_for_test(8);
        assert_eq!(
            AcceptedTurnPlan::validate(&board, RED, orders.clone(), drops.clone()).err(),
            Some("movement exceeds the unit's available fuel.")
        );
        board.units.last_mut().fixture()?.set_fuel_for_test(10);
        let mut turns = Turns::default();
        turns.submit_with_factories(&mut board, RED, 1, orders, drops)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let resolution = turns.last_resolution.as_ref().fixture()?;
        let first = resolution.frames.first().fixture()?;
        let loaded = first
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        assert_eq!(loaded.supply_cargo, [full_supply_crate()]);
        assert!(first.supply_crates.is_empty());
        assert!(
            resolution
                .reports
                .iter()
                .all(|report| report.deployed_crates.is_empty())
        );
        assert!(board.factory_crates.is_empty());
        let moved = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        assert_eq!(moved.board_position(), Some(Coordinate::new(2, 2)));
        assert_eq!(moved.fuel().fixture()?.current, 0);
        assert_eq!(moved.supply_cargo.len(), 1);
        Ok(())
    }

    #[test]
    fn truck_can_load_or_leave_a_ground_or_planned_crate_before_driving() -> TestResult {
        let exit = Coordinate::new(4, 1);
        for ground in [true, false] {
            for choice in [Some(ExitCrate::Load), Some(ExitCrate::Leave), None] {
                let mut board = board()?;
                let truck = ready_truck_at_refinery(&mut board, exit)?;
                let mut plan = FactoryOrdersInput::default();
                let stock = if ground {
                    let stock = CargoStock::new(ResourceKind::Supply, 85);
                    board.supply_crates.push(GroundSupplyCrate {
                        position: exit,
                        stock: stock.clone(),
                    });
                    stock
                } else {
                    board.factory_crates.push(FactoryCrateStock {
                        factory: CENTER,
                        count: 1,
                        turns_left: vec![],
                    });
                    plan = drop_crates(CENTER, &[exit]);
                    full_supply_crate()
                };
                plan.deployments.push(FactoryDeploymentInput {
                    exit_crate: choice,
                    path: Some(vec![input(exit), input(CENTER)]),
                    ..deploy(truck, exit)
                });
                let mut turns = Turns::default();
                submit(&mut turns, &mut board, RED, plan)?;
                submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
                let first = turns
                    .last_resolution
                    .as_ref()
                    .fixture()?
                    .frames
                    .first()
                    .fixture()?;
                let vehicle = first
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == truck.id)
                    .fixture()?;
                assert_eq!(vehicle.board_position(), Some(exit));
                if choice == Some(ExitCrate::Load) || (!ground && choice.is_none()) {
                    assert_eq!(vehicle.supply_cargo, [stock]);
                    assert!(first.supply_crates.is_empty());
                } else {
                    assert!(vehicle.supply_cargo.is_empty());
                    assert_eq!(first.supply_crates.first().fixture()?.stock, stock);
                }
                assert!(board.factory_crates.is_empty());
                assert!(board.units.iter().any(
                    |unit| unit.unit_id() == truck.id && unit.board_position() == Some(CENTER)
                ));
            }
        }
        Ok(())
    }

    #[test]
    fn factory_crates_share_stock_and_freight_exits_with_trucks() -> TestResult {
        let mut board = board()?;
        let truck_id = UnitId::parse("3").fixture()?;
        let mut truck = Unit::starting(truck_id, RED, UnitKind::Truck, WEST, None);
        truck.supply_cargo.push(full_supply_crate());
        board.units.push(truck);
        board.factory_crates.push(FactoryCrateStock {
            factory: WEST,
            count: 1,
            turns_left: vec![1],
        });
        let exit = Coordinate::new(1, 2);
        let drops = drop_crates(WEST, &[exit]);
        let mut pickup = holds(&board, RED)?;
        pickup.last_mut().fixture()?.factory_cargo = Some(FactoryCargoInput {
            crates: 1,
            passengers: vec![],
        });
        assert_eq!(
            AcceptedTurnPlan::validate(&board, RED, pickup.clone(), drops.clone()).err(),
            Some("the factory does not have enough ready supply crates.")
        );
        let mut unload = holds(&board, RED)?;
        unload.last_mut().fixture()?.crate_unloads = Some(vec![CrateUnloadInput::new(0, exit)]);
        assert!(AcceptedTurnPlan::validate(&board, RED, unload, drops.clone()).is_err());
        for invalid in [
            drop_crates(WEST, &[WEST]),
            drop_crates(WEST, &[Coordinate::new(2, 2)]),
            drop_crates(WEST, &[exit, Coordinate::new(0, 1)]),
            drop_crates(CENTER, &[Coordinate::new(2, 1)]),
            drop_crates(EAST, &[Coordinate::new(4, 1)]),
        ] {
            assert!(accept_factories(&board, RED, invalid).is_err());
        }
        finish_production(&mut board);
        assert!(accept_factories(&board, RED, drop_crates(WEST, &[exit, exit])).is_err());
        let mut turns = Turns::default();
        turns.submit_with_factories(&mut board, RED, 1, pickup, drops.clone())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert!(board.factory_crates.is_empty());
        assert_eq!(board.supply_crates.first().fixture()?.position, exit);
        let truck = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        assert_eq!(truck.supply_cargo.len(), 2);
        board.factory_crates.push(FactoryCrateStock {
            factory: WEST,
            count: 1,
            turns_left: vec![],
        });
        assert!(accept_factories(&board, RED, drops).is_err());
        Ok(())
    }

    #[test]
    fn contested_or_concealed_exits_leave_factory_crates_in_stock() -> TestResult {
        let mut board = board()?;
        let mut turns = Turns::default();
        let exit = Coordinate::new(4, 1);
        for (player, factory) in [(BLUE, EAST), (RED, CENTER)] {
            let mut plan = drop_crates(factory, &[exit]);
            plan.purchases
                .push(buy(factory, FactoryProduct::SupplyCrate));
            submit(&mut turns, &mut board, player, plan)?;
        }
        assert!(board.supply_crates.is_empty());
        for factory in [CENTER, EAST] {
            let stock = board
                .factory_crates
                .iter()
                .find(|stock| stock.factory == factory)
                .fixture()?;
            assert_eq!(stock.count, 1);
            assert!(stock.turns_left.is_empty());
        }
        let original = board.factory_crates.clone();

        board.map =
            Map::from_ascii("........\n....#...\n........\n........\n........").fixture()?;
        board
            .units
            .iter_mut()
            .find(|unit| unit.player_number() == BLUE)
            .fixture()?
            .move_to(exit);
        submit(&mut turns, &mut board, RED, drop_crates(CENTER, &[exit]))?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert!(board.supply_crates.is_empty());
        assert_eq!(board.factory_crates, original);
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(
            resolution
                .reports
                .iter()
                .all(|report| report.deployed_crates.is_empty())
        );
        Ok(())
    }

    #[test]
    fn only_the_deployer_remembers_a_successful_crate_in_fog() -> TestResult {
        let mut board = board()?;
        let mut turns = Turns::default();
        board.map =
            Map::from_ascii("........\n....#...\n........\n........\n........").fixture()?;
        let exit = Coordinate::new(4, 1);
        board.factory_crates.push(FactoryCrateStock {
            factory: CENTER,
            count: 1,
            turns_left: vec![],
        });
        let mut red = visibility::PlayerObservation::new(&board, RED);
        let mut blue = visibility::PlayerObservation::new(&board, BLUE);
        submit(&mut turns, &mut board, RED, drop_crates(CENTER, &[exit]))?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let resolution = turns.last_resolution.as_ref().fixture()?;
        for player in [RED, BLUE] {
            let sight = visibility::visible_tiles(&board, player);
            assert!(!sight.contains(&exit));
            assert!(
                visibility::observed_scenario(&board, player, &sight)
                    .supply_crates
                    .is_empty()
            );
        }
        red.resolve(&board, RED, resolution);
        red.resolve(&board, RED, resolution);
        blue.resolve(&board, BLUE, resolution);
        assert_eq!(red.supply_crates, board.supply_crates);
        assert_eq!(red.supply_crates.len(), 1);
        assert!(blue.supply_crates.is_empty());
        board.supply_crates.clear();
        board.units.first_mut().fixture()?.move_to(exit);
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        red.resolve(&board, RED, turns.last_resolution.as_ref().fixture()?);
        assert!(red.supply_crates.is_empty());
        Ok(())
    }

    #[test]
    fn trucks_pick_up_stocked_crates_and_ready_units_on_factory_arrival() -> TestResult {
        let mut board = board()?;
        let truck_id = UnitId::parse("20").fixture()?;
        let starting_tile = Coordinate::new(1, 2);
        board.units.push(Unit::starting(
            truck_id,
            RED,
            UnitKind::Truck,
            starting_tile,
            None,
        ));
        let mut turns = Turns::default();
        let products = [
            FactoryProduct::SupplyCrate,
            FactoryProduct::Infantry,
            FactoryProduct::SupplyCrate,
        ];
        let purchases = FactoryOrdersInput {
            purchases: products.map(|product| buy(WEST, product)).into(),
            ..Default::default()
        };
        let balance = board.purse(RED).dollars();
        submit(&mut turns, &mut board, RED, purchases)?;
        let accepted = &turns.accepted_plan(RED).fixture()?.factory_orders;
        let submitted: Vec<_> = accepted
            .purchases
            .iter()
            .map(|purchase| purchase.product)
            .collect();
        assert_eq!(submitted, products);
        assert!(board.factory_crates.is_empty());
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.purse(RED).dollars(), balance - 1_072 - 2 * 64 + 2_560);
        let stock = board.factory_crates.first().fixture()?;
        assert_eq!(stock.count, 2);
        assert!(stock.turns_left.is_empty());
        assert!(
            FactorySnapshot::new(&board, BLUE, FactoryOrders::default())
                .crate_stock
                .is_empty()
        );
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let passenger = *board.factory_units.first().fixture()?;
        assert_eq!(board.factory_crates.first().fixture()?.count, 2);

        let truck_orders = |crates| -> TestResult<Vec<UnitOrderInput>> {
            let mut orders = holds(&board, RED)?;
            let truck = orders
                .iter_mut()
                .find(|order| order.unit_id == truck_id.to_string())
                .fixture()?;
            truck.path.push(input(WEST));
            truck.factory_cargo = Some(FactoryCargoInput {
                crates,
                passengers: vec![passenger.id.to_string()],
            });
            Ok(orders)
        };
        assert!(
            AcceptedTurnPlan::validate(
                &board,
                RED,
                truck_orders(2)?,
                FactoryOrdersInput::default()
            )
            .is_err()
        );
        let duplicate = FactoryOrdersInput {
            deployments: vec![deploy(passenger, Coordinate::new(1, 0))],
            ..Default::default()
        };
        assert!(AcceptedTurnPlan::validate(&board, RED, truck_orders(1)?, duplicate).is_err());

        let pickup = truck_orders(1)?;
        turns.submit(&mut board, RED, 3, pickup)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let truck = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?;
        assert_eq!(truck.board_position(), Some(WEST));
        // The crate feeds the truck and its new passenger during settlement.
        assert_eq!(
            truck.supply_cargo.as_slice(),
            &[CargoStock::new(ResourceKind::Supply, 248)]
        );
        let aboard = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == passenger.id)
            .fixture()?;
        assert_eq!(aboard.carrier_id(), Some(truck_id));
        assert!(board.factory_units.is_empty());
        assert_eq!(board.factory_crates.first().fixture()?.count, 1);
        Ok(())
    }

    #[test]
    fn mixed_pickup_prioritizes_factory_passengers_then_ground_before_factory_stock() -> TestResult
    {
        let mut board = board()?;
        let truck_id = UnitId::parse("20").fixture()?;
        let passenger_id = UnitId::parse("21").fixture()?;
        board
            .units
            .push(Unit::starting(truck_id, RED, UnitKind::Truck, WEST, None));
        let rider = board.units.first_mut().fixture()?;
        rider.board(truck_id);
        let unload = UnloadOrderInput::new(rider.unit_id(), Coordinate::new(1, 2));
        board.factory_units.push(FactoryUnit {
            id: passenger_id,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        });
        board.factory_crates.push(FactoryCrateStock {
            factory: WEST,
            count: 1,
            turns_left: Vec::new(),
        });
        let ground = CargoStock::new(ResourceKind::Fuel, 91);
        board.supply_crates.push(GroundSupplyCrate {
            position: WEST,
            stock: ground.clone(),
        });
        let mut orders = holds(&board, RED)?;
        let truck_order = orders
            .iter_mut()
            .find(|input| input.unit_id == truck_id.to_string())
            .fixture()?;
        truck_order.unloads = Some(vec![unload]);
        truck_order.pickup_ground_freight = Some(ground.kind);
        truck_order.factory_cargo = Some(FactoryCargoInput {
            crates: 1,
            passengers: vec![passenger_id.to_string()],
        });
        assert!(turns::validate(&board, RED, orders.clone()).is_err());

        for cargo in [
            FactoryCargoInput {
                crates: 1,
                passengers: vec![],
            },
            FactoryCargoInput {
                crates: 0,
                passengers: vec![passenger_id.to_string()],
            },
        ] {
            let boarding = !cargo.passengers.is_empty();
            orders
                .iter_mut()
                .find(|input| input.unit_id == truck_id.to_string())
                .fixture()?
                .factory_cargo = Some(cargo);
            let accepted = turns::validate(&board, RED, orders.clone())?;
            let supply = accepted
                .iter()
                .find(|order| order.unit_id == truck_id)
                .fixture()?
                .supply()
                .fixture()?;
            let loads = [(truck_id, supply.clone())];
            // Leave the original passenger aboard to simulate a blocked exit.
            let mut blocked = board.clone();
            supplies::resolve_without_issues(&mut blocked, &loads, 1);
            let truck = blocked
                .units
                .iter()
                .find(|unit| unit.unit_id() == truck_id)
                .fixture()?;
            assert_eq!(supplies::occupied_berths(&blocked, truck), 2);
            assert_eq!(blocked.factory_crates.first().fixture()?.count, 1);
            assert_eq!(blocked.factory_units.is_empty(), boarding);
            assert_eq!(blocked.supply_crates.is_empty(), !boarding);
            assert_eq!(truck.supply_cargo.first(), (!boarding).then_some(&ground));

            let mut arrived = board.clone();
            arrived
                .units
                .first_mut()
                .fixture()?
                .move_to(Coordinate::new(1, 2));

            // The factory can be destroyed after validation. Ground freight
            // is still available, but neither factory cargo type can load.
            let mut destroyed = arrived.clone();
            destroyed
                .buildings
                .iter_mut()
                .find(|building| building.position == WEST)
                .fixture()?
                .sabotage();
            supplies::resolve_without_issues(&mut destroyed, &loads, 1);
            let surviving_truck = destroyed
                .units
                .iter()
                .find(|unit| unit.unit_id() == truck_id)
                .fixture()?;
            assert_eq!(surviving_truck.supply_cargo, std::slice::from_ref(&ground));
            assert_eq!(destroyed.passenger_count(truck_id), 0);
            assert_eq!(destroyed.factory_units, board.factory_units);
            assert_eq!(destroyed.factory_crates, board.factory_crates);

            supplies::resolve_without_issues(&mut arrived, &loads, 1);
            let truck = arrived
                .units
                .iter()
                .find(|unit| unit.unit_id() == truck_id)
                .fixture()?;
            assert_eq!(supplies::occupied_berths(&arrived, truck), 2);
            assert_eq!(truck.supply_cargo.first(), Some(&ground));
            assert!(arrived.supply_crates.is_empty());
            assert_eq!(
                arrived.factory_crates.first().fixture()?.count,
                i32::from(boarding)
            );
            assert_eq!(arrived.factory_units.is_empty(), boarding);
        }
        Ok(())
    }

    #[test]
    fn turn_report_counts_factory_passengers_lost_with_an_exhausted_truck() -> TestResult {
        let mut board = board()?;
        let truck_id = UnitId::parse("20").fixture()?;
        let mut truck = Unit::starting(truck_id, RED, UnitKind::Truck, WEST, None);
        truck.set_supplies_for_test(1);
        board.units.push(truck);

        // The infantry become ready for pickup on the truck's last turn of exhaustion.
        let mut turns = Turns::default();
        let purchases = FactoryOrdersInput {
            purchases: vec![buy(WEST, FactoryProduct::Infantry); 2],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, purchases)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;

        let mut orders = holds(&board, RED)?;
        let pickup = orders
            .iter_mut()
            .find(|order| order.unit_id == truck_id.to_string())
            .fixture()?;
        pickup.factory_cargo = Some(FactoryCargoInput {
            crates: 0,
            passengers: board.factory_units.iter().map(FactoryUnit::id).collect(),
        });
        turns.submit(&mut board, RED, turns.number, orders)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;

        let observed = visibility::observed_resolution(
            &board,
            RED,
            &visibility::visible_tiles(&board, RED),
            turns.last_resolution.as_ref().fixture()?,
        );
        let losses = observed.frames.iter().flat_map(|frame| &frame.losses);
        assert_eq!(losses.count(), 3);
        assert_eq!(observed.reports.first().fixture()?.units_lost, 3);
        Ok(())
    }

    #[test]
    fn vehicles_without_a_linked_refinery_deploy_empty() -> TestResult {
        for kind in [UnitKind::Tank, UnitKind::Truck] {
            let mut board = board()?;
            let mut turns = Turns::default();
            let vehicle = FactoryUnit {
                id: UnitId::parse("3").fixture()?,
                factory: WEST,
                kind,
                turns_left: 0,
            };
            board.factory_units.push(vehicle);
            let exit = Coordinate::new(1, 2);
            let mut movement = deploy(vehicle, exit);
            movement.path = Some(vec![input(exit), input(Coordinate::new(2, 2))]);
            let orders = holds(&board, RED)?;
            let result = turns.submit_with_factories(
                &mut board,
                RED,
                1,
                orders,
                FactoryOrdersInput {
                    deployments: vec![movement],
                    ..Default::default()
                },
            );
            assert_eq!(result, Err("movement exceeds the unit's available fuel."));
            assert!(turns.accepted_plan(RED).is_none());

            let mut placement = deploy(vehicle, exit);
            // The older format includes the step from the factory to the exit.
            placement.path = Some(vec![input(WEST), input(exit)]);
            submit(
                &mut turns,
                &mut board,
                RED,
                FactoryOrdersInput {
                    deployments: vec![placement],
                    ..Default::default()
                },
            )?;
            submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
            let deployed = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == vehicle.id)
                .fixture()?;
            assert_eq!(deployed.board_position(), Some(exit));
            assert_eq!(deployed.fuel().fixture()?.current, 0);
            assert!(board.factory_units.is_empty());
        }
        Ok(())
    }

    #[test]
    fn an_empty_tank_can_attack_from_its_factory_exit_but_cannot_advance() -> TestResult {
        let exit = Coordinate::new(1, 2);
        let target = Coordinate::new(2, 2);
        for path in [vec![input(exit)], vec![input(WEST), input(exit)]] {
            let mut board = board()?;
            let tank = FactoryUnit {
                id: UnitId::parse("3").fixture()?,
                factory: WEST,
                kind: UnitKind::Tank,
                turns_left: 0,
            };
            board.factory_units.push(tank);
            board.units.get_mut(1).fixture()?.move_to(target);
            let attack = |path| FactoryOrdersInput {
                deployments: vec![FactoryDeploymentInput {
                    path: Some(path),
                    attack_direction: Some(Direction::East),
                    ..deploy(tank, exit)
                }],
                ..Default::default()
            };
            let mut turns = Turns::default();
            let mut advance = path.clone();
            advance.push(input(target));
            let orders = holds(&board, RED)?;
            assert_eq!(
                turns.submit_with_factories(&mut board, RED, 1, orders, attack(advance)),
                Err("movement exceeds the unit's available fuel.")
            );
            assert!(turns.accepted_plan(RED).is_none());
            submit(&mut turns, &mut board, RED, attack(path))?;
            let plan = turns.accepted_plan(RED).fixture()?;
            let accepted = plan.factory_orders.deployments.first().fixture()?;
            assert_eq!(accepted.path(), [exit]);
            assert_eq!(accepted.attack_direction(), Some(Direction::East));

            submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let shot = resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .find(|shot| shot.attacker.unit_id() == tank.id)
                .fixture()?;
            assert_eq!(shot.origin, exit);
            assert_eq!(shot.destination, target);
            let deployed = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == tank.id)
                .fixture()?;
            assert_eq!(deployed.board_position(), Some(exit));
            assert_eq!(deployed.fuel().fixture()?.current, 0);
        }
        Ok(())
    }

    #[test]
    fn playback_reports_keep_private_balances_and_forecasts_before_orders() -> TestResult {
        let mut definition = definition()?;
        let refinery = Coordinate::new(0, 4);
        definition.buildings.push(BuildingPlacement {
            kind: BuildingKind::Refinery,
            position: refinery,
            owner: Some(RED),
        });
        let mut board = definition.scenario().fixture()?;
        let tank = FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: WEST,
            kind: UnitKind::Tank,
            turns_left: 0,
        };
        board.factory_units.push(tank);
        let mut orders = holds(&board, RED)?;
        orders.first_mut().fixture()?.sabotage = Some(true);
        let mut turns = Turns::default();
        turns.submit_with_factories(
            &mut board,
            RED,
            1,
            orders,
            FactoryOrdersInput {
                purchases: vec![buy(CENTER, FactoryProduct::Infantry)],
                deployments: vec![deploy(tank, WEST)],
                ..Default::default()
            },
        )?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.purse(RED).dollars(), 6_608);
        assert_eq!(supplies::refinery_fuel_at(&board, refinery, RED), None);
        assert_eq!(board.cash_income(RED).fixture()?.dollars(), 2_560);

        let resolution = turns.last_resolution.as_ref().fixture()?;
        for player in PlayerNumber::ALL {
            let visible = visibility::visible_tiles(&board, player);
            let projected = visibility::observed_resolution(&board, player, &visible, resolution);
            assert_eq!(projected.reports.len(), 1);
            let report = projected.reports.first().fixture()?;
            assert_eq!(report.player_number, player);
            let opening = report.opening_resources.as_ref().fixture()?;
            if player == RED {
                assert_eq!(opening.purse, 5_120);
                assert_eq!(opening.cash_income_estimate, Some(2_560));
                let initial = projected.frames.first().fixture()?;
                let source = initial
                    .buildings
                    .iter()
                    .find(|building| building.position == refinery)
                    .fixture()?;
                assert!(source.stock_visible);
                assert_eq!(source.stock.current, 256);
                let vehicle = initial
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == tank.id)
                    .fixture()?;
                assert_eq!(vehicle.fuel().fixture()?.current, 0);
            } else {
                assert_eq!(opening.purse, 1_024);
                assert_eq!(opening.cash_income_estimate, Some(512));
            }
        }
        Ok(())
    }

    #[test]
    fn diagonal_refinery_fuels_every_exit_before_movement() -> TestResult {
        let refinery = Coordinate::new(0, 2);
        let exits = [
            WEST,
            Coordinate::new(0, 1),
            Coordinate::new(2, 1),
            Coordinate::new(1, 0),
            Coordinate::new(1, 2),
        ];
        for exit in exits {
            let mut board = board()?;
            board
                .buildings
                .push(Building::new(BuildingKind::Refinery, refinery, Some(RED)));
            let tank = FactoryUnit {
                id: UnitId::parse("3").fixture()?,
                factory: WEST,
                kind: UnitKind::Tank,
                turns_left: 0,
            };
            board.factory_units.push(tank);
            let fuel = |board: &Scenario| -> TestResult<i32> {
                let unit = board
                    .units
                    .iter()
                    .find(|u| u.unit_id() == tank.id)
                    .fixture()?;
                assert_eq!(unit.board_position(), Some(exit));
                Ok(unit.fuel().fixture()?.current)
            };
            let mut turns = Turns::default();
            submit(
                &mut turns,
                &mut board,
                RED,
                FactoryOrdersInput {
                    deployments: vec![deploy(tank, exit)],
                    ..Default::default()
                },
            )?;
            submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
            let opening = turns
                .last_resolution
                .as_ref()
                .fixture()?
                .frames
                .first()
                .fixture()?;
            let vehicle = opening
                .units
                .iter()
                .find(|unit| unit.unit_id() == tank.id)
                .fixture()?;
            assert_eq!(vehicle.fuel().fixture()?.current, 256);
            let source = opening
                .buildings
                .iter()
                .find(|b| b.position == refinery)
                .fixture()?;
            assert_eq!(source.stock.current, 0);
            let (top_up, stored) = if supplies::adjacent(refinery, exit) {
                (FUEL_PER_REFINERY_PER_TURN, 0)
            } else {
                (0, FUEL_PER_REFINERY_PER_TURN)
            };
            assert_eq!(fuel(&board)?, 256 + top_up);
            assert_eq!(
                supplies::refinery_fuel_at(&board, refinery, RED),
                Some(stored)
            );

            for side in PlayerNumber::ALL {
                submit(&mut turns, &mut board, side, FactoryOrdersInput::default())?;
            }
            assert_eq!(fuel(&board)?, 256 + 2 * top_up);
        }
        Ok(())
    }

    #[test]
    fn shared_refineries_fund_routes_in_saved_order_and_only_charge_successes() -> TestResult {
        let first = Coordinate::new(2, 1);
        let second = Coordinate::new(2, 2);
        let east_exit = Coordinate::new(4, 1);
        let east_end = Coordinate::new(4, 2);
        let west_exit = Coordinate::new(0, 1);
        let west_end = Coordinate::new(0, 2);
        for contested in [false, true] {
            let mut board = board()?;
            // Both factories draw from both refineries. Insert them in reverse order.
            for (position, amount) in [(second, 233), (first, 300)] {
                let mut source = Building::new(BuildingKind::Refinery, position, Some(RED));
                source.stock.current = amount;
                board.buildings.push(source);
            }
            let tank = FactoryUnit {
                id: UnitId::parse("4").fixture()?,
                factory: CENTER,
                kind: UnitKind::Tank,
                turns_left: 0,
            };
            let other = FactoryUnit {
                id: UnitId::parse("3").fixture()?,
                factory: WEST,
                ..tank
            };
            board.factory_units.extend([other, tank]);
            let mut advance = deploy(tank, east_exit);
            advance.path = Some(vec![input(east_exit), input(east_end)]);
            advance.attack_direction = Some(Direction::South);
            let plan = |path| FactoryOrdersInput {
                deployments: vec![
                    advance.clone(),
                    FactoryDeploymentInput {
                        path: Some(path),
                        ..deploy(other, west_exit)
                    },
                ],
                ..Default::default()
            };
            // Only 21 fuel remains for the second tank. Future production cannot fund its route.
            let mut turns = Turns::default();
            let steps = vec![input(west_exit), input(west_end)];
            let mut too_far = steps.clone();
            too_far.push(input(Coordinate::new(0, 3)));
            let orders = holds(&board, RED)?;
            assert_eq!(
                turns.submit_with_factories(&mut board, RED, 1, orders, plan(too_far)),
                Err("movement exceeds the unit's available fuel.")
            );
            assert!(turns.accepted_plan(RED).is_none());
            let mut opponent = FactoryOrdersInput::default();
            if contested {
                let enemy = FactoryUnit {
                    id: UnitId::parse("5").fixture()?,
                    factory: EAST,
                    kind: UnitKind::Infantry,
                    turns_left: 0,
                };
                board.factory_units.push(enemy);
                opponent.deployments.push(deploy(enemy, east_exit));
            }
            submit(&mut turns, &mut board, RED, plan(steps))?;
            assert_eq!(supplies::refinery_fuel_at(&board, first, RED), Some(300));
            assert_eq!(supplies::refinery_fuel_at(&board, second, RED), Some(233));
            submit(&mut turns, &mut board, BLUE, opponent)?;

            let opening = turns
                .last_resolution
                .as_ref()
                .fixture()?
                .frames
                .first()
                .fixture()?;
            let stock = |position| -> TestResult<i32> {
                Ok(opening
                    .buildings
                    .iter()
                    .find(|b| b.position == position)
                    .fixture()?
                    .stock
                    .current)
            };
            assert_eq!(stock(first)?, if contested { 300 } else { 0 });
            assert_eq!(stock(second)?, if contested { 212 } else { 0 });
            let moved = board
                .units
                .iter()
                .find(|u| u.unit_id() == other.id)
                .fixture()?;
            assert_eq!(moved.board_position(), Some(west_end));
            assert_eq!(moved.fuel().fixture()?.current, 0);
            let attacker = board.units.iter().find(|u| u.unit_id() == tank.id);
            if contested {
                assert!(attacker.is_none());
                assert!(board.factory_units.contains(&tank));
            } else {
                let attacker = attacker.fixture()?;
                assert_eq!(attacker.board_position(), Some(east_end));
                assert_eq!(attacker.fuel().fixture()?.current, 491);
            }
        }
        Ok(())
    }

    #[test]
    fn same_exit_draws_only_from_its_own_factory_and_nearby_sources() -> TestResult {
        // Two factories share the same exit. Only WEST has refineries in range.
        let exit = Coordinate::new(2, 1);
        let first = Coordinate::new(0, 1);
        let second = Coordinate::new(0, 2);
        let enemy = Coordinate::new(2, 2);
        for factory in [WEST, CENTER] {
            let mut board = board()?;
            for (position, owner) in [(enemy, BLUE), (first, RED), (second, RED)] {
                board
                    .buildings
                    .push(Building::new(BuildingKind::Refinery, position, Some(owner)));
            }
            let truck = FactoryUnit {
                id: UnitId::parse("3").fixture()?,
                factory,
                kind: UnitKind::Truck,
                turns_left: 0,
            };
            board.factory_units.push(truck);
            let mut turns = Turns::default();
            submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
            submit(
                &mut turns,
                &mut board,
                RED,
                FactoryOrdersInput {
                    deployments: vec![deploy(truck, exit)],
                    ..Default::default()
                },
            )?;
            let unit = board
                .units
                .iter()
                .find(|u| u.unit_id() == truck.id)
                .fixture()?;
            let received = if factory == WEST { 256 } else { 0 };
            assert_eq!(unit.fuel().fixture()?.current, received);
            let remaining = supplies::refinery_fuel_at(&board, first, RED).fixture()?
                + supplies::refinery_fuel_at(&board, second, RED).fixture()?;
            assert_eq!(remaining, 640 - received);
            assert_eq!(supplies::refinery_fuel_at(&board, enemy, BLUE), Some(320));
        }
        Ok(())
    }

    fn ready_truck_at_refinery(board: &mut Scenario, exit: Coordinate) -> TestResult<FactoryUnit> {
        let mut refinery = Building::new(BuildingKind::Refinery, exit, Some(RED));
        refinery.stock.current = 1_200;
        board.buildings.push(refinery);
        let truck = FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: CENTER,
            kind: UnitKind::Truck,
            turns_left: 0,
        };
        board.factory_units.push(truck);
        Ok(truck)
    }

    #[test]
    fn preloaded_infantry_and_drum_unload_only_after_successful_deployment() -> TestResult {
        let exit = Coordinate::new(4, 1);
        let dismount = Coordinate::new(3, 2);
        let destination = Coordinate::new(3, 3);
        let drop = Coordinate::new(2, 1);
        for contested in [false, true] {
            let mut board = board()?;
            let truck = ready_truck_at_refinery(&mut board, exit)?;
            let passenger = FactoryUnit {
                id: UnitId::parse("4").fixture()?,
                kind: UnitKind::Infantry,
                ..truck
            };
            let enemy = FactoryUnit {
                id: UnitId::parse("5").fixture()?,
                factory: EAST,
                ..passenger
            };
            board.factory_units.extend([passenger, enemy]);
            let mut order = deploy(truck, exit);
            order.path = Some(vec![input(exit), input(CENTER)]);
            order.preload = Some(DeploymentCargoInput {
                crates: 0,
                passengers: vec![passenger.id.to_string()],
                drums: vec![100],
            });
            order.unloads = Some(vec![UnloadOrderInput::new(passenger.id, dismount)]);
            order.crate_unloads = Some(vec![CrateUnloadInput::new(0, drop)]);
            let plan = FactoryOrdersInput {
                deployments: vec![order],
                ..Default::default()
            };
            let mut orders = holds(&board, RED)?;
            let mut follow = orders.first().fixture()?.clone();
            follow.unit_id = passenger.id.to_string();
            follow.path = vec![input(dismount), input(destination)];
            assert!(
                AcceptedTurnPlan::validate(&board, RED, vec![follow.clone()], plan.clone())
                    .is_err()
            );
            orders.push(follow);
            let mut wrong_origin = orders.clone();
            wrong_origin.last_mut().fixture()?.path = vec![input(exit)];
            assert!(AcceptedTurnPlan::validate(&board, RED, wrong_origin, plan.clone()).is_err());
            let mut wrong_slot = plan.clone();
            wrong_slot.deployments.first_mut().fixture()?.crate_unloads =
                Some(vec![CrateUnloadInput::new(1, drop)]);
            assert!(AcceptedTurnPlan::validate(&board, RED, orders.clone(), wrong_slot).is_err());
            let mut turns = Turns::default();
            assert!(
                turns
                    .submit_with_factories(&mut board, RED, 1, orders, plan)
                    .fixture()?
                    .is_empty()
            );
            let mut other = FactoryOrdersInput::default();
            if contested {
                other.deployments.push(deploy(enemy, exit));
            }
            submit(&mut turns, &mut board, BLUE, other)?;
            if contested {
                assert_eq!(board.factory_units, [truck, passenger, enemy]);
                assert!(board.supply_crates.is_empty());
            } else {
                let infantry = board
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == passenger.id)
                    .fixture()?;
                assert_eq!(infantry.board_position(), Some(destination));
                assert_eq!(board.passenger_count(truck.id), 0);
                let drum = board.supply_crates.first().fixture()?;
                assert_eq!(drum.position, drop);
                assert_eq!(drum.stock.kind, ResourceKind::Fuel);
            }
        }
        Ok(())
    }

    #[test]
    fn stationary_deployment_can_unload_a_preloaded_field_gun() -> TestResult {
        let mut board = board()?;
        let exit = Coordinate::new(4, 1);
        let truck = ready_truck_at_refinery(&mut board, exit)?;
        let gun = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            kind: UnitKind::FieldGun,
            ..truck
        };
        board.factory_units.push(gun);
        let mut order = deploy(truck, exit);
        order.preload = Some(DeploymentCargoInput {
            crates: 0,
            passengers: vec![gun.id.to_string()],
            drums: vec![],
        });
        order.unloads = Some(vec![UnloadOrderInput::new(gun.id, CENTER)]);
        let mut turns = Turns::default();
        submit(
            &mut turns,
            &mut board,
            RED,
            FactoryOrdersInput {
                deployments: vec![order],
                ..Default::default()
            },
        )?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == gun.id)
            .fixture()?;
        assert_eq!(deployed.board_position(), Some(CENTER));
        Ok(())
    }

    #[test]
    fn preloaded_truck_leaves_with_its_gun_and_drum_or_keeps_both_at_factory() -> TestResult {
        let exit = Coordinate::new(4, 1);
        for contested in [false, true] {
            let mut board = board()?;
            let truck = ready_truck_at_refinery(&mut board, exit)?;
            let gun = FactoryUnit {
                id: UnitId::parse("4").fixture()?,
                kind: UnitKind::FieldGun,
                ..truck
            };
            let enemy = FactoryUnit {
                id: UnitId::parse("5").fixture()?,
                factory: EAST,
                kind: UnitKind::Infantry,
                turns_left: 0,
            };
            board.factory_units.extend([gun, enemy]);
            let mut order = deploy(truck, exit);
            order.path = Some(vec![
                input(exit),
                input(CENTER),
                input(Coordinate::new(3, 2)),
            ]);
            order.preload = Some(DeploymentCargoInput {
                crates: 0,
                passengers: vec![gun.id.to_string()],
                drums: vec![944],
            });
            let mut turns = Turns::default();
            submit(
                &mut turns,
                &mut board,
                RED,
                FactoryOrdersInput {
                    deployments: vec![order],
                    ..Default::default()
                },
            )?;
            assert_eq!(supplies::refinery_fuel_at(&board, exit, RED), Some(1200));
            let mut other = FactoryOrdersInput::default();
            if contested {
                other.deployments.push(deploy(enemy, exit));
            }
            submit(&mut turns, &mut board, BLUE, other)?;
            if contested {
                assert_eq!(board.factory_units, [truck, gun, enemy]);
                assert_eq!(supplies::refinery_fuel_at(&board, exit, RED), Some(1264));
            } else {
                assert_eq!(board.factory_units, [enemy]);
                let vehicle = board
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == truck.id)
                    .fixture()?;
                assert_eq!(vehicle.board_position(), Some(Coordinate::new(3, 2)));
                assert_eq!(board.passenger_count(truck.id), 1);
                assert_eq!(
                    vehicle.supply_cargo,
                    [CargoStock::new(ResourceKind::Fuel, 920)]
                );
                assert_eq!(supplies::refinery_fuel_at(&board, exit, RED), Some(64));
            }
        }
        Ok(())
    }

    #[test]
    fn preloads_share_stock_berths_and_fuel_without_collecting_exit_freight() -> TestResult {
        let exit = Coordinate::new(4, 1);
        let mut board = board()?;
        let truck = ready_truck_at_refinery(&mut board, exit)?;
        board.factory_crates.push(FactoryCrateStock {
            factory: CENTER,
            count: 1,
            turns_left: vec![],
        });
        let freight = GroundSupplyCrate {
            position: exit,
            stock: CargoStock::new(ResourceKind::Supply, 85),
        };
        board.supply_crates.push(freight.clone());
        let passenger = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            kind: UnitKind::Infantry,
            ..truck
        };
        board.factory_units.push(passenger);
        let mut order = deploy(truck, exit);
        order.preload = Some(DeploymentCargoInput {
            crates: 1,
            passengers: vec![passenger.id.to_string()],
            drums: vec![],
        });
        order.exit_crate = Some(ExitCrate::Leave);
        let plan = FactoryOrdersInput {
            deployments: vec![order],
            ..Default::default()
        };
        let orders = holds(&board, RED)?;
        let validate = |input| AcceptedTurnPlan::validate(&board, RED, orders.clone(), input);
        let mut substituted = orders.clone();
        let replaced = substituted.first_mut().fixture()?;
        replaced.unit_id = passenger.id.to_string();
        replaced.path = vec![input(exit)];
        assert!(AcceptedTurnPlan::validate(&board, RED, substituted, plan.clone()).is_err());
        let mut duplicate = plan.clone();
        duplicate.deployments.push(deploy(passenger, CENTER));
        assert!(validate(duplicate).is_err());
        let mut drop = drop_crates(CENTER, &[Coordinate::new(3, 2)]);
        drop.deployments = plan.deployments.clone();
        assert!(validate(drop).is_err());
        let mut excess = plan.clone();
        excess.deployments.first_mut().fixture()?.exit_crate = Some(ExitCrate::Load);
        assert!(validate(excess).is_err());
        for amount in [-1, 0, 945, 1025] {
            let mut invalid = plan.clone();
            invalid.deployments.first_mut().fixture()?.preload = Some(DeploymentCargoInput {
                crates: 1,
                passengers: vec![],
                drums: vec![amount],
            });
            assert!(validate(invalid).is_err());
        }
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, plan)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.passenger_count(truck.id), 1);
        assert!(board.factory_crates.is_empty());
        assert_eq!(board.supply_crates, [freight]);
        let truck = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck.id)
            .fixture()?;
        assert_eq!(truck.supply_cargo, [full_supply_crate()]);
        Ok(())
    }

    #[test]
    fn a_preloaded_drum_cannot_spend_fuel_reserved_for_a_later_pickup() -> TestResult {
        let exit = Coordinate::new(4, 1);
        let mut board = board()?;
        let truck = ready_truck_at_refinery(&mut board, exit)?;
        let plan = |amount| FactoryOrdersInput {
            deployments: vec![FactoryDeploymentInput {
                preload: Some(DeploymentCargoInput {
                    crates: 0,
                    passengers: vec![],
                    drums: vec![amount],
                }),
                load_crates: Some(1),
                refinery_fuel: Some(300),
                ..deploy(truck, exit)
            }],
            ..Default::default()
        };
        // Opening stock is 1,200. Reserve the destination pickup, then fill
        // the truck's tank before allocating the remaining 644 to the preload.
        assert!(AcceptedTurnPlan::validate(&board, RED, holds(&board, RED)?, plan(645)).is_err());
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, plan(644))?;
        let accepted = turns.accepted_plan(RED).fixture()?;
        let spawn = accepted.factory_orders.deployments.first().fixture()?;
        assert_eq!(spawn.unit.fuel().fixture()?.current, 256);
        assert_eq!(
            spawn.unit.supply_cargo,
            [CargoStock::new(ResourceKind::Fuel, 644)]
        );
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck.id)
            .fixture()?;
        assert_eq!(
            deployed.supply_cargo,
            [
                CargoStock::new(ResourceKind::Fuel, 644),
                CargoStock::new(ResourceKind::Fuel, 300),
            ]
        );
        assert_eq!(supplies::refinery_fuel_at(&board, exit, RED), Some(64));
        Ok(())
    }

    #[test]
    fn deploying_truck_draws_only_fuel_not_reserved_for_drums() -> TestResult {
        let exit = Coordinate::new(4, 1);
        let mut board = board()?;
        let truck = ready_truck_at_refinery(&mut board, exit)?;
        let stock = CargoStock::new(ResourceKind::Supply, 85);
        board.supply_crates.push(GroundSupplyCrate {
            position: exit,
            stock: stock.clone(),
        });
        let factories = FactoryOrdersInput {
            deployments: vec![FactoryDeploymentInput {
                load_crates: Some(1),
                refinery_fuel: Some(1_024),
                pickup_ground_freight: Some(ResourceKind::Supply),
                ..deploy(truck, exit)
            }],
            ..Default::default()
        };
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, factories)?;
        let plan = turns.accepted_plan(RED).fixture()?;
        let accepted = plan.factory_orders.deployments.first().fixture()?;
        assert_eq!(accepted.unit.fuel().fixture()?.current, 176);
        assert!(accepted.path().is_empty());
        assert_eq!(accepted.load_crates(), 1);
        assert_eq!(accepted.refinery_fuel(), Some(1_024));
        assert_eq!(accepted.pickup_ground_freight(), Some(ResourceKind::Supply));
        assert_eq!(supplies::refinery_fuel_at(&board, exit, RED), Some(1_200));

        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck.id)
            .fixture()?;
        assert_eq!(deployed.board_position(), Some(exit));
        assert!(board.supply_crates.is_empty());
        // The truck tops up the remaining 80 from its drum at turn end.
        assert_eq!(deployed.fuel().fixture()?.current, 256);
        assert_eq!(
            deployed.supply_cargo,
            [stock, CargoStock::new(ResourceKind::Fuel, 944)]
        );
        assert_eq!(supplies::refinery_fuel_at(&board, exit, RED), Some(64));
        Ok(())
    }

    #[test]
    fn deploying_truck_loads_at_the_depot_at_its_route_end() -> TestResult {
        let exit = Coordinate::new(2, 1);
        let depot = Coordinate::new(4, 1);
        for kind in [BuildingKind::Supply, BuildingKind::Fuel] {
            let mut board = board()?;
            let truck = ready_truck_at_refinery(&mut board, Coordinate::new(3, 2))?;
            board.buildings.push(Building::new(kind, depot, None));
            let pickup = FactoryDeploymentInput {
                path: Some(vec![input(exit), input(CENTER), input(depot)]),
                load_crates: Some(1),
                ..deploy(truck, exit)
            };
            let factories = FactoryOrdersInput {
                deployments: vec![pickup],
                ..Default::default()
            };
            let mut turns = Turns::default();
            submit(&mut turns, &mut board, RED, factories)?;
            let plan = turns.accepted_plan(RED).fixture()?;
            let moving = plan.factory_orders.deployments.first().fixture()?;
            assert_eq!(moving.load_crates(), 1);
            assert_eq!(moving.refinery_fuel(), None);
            submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
            let deployed = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == truck.id)
                .fixture()?;
            assert_eq!(deployed.board_position(), Some(depot));
            assert_eq!(
                deployed.supply_cargo.first().fixture()?.kind,
                kind.resource_kind().fixture()?
            );
        }
        Ok(())
    }

    #[test]
    fn deploying_truck_reserves_drums_at_its_route_end_and_only_loads_on_arrival() -> TestResult {
        let exit = Coordinate::new(2, 1);
        let refinery = Coordinate::new(4, 1);
        for interrupted in [false, true] {
            let mut board = board()?;
            let truck = ready_truck_at_refinery(&mut board, refinery)?;
            if interrupted {
                board.units.last_mut().fixture()?.move_to(CENTER);
            }
            let tank = FactoryUnit {
                id: UnitId::parse("4").fixture()?,
                kind: UnitKind::Tank,
                ..truck
            };
            board.factory_units.push(tank);
            let stock = CargoStock::new(ResourceKind::Supply, 85);
            board.supply_crates.push(GroundSupplyCrate {
                position: refinery,
                stock: stock.clone(),
            });
            let pickup = FactoryDeploymentInput {
                path: Some(vec![input(exit), input(CENTER), input(refinery)]),
                load_crates: Some(1),
                refinery_fuel: Some(688),
                pickup_ground_freight: Some(ResourceKind::Supply),
                ..deploy(truck, exit)
            };
            let factories = FactoryOrdersInput {
                deployments: vec![pickup, deploy(tank, Coordinate::new(3, 2))],
                ..Default::default()
            };
            let mut turns = Turns::default();
            submit(&mut turns, &mut board, RED, factories)?;
            let plan = turns.accepted_plan(RED).fixture()?;
            let accepted = &plan.factory_orders.deployments;
            let moving = accepted.first().fixture()?;
            assert_eq!(moving.destination(), exit);
            assert_eq!(moving.path(), [exit, CENTER, refinery]);
            assert_eq!(moving.load_crates(), 1);
            assert_eq!(moving.refinery_fuel(), Some(688));
            assert_eq!(moving.pickup_ground_freight(), Some(ResourceKind::Supply));
            // The truck and its drum leave 256 fuel for the tank.
            assert_eq!(moving.unit.fuel().fixture()?.current, 256);
            assert_eq!(
                accepted.get(1).fixture()?.unit.fuel().fixture()?.current,
                256
            );
            submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
            let deployed = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == truck.id)
                .fixture()?;
            let remaining = supplies::refinery_fuel_at(&board, refinery, RED).fixture()?;
            if interrupted {
                assert_eq!(deployed.board_position(), Some(exit));
                assert!(deployed.supply_cargo.is_empty());
                assert_eq!(board.supply_crates.first().fixture()?.stock, stock);
                assert_eq!(remaining, 688 + FUEL_PER_REFINERY_PER_TURN);
            } else {
                assert_eq!(deployed.board_position(), Some(refinery));
                assert!(board.supply_crates.is_empty());
                // The drum replaces the 16 fuel spent before the pickup.
                assert_eq!(deployed.fuel().fixture()?.current, 256);
                assert_eq!(
                    deployed.supply_cargo,
                    [stock, CargoStock::new(ResourceKind::Fuel, 672)]
                );
                assert_eq!(remaining, FUEL_PER_REFINERY_PER_TURN);
            }
        }
        Ok(())
    }

    #[test]
    fn refinery_deployment_checks_the_pickup_stock_and_boarding_passengers() -> TestResult {
        let exit = Coordinate::new(4, 1);
        let mut board = board()?;
        let truck = ready_truck_at_refinery(&mut board, exit)?;
        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(4, 2));
        let load = FactoryDeploymentInput {
            load_crates: Some(2),
            refinery_fuel: Some(1_200),
            ..deploy(truck, exit)
        };
        let validate = |deployment, orders| {
            let factories = FactoryOrdersInput {
                deployments: vec![deployment],
                ..Default::default()
            };
            AcceptedTurnPlan::validate(&board, RED, orders, factories)
        };
        let mut orders = holds(&board, RED)?;
        let mut elsewhere = load.clone();
        elsewhere.destination = input(CENTER);
        assert_eq!(
            validate(elsewhere, orders.clone()).err(),
            Some("deployment pickup must end on a depot or friendly refinery.")
        );
        let mut leaving = load.clone();
        leaving.path = Some(vec![input(exit), input(CENTER)]);
        assert_eq!(
            validate(leaving, orders.clone()).err(),
            Some("deployment pickup must end on a depot or friendly refinery.")
        );
        let mut arriving = load.clone();
        arriving.destination = input(CENTER);
        arriving.path = Some(vec![input(CENTER), input(exit)]);
        // Reserving all 1,200 for drums leaves no fuel to reach the refinery.
        assert_eq!(
            validate(arriving, orders.clone()).err(),
            Some("movement exceeds the unit's available fuel.")
        );
        let mut excess = load.clone();
        excess.refinery_fuel = Some(1_201);
        assert_eq!(
            validate(excess, orders.clone()).err(),
            Some("this refinery does not have enough fuel for these drums.")
        );
        let accepted = validate(load.clone(), orders.clone()).fixture()?;
        let deployment = accepted.factory_orders.deployments.first().fixture()?;
        assert_eq!(deployment.load_crates(), 2);
        assert_eq!(deployment.refinery_fuel(), Some(1_200));

        // Trimming an older route's placement step must preserve the pickup.
        let legacy = FactoryDeploymentInput {
            path: Some(vec![input(CENTER), input(exit)]),
            ..load.clone()
        };
        let normalized = validate(legacy, orders.clone()).fixture()?;
        let pickup = normalized.factory_orders.deployments.first().fixture()?;
        assert!(pickup.path().is_empty());
        assert_eq!(pickup.refinery_fuel(), Some(1_200));

        orders.first_mut().fixture()?.path.push(input(exit));
        assert_eq!(
            validate(load, orders).err(),
            Some("the truck has no room for another unit.")
        );
        Ok(())
    }

    #[test]
    fn contested_refinery_deployment_does_not_draw_fuel() -> TestResult {
        let exit = Coordinate::new(4, 1);
        let mut board = board()?;
        let truck = ready_truck_at_refinery(&mut board, exit)?;
        let enemy = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            factory: EAST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        board.factory_units.push(enemy);
        let mut turns = Turns::default();
        let mut load = deploy(truck, exit);
        load.load_crates = Some(1);
        for (player, deployment) in [(RED, load), (BLUE, deploy(enemy, exit))] {
            let factories = FactoryOrdersInput {
                deployments: vec![deployment],
                ..Default::default()
            };
            submit(&mut turns, &mut board, player, factories)?;
        }
        assert_eq!(board.factory_units, [truck, enemy]);
        assert_eq!(supplies::refinery_fuel_at(&board, exit, RED), Some(1_264));
        Ok(())
    }

    #[test]
    fn deployment_draw_leaves_promised_fuel_for_a_truck_at_the_refinery() -> TestResult {
        let mut definition = definition()?;
        let refinery = Coordinate::new(1, 2);
        let other = Coordinate::new(3, 3);
        for position in [refinery, other] {
            definition.buildings.push(BuildingPlacement {
                kind: BuildingKind::Refinery,
                position,
                owner: Some(RED),
            });
        }
        let mut board = definition.scenario().fixture()?;
        let truck = UnitId::parse("3").fixture()?;
        board
            .units
            .push(Unit::starting(truck, RED, UnitKind::Truck, refinery, None));
        let tank = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            factory: WEST,
            kind: UnitKind::Tank,
            turns_left: 0,
        };
        board.factory_units.push(tank);
        assert_eq!(board.purse(RED).dollars(), 5_120);
        assert_eq!(board.purse(BLUE).dollars(), 1_024);
        let mut orders = holds(&board, RED)?;
        let load = orders
            .iter_mut()
            .find(|order| UnitId::parse(&order.unit_id) == Some(truck))
            .fixture()?;
        load.load_crates = Some(1);
        load.refinery_fuel = Some(128);

        // The refinery is beside the factory, but out of reach of the chosen exit.
        let factory_orders = FactoryOrdersInput {
            deployments: vec![deploy(tank, Coordinate::new(2, 1))],
            ..Default::default()
        };
        let mut turns = Turns::default();
        turns.submit_with_factories(&mut board, RED, 1, orders, factory_orders)?;
        assert_eq!(supplies::refinery_fuel_at(&board, refinery, RED), Some(256));
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;

        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == tank.id)
            .fixture()?;
        assert_eq!(deployed.fuel().fixture()?.current, 128);
        let loaded = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck)
            .fixture()?;
        assert_eq!(
            loaded.supply_cargo,
            vec![CargoStock::new(ResourceKind::Fuel, 128)]
        );
        assert_eq!(supplies::refinery_fuel_at(&board, refinery, RED), Some(64));
        assert_eq!(supplies::refinery_fuel_at(&board, other, RED), Some(320));
        assert_eq!(
            serde_json::from_slice::<Scenario>(&serde_json::to_vec(&board)?)?,
            board
        );
        Ok(())
    }

    #[test]
    fn a_tank_can_still_deploy_after_the_last_refinery_is_destroyed() -> TestResult {
        let mut definition = definition()?;
        definition
            .buildings
            .retain(|building| building.kind != BuildingKind::City);
        definition.buildings.push(BuildingPlacement {
            kind: BuildingKind::Refinery,
            position: Coordinate::new(1, 2),
            owner: Some(RED),
        });
        let mut board = definition.scenario().fixture()?;
        board.units.retain(|unit| unit.player_number() != RED);
        board.buildings.last_mut().fixture()?.sabotage();
        assert!(!board.can_field_combat_units(RED));
        let tank = FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: WEST,
            kind: UnitKind::Tank,
            turns_left: 0,
        };
        board.factory_units.push(tank);
        assert!(board.can_field_combat_units(RED));
        let mut turns = Turns::default();
        submit(
            &mut turns,
            &mut board,
            RED,
            FactoryOrdersInput {
                deployments: vec![deploy(tank, WEST)],
                ..Default::default()
            },
        )?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(turns.outcome, None);
        assert!(board.factory_units.is_empty());
        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == tank.id)
            .fixture()?;
        assert_eq!(deployed.fuel().fixture()?.current, 0);
        Ok(())
    }

    #[test]
    fn factories_and_refineries_without_cities_produce_only_fuel() -> TestResult {
        let mut definition = definition()?;
        definition
            .buildings
            .retain(|building| building.kind != BuildingKind::City);
        let refinery = Coordinate::new(2, 3);
        definition.buildings.push(BuildingPlacement {
            kind: BuildingKind::Refinery,
            position: refinery,
            owner: Some(RED),
        });
        let mut board = definition.playable_scenario().fixture()?;
        assert_eq!(board.purse(RED).dollars(), 0);
        assert!(board.cash_income(RED).is_none());
        assert_eq!(supplies::refinery_fuel_at(&board, refinery, RED), Some(256));

        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.purse(RED).dollars(), 0);
        assert_eq!(supplies::refinery_fuel_at(&board, refinery, RED), Some(320));
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(
            resolution
                .reports
                .iter()
                .all(|report| report.income_earned.is_none())
        );
        Ok(())
    }

    #[test]
    fn one_city_funds_infantry_on_turn_two_and_the_queue_survives_its_loss() -> TestResult {
        let mut definition = definition()?;
        definition.units.clear();
        definition
            .buildings
            .retain(|building| building.owner == Some(BLUE) || building.position == WEST);
        assert!(definition.playable_scenario().is_err());
        definition.buildings.push(BuildingPlacement {
            kind: BuildingKind::City,
            position: Coordinate::new(0, 0),
            owner: Some(RED),
        });
        let mut board = definition.playable_scenario().fixture()?;
        let mut turns = Turns::default();

        assert_eq!(board.purse(RED).dollars(), 1_024);
        assert_eq!(board.purse(BLUE).dollars(), 1_024);

        let purchase = FactoryOrdersInput {
            purchases: vec![buy(EAST, FactoryProduct::Infantry)],
            ..Default::default()
        };
        assert_eq!(
            turns.submit_with_factories(&mut board, BLUE, 1, vec![], purchase.clone()),
            Err("you do not have enough cash for those purchases.")
        );
        assert!(turns.accepted_plan(BLUE).is_none());
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(turns.outcome, None);
        assert_eq!(board.purse(BLUE).dollars(), 1_536);

        for building in &mut board.buildings {
            if building.kind == BuildingKind::City {
                building.sabotage();
            }
        }
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, purchase)?;
        assert_eq!(turns.outcome, None);
        assert_eq!(board.purse(BLUE).dollars(), 464);
        assert_eq!(board.factory_units.first().fixture()?.turns_left, 1);

        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(turns.outcome, None);
        let infantry = *board.factory_units.first().fixture()?;
        assert_eq!(infantry.turns_left, 0);

        let deployment = FactoryOrdersInput {
            deployments: vec![deploy(infantry, EAST)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, deployment)?;
        assert_eq!(turns.outcome, None);
        assert!(board.factory_units.is_empty());
        let deployed = board.units.first().fixture()?;
        assert_eq!(deployed.unit_id(), infantry.id);
        assert_eq!(deployed.board_position(), Some(EAST));
        Ok(())
    }

    #[test]
    fn factory_viability_requires_a_passable_deployment_square() -> TestResult {
        let mut definition = definition()?;
        definition.units.retain(|unit| unit.player_number == BLUE);
        definition
            .buildings
            .retain(|building| building.position != CENTER);
        let east_exit = Coordinate::new(2, 1);
        definition.features = [
            WEST,
            Coordinate::new(0, 1),
            east_exit,
            Coordinate::new(1, 0),
            Coordinate::new(1, 2),
        ]
        .into_iter()
        .map(|position| TerrainPlacement {
            position,
            terrain: Terrain::Water,
        })
        .collect();
        assert!(definition.playable_scenario().is_err());
        let mut board = definition.scenario().fixture()?;
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(turns.outcome, Some(GameOutcome::Victory(BLUE)));

        definition
            .features
            .iter_mut()
            .find(|feature| feature.position == east_exit)
            .fixture()?
            .terrain = Terrain::Mountains;
        let board = definition.playable_scenario().fixture()?;
        assert!(board.can_field_combat_units(RED));
        Ok(())
    }

    #[test]
    fn a_fifth_unit_at_one_factory_is_rejected_without_locking_the_turn() -> TestResult {
        let mut board = board()?;
        board.collect_cash_income();
        let mut turns = Turns::default();
        let orders = holds(&board, RED)?;
        let batch = FactoryOrdersInput {
            purchases: vec![buy(WEST, FactoryProduct::Infantry); 5],
            ..Default::default()
        };
        let result = turns.submit_with_factories(&mut board, RED, 1, orders, batch);
        assert_eq!(
            result,
            Err("all unit production slots at this factory are in use.")
        );
        assert!(turns.accepted_plan(RED).is_none());
        assert_eq!(board.purse(RED).dollars(), 7_680);
        assert!(board.factory_units.is_empty());

        let split = FactoryOrdersInput {
            purchases: vec![
                buy(WEST, FactoryProduct::Infantry),
                buy(CENTER, FactoryProduct::Infantry),
                buy(WEST, FactoryProduct::Infantry),
                buy(CENTER, FactoryProduct::Infantry),
                buy(WEST, FactoryProduct::Infantry),
            ],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, split)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.factory_units.len(), 5);

        // Three units are still building at WEST. Only one more can start there.
        let mut pair = FactoryOrdersInput {
            purchases: vec![buy(WEST, FactoryProduct::Infantry); 2],
            ..Default::default()
        };
        assert!(submit(&mut turns, &mut board, RED, pair.clone()).is_err());
        assert!(turns.accepted_plan(RED).is_none());
        pair.purchases.last_mut().fixture()?.factory = input(CENTER);
        submit(&mut turns, &mut board, RED, pair)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.factory_units.len(), 7);
        Ok(())
    }

    #[test]
    fn slots_stay_occupied_until_completion_and_never_limit_crates() -> TestResult {
        let mut board = board()?;
        let mut turns = Turns::default();
        let batch = FactoryOrdersInput {
            purchases: vec![
                buy(WEST, FactoryProduct::Infantry),
                buy(WEST, FactoryProduct::SupplyCrate),
                buy(WEST, FactoryProduct::Infantry),
                buy(WEST, FactoryProduct::Infantry),
                buy(WEST, FactoryProduct::Infantry),
            ],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, batch.clone())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;

        let truck = FactoryOrdersInput {
            purchases: vec![buy(WEST, FactoryProduct::Truck)],
            ..Default::default()
        };
        assert!(submit(&mut turns, &mut board, RED, truck).is_err());
        assert!(turns.accepted_plan(RED).is_none());
        let crate_only = FactoryOrdersInput {
            purchases: vec![buy(WEST, FactoryProduct::SupplyCrate)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, crate_only)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let stock = board.factory_crates.first().fixture()?;
        assert_eq!(stock.count, 2);
        assert!(stock.turns_left.is_empty());
        assert!(board.factory_units.iter().all(|unit| unit.turns_left == 0));

        submit(&mut turns, &mut board, RED, batch)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.factory_units.len(), 8);
        Ok(())
    }

    #[test]
    fn purchases_exceeding_unit_id_capacity_do_not_lock_the_turn() -> TestResult {
        let board = board()?;
        let mut board_snapshot = serde_json::to_value(&board)?;
        // The next red ID is 3. The only lower seat ID is reserved by the map.
        board_snapshot
            .as_object_mut()
            .fixture()?
            .insert("last_factory_unit_ids".into(), json!([5, null]));
        let mut board: Scenario = serde_json::from_value(board_snapshot)?;
        let mut turns = Turns::default();

        let over_capacity = FactoryOrdersInput {
            purchases: vec![
                buy(WEST, FactoryProduct::Infantry),
                buy(CENTER, FactoryProduct::Infantry),
            ],
            ..Default::default()
        };
        let orders = holds(&board, RED)?;
        let result = turns.submit_with_factories(&mut board, RED, 1, orders, over_capacity);
        assert_eq!(result, Err("no more unit ids are available."));
        assert!(turns.accepted_plan(RED).is_none());
        assert_eq!(board.purse(RED).dollars(), 5_120);
        assert!(board.factory_units.is_empty());

        let purchase = FactoryOrdersInput {
            purchases: vec![
                buy(CENTER, FactoryProduct::SupplyCrate),
                buy(WEST, FactoryProduct::Infantry),
            ],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, purchase.clone())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(turns.number, 2);
        assert_eq!(
            board.factory_units.first().fixture()?.id,
            UnitId::parse("3").fixture()?
        );
        assert!(submit(&mut turns, &mut board, RED, purchase).is_err());
        assert!(turns.accepted_plan(RED).is_none());

        let crate_only = FactoryOrdersInput {
            purchases: vec![buy(CENTER, FactoryProduct::SupplyCrate)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, crate_only)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(
            board.factory_crates,
            [FactoryCrateStock {
                factory: CENTER,
                count: 2,
                turns_left: vec![],
            }]
        );
        assert_eq!(board.factory_units.len(), 1);
        Ok(())
    }

    #[test]
    fn an_underfunded_factory_needs_a_surviving_city_to_prevent_defeat() -> TestResult {
        let mut board = board()?;
        board.units.retain(|unit| unit.player_number() == BLUE);
        let city = Coordinate::new(0, 0);
        board.buildings.retain(|building| {
            building.owner != Some(RED) || building.position == WEST || building.position == city
        });
        board.debit_purse(RED, board.purse(RED).dollars())?;
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.purse(RED).dollars(), 512);
        assert_eq!(turns.outcome, None);

        board
            .buildings
            .iter_mut()
            .find(|building| building.position == city)
            .fixture()?
            .sabotage();
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(board.purse(RED).dollars(), 512);
        assert_eq!(turns.outcome, Some(GameOutcome::Victory(BLUE)));
        Ok(())
    }

    #[test]
    fn queues_progress_independently_and_reinforcements_act_on_arrival() -> TestResult {
        let mut board = board()?;
        let mut turns = Turns::default();
        let over_budget = FactoryOrdersInput {
            purchases: vec![
                buy(WEST, FactoryProduct::FieldGun),
                buy(CENTER, FactoryProduct::SupplyCrate),
                buy(CENTER, FactoryProduct::Infantry),
            ],
            ..Default::default()
        };
        assert!(submit(&mut turns, &mut board, RED, over_budget).is_err());
        assert!(turns.accepted_plan(RED).is_none());
        assert!(board.factory_units.is_empty());
        assert!(board.factory_crates.is_empty());
        assert_eq!(board.purse(RED).dollars(), 5_120);

        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let red_purchases = FactoryOrdersInput {
            purchases: vec![
                buy(WEST, FactoryProduct::Infantry),
                buy(CENTER, FactoryProduct::Truck),
            ],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, red_purchases)?;
        assert_eq!(board.purse(RED).dollars(), 7_680);
        let blue_purchase = FactoryOrdersInput {
            purchases: vec![buy(EAST, FactoryProduct::Infantry)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, BLUE, blue_purchase)?;
        assert_eq!(board.purse(RED).dollars(), 7_096);
        let red_units = FactorySnapshot::new(&board, RED, FactoryOrders::default()).units;
        assert_eq!(
            red_units
                .iter()
                .map(|unit| unit.factory)
                .collect::<Vec<_>>(),
            vec![WEST, CENTER]
        );
        assert!(red_units.iter().all(|unit| unit.turns_left == 1));
        let blue_units = FactorySnapshot::new(&board, BLUE, FactoryOrders::default()).units;
        assert_eq!(blue_units.len(), 1);
        assert_eq!(blue_units.first().fixture()?.factory, EAST);
        let ids: Vec<_> = red_units
            .iter()
            .chain(&blue_units)
            .map(|unit| unit.id.to_string())
            .collect();
        assert_eq!(ids, ["65535", "65533", "65534"]);
        assert_eq!(
            serde_json::from_slice::<Scenario>(&serde_json::to_vec(&board)?)?,
            board
        );

        let infantry = *red_units.first().fixture()?;
        let exit = Coordinate::new(1, 2);
        let destination = Coordinate::new(2, 2);
        let mut movement = deploy(infantry, exit);
        movement.path = Some(vec![input(exit), input(destination)]);
        let deployment = FactoryOrdersInput {
            deployments: vec![movement],
            ..Default::default()
        };
        assert!(submit(&mut turns, &mut board, RED, deployment.clone()).is_err());
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, RED, deployment)?;
        assert!(!board.units.iter().any(|unit| unit.unit_id() == infantry.id));
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == infantry.id)
            .fixture()?;
        assert_eq!(deployed.board_position(), Some(destination));
        let supplies = deployed.supplies();
        assert_eq!(
            supplies.current(),
            supplies.maximum()
                - supplies.upkeep_per_turn()
                - supplies.movement_cost(&board.map, &[exit, destination])
        );
        assert_eq!(board.factory_units.len(), 2);
        assert!(board.factory_units.iter().all(|unit| unit.factory != WEST));
        let frames = &turns.last_resolution.as_ref().fixture()?.frames;
        assert!(
            frames.first().fixture()?.units.iter().any(|unit| {
                unit.unit_id() == infantry.id && unit.board_position() == Some(exit)
            })
        );
        Ok(())
    }

    #[test]
    fn a_unit_can_hold_on_its_factory() -> TestResult {
        let mut board = board()?;
        let ready = FactoryUnit {
            id: board
                .allocate_factory_unit_id(FactoryIdSeat {
                    index: RED.index(),
                    count: PlayerNumber::ALL.len(),
                })
                .fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        board.factory_units.push(ready);
        let mut turns = Turns::default();
        let diagonal = FactoryOrdersInput {
            deployments: vec![deploy(ready, Coordinate::new(2, 2))],
            ..Default::default()
        };
        assert!(submit(&mut turns, &mut board, RED, diagonal).is_err());

        let hold = FactoryOrdersInput {
            deployments: vec![deploy(ready, WEST)],
            ..Default::default()
        };
        board.units.first_mut().fixture()?.move_to(WEST);
        assert!(submit(&mut turns, &mut board, RED, hold.clone()).is_err());
        let mut departure = holds(&board, RED)?;
        departure.first_mut().fixture()?.path = vec![input(WEST), input(Coordinate::new(1, 2))];
        assert!(AcceptedTurnPlan::validate(&board, RED, departure, hold.clone()).is_err());

        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(0, 4));
        submit(&mut turns, &mut board, RED, hold)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == ready.id)
            .fixture()?;
        assert_eq!(deployed.board_position(), Some(WEST));
        assert_eq!(deployed.direction(), Some(Direction::East));
        Ok(())
    }

    #[test]
    fn infantry_can_deploy_into_both_berths_of_a_parked_truck() -> TestResult {
        let mut board = board()?;
        let parked = Coordinate::new(2, 1);
        board
            .units
            .last_mut()
            .fixture()?
            .move_to(Coordinate::new(2, 2));
        let truck = UnitId::parse("3").fixture()?;
        board
            .units
            .push(Unit::starting(truck, RED, UnitKind::Truck, parked, None));
        let first = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        let second = FactoryUnit {
            id: UnitId::parse("5").fixture()?,
            factory: CENTER,
            ..first
        };
        board.factory_units.extend([first, second]);
        let mut explicit_hold = deploy(second, parked);
        explicit_hold.path = Some(vec![input(parked)]);
        let factories = FactoryOrdersInput {
            deployments: vec![deploy(first, parked), explicit_hold],
            ..Default::default()
        };
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, factories)?;
        let accepted = &turns.accepted_plan(RED).fixture()?.factory_orders;
        assert_eq!(accepted.deployments.len(), 2);
        assert_eq!(board.passenger_count(truck), 0);
        assert_eq!(board.factory_units, [first, second]);
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;

        assert!(board.factory_units.is_empty());
        assert_eq!(board.passenger_count(truck), 2);
        let resolution = turns.last_resolution.as_ref().fixture()?;
        let opening = resolution.frames.first().fixture()?;
        let visible = visibility::visible_tiles(&board, BLUE);
        let opponent = visibility::observed_resolution(&board, BLUE, &visible, resolution);
        assert!(visible.contains(&parked));
        for id in [first.id, second.id] {
            let deployed = opening
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?;
            assert_eq!(deployed.carrier_id(), Some(truck));
            assert!(
                opponent
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.units)
                    .all(|unit| unit.unit_id() != id)
            );
            assert!(opponent.events.iter().all(|event| event.unit_id != id));
            let passenger = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?;
            assert_eq!(passenger.carrier_id(), Some(truck));
            assert_eq!(passenger.board_position(), None);
            let supplies = passenger.supplies();
            assert_eq!(
                supplies.current(),
                supplies.maximum() - supplies.upkeep_per_turn()
            );
        }
        Ok(())
    }

    #[test]
    fn direct_infantry_deployment_requires_a_parked_ally_and_free_berth() -> TestResult {
        let mut board = board()?;
        let parked = Coordinate::new(1, 2);
        let truck = UnitId::parse("3").fixture()?;
        let infantry = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        let extra = FactoryUnit {
            id: UnitId::parse("5").fixture()?,
            ..infantry
        };
        board.factory_units.extend([infantry, extra]);
        let factories = FactoryOrdersInput {
            deployments: vec![deploy(infantry, parked)],
            ..Default::default()
        };
        board
            .units
            .push(Unit::starting(truck, BLUE, UnitKind::Truck, parked, None));
        assert!(accept_factories(&board, RED, factories.clone()).is_err());
        *board.units.last_mut().fixture()? =
            Unit::starting(truck, RED, UnitKind::Truck, parked, None);
        board.factory_units.first_mut().fixture()?.kind = UnitKind::FieldGun;
        assert!(accept_factories(&board, RED, factories.clone()).is_err());
        board.factory_units.first_mut().fixture()?.kind = UnitKind::Infantry;
        let mut departure = holds(&board, RED)?;
        departure.last_mut().fixture()?.path.push(input(WEST));
        assert_eq!(
            AcceptedTurnPlan::validate(&board, RED, departure, factories.clone()).err(),
            Some("the truck must stay parked for direct infantry deployment.")
        );
        let mut dismount = holds(&board, RED)?;
        dismount.last_mut().fixture()?.unloads =
            Some(vec![UnloadOrderInput::new(infantry.id, WEST)]);
        assert!(AcceptedTurnPlan::validate(&board, RED, dismount, factories.clone()).is_err());

        let mut movement = factories.clone();
        movement.deployments.first_mut().fixture()?.path = Some(vec![input(parked), input(WEST)]);
        assert!(accept_factories(&board, RED, movement).is_err());

        board
            .units
            .last_mut()
            .fixture()?
            .supply_cargo
            .push(full_supply_crate());
        assert!(accept_factories(&board, RED, factories.clone()).is_ok());
        let mut overbooked = factories.clone();
        overbooked.deployments.push(deploy(extra, parked));
        assert_eq!(
            AcceptedTurnPlan::validate(&board, RED, holds(&board, RED)?, overbooked).err(),
            Some("the truck has no room for another unit.")
        );
        board.supply_crates.push(GroundSupplyCrate {
            position: parked,
            stock: full_supply_crate(),
        });
        let mut pickup = holds(&board, RED)?;
        pickup.last_mut().fixture()?.pickup_ground_freight = Some(ResourceKind::Supply);
        assert!(AcceptedTurnPlan::validate(&board, RED, pickup, factories.clone()).is_err());

        board.units.first_mut().fixture()?.board(truck);
        let mut unloading = holds(&board, RED)?;
        unloading.last_mut().fixture()?.crate_unloads = Some(vec![CrateUnloadInput::new(0, WEST)]);
        assert!(AcceptedTurnPlan::validate(&board, RED, unloading, factories).is_err());
        Ok(())
    }

    #[test]
    fn a_stopped_truck_leaves_waiting_infantry_on_the_factory_exit() -> TestResult {
        let mut board = board()?;
        let exit = Coordinate::new(1, 2);
        let blocked = Coordinate::new(2, 2);
        let start = Coordinate::new(3, 2);
        board.units.last_mut().fixture()?.move_to(blocked);
        let truck = UnitId::parse("3").fixture()?;
        board
            .units
            .push(Unit::starting(truck, RED, UnitKind::Truck, start, None));
        let infantry = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        board.factory_units.push(infantry);
        let mut pickup = holds(&board, RED)?;
        pickup
            .last_mut()
            .fixture()?
            .path
            .extend([input(blocked), input(exit)]);
        let factories = FactoryOrdersInput {
            deployments: vec![deploy(infantry, exit)],
            ..Default::default()
        };
        let mut turns = Turns::default();
        turns.submit_with_factories(&mut board, RED, 1, pickup, factories)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let waiting = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == infantry.id)
            .fixture()?;
        assert_eq!(waiting.board_position(), Some(exit));
        assert_eq!(board.passenger_count(truck), 0);
        Ok(())
    }

    #[test]
    fn a_truck_can_move_to_pick_up_a_field_gun_on_deployment() -> TestResult {
        let mut definition = definition()?;
        let refinery = Coordinate::new(2, 2);
        definition.buildings.push(BuildingPlacement {
            kind: BuildingKind::Refinery,
            position: refinery,
            owner: Some(RED),
        });
        let mut board = definition.scenario().fixture()?;
        let exit = Coordinate::new(1, 2);
        let pickup = Coordinate::new(2, 1);
        let truck = FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: WEST,
            kind: UnitKind::Truck,
            turns_left: 0,
        };
        board.factory_units.push(truck);
        let passenger = board.units.first().fixture()?.unit_id();
        let occupant = |kind| Unit::starting(passenger, RED, kind, pickup, Some(Direction::East));
        let mut movement = deploy(truck, exit);
        movement.path = Some(vec![input(exit), input(WEST), input(pickup)]);
        let plan = FactoryOrdersInput {
            deployments: vec![movement],
            ..Default::default()
        };
        *board.units.first_mut().fixture()? = occupant(UnitKind::FieldGun);
        let occupied_exit = FactoryOrdersInput {
            deployments: vec![deploy(truck, pickup)],
            ..Default::default()
        };
        assert!(accept_factories(&board, RED, occupied_exit).is_err());
        let mut blocked = board.clone();
        *blocked.units.first_mut().fixture()? = occupant(UnitKind::Tank);
        assert!(accept_factories(&blocked, RED, plan.clone()).is_err());

        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, plan)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let deployed = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == truck.id)
            .fixture()?;
        assert_eq!(deployed.board_position(), Some(pickup));
        // Two empty-truck steps before boarding and local replenishment.
        assert_eq!(deployed.fuel().fixture()?.current, 256);
        assert_eq!(
            supplies::refinery_fuel_at(&board, refinery, RED),
            Some(FUEL_PER_REFINERY_PER_TURN - 16)
        );
        let gun = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == passenger)
            .fixture()?;
        assert_eq!(gun.carrier_id(), Some(truck.id));
        Ok(())
    }

    #[test]
    fn trucks_can_meet_a_deployed_field_gun_at_either_start_or_after_both_move() -> TestResult {
        let exit = Coordinate::new(1, 2);
        let start = Coordinate::new(2, 2);
        let truck = UnitId::parse("1").fixture()?;
        let gun = FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: WEST,
            kind: UnitKind::FieldGun,
            turns_left: 0,
        };
        for route in [
            vec![start, exit],
            vec![start],
            vec![start, Coordinate::new(2, 1), WEST],
        ] {
            let mut board = board()?;
            *board.units.first_mut().fixture()? =
                Unit::starting(truck, RED, UnitKind::Truck, start, None);
            board.factory_units.push(gun);
            let meeting = *route.last().fixture()?;
            let mut deployment = deploy(gun, exit);
            if meeting != exit {
                deployment.path = Some(vec![input(exit), input(meeting)]);
            }
            let factories = FactoryOrdersInput {
                deployments: vec![deployment],
                ..Default::default()
            };
            let mut orders = holds(&board, RED)?;
            if meeting != exit {
                orders.first_mut().fixture()?.path.push(input(exit));
                assert!(
                    AcceptedTurnPlan::validate(&board, RED, orders.clone(), factories.clone())
                        .is_err()
                );
            }
            orders.first_mut().fixture()?.path = route.into_iter().map(input).collect();
            let mut turns = Turns::default();
            turns.submit_with_factories(&mut board, RED, 1, orders, factories)?;
            submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
            let passenger = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == gun.id)
                .fixture()?;
            assert_eq!(passenger.carrier_id(), Some(truck));
            assert_eq!(board.physical_position(passenger), Some(meeting));
            assert!(board.factory_units.is_empty());
        }
        Ok(())
    }

    #[test]
    fn deployed_truck_shares_its_exit_only_with_valid_boarding_orders() -> TestResult {
        let mut board = board()?;
        let truck = FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: WEST,
            kind: UnitKind::Truck,
            turns_left: 0,
        };
        let infantry = FactoryUnit {
            id: UnitId::parse("4").fixture()?,
            kind: UnitKind::Infantry,
            ..truck
        };
        let extra = FactoryUnit {
            id: UnitId::parse("5").fixture()?,
            ..infantry
        };
        board.factory_units.extend([truck, infantry, extra]);
        let rider = board.units.first_mut().fixture()?;
        rider.move_to(Coordinate::new(1, 2));
        let rider_id = rider.unit_id();
        let mut orders = holds(&board, RED)?;
        orders.first_mut().fixture()?.path.push(input(WEST));
        let boarding = |unit, exit| {
            let mut deployment = deploy(unit, exit);
            deployment.path = Some(vec![input(exit), input(WEST)]);
            deployment
        };
        let factories = FactoryOrdersInput {
            deployments: vec![
                boarding(infantry, Coordinate::new(2, 1)),
                deploy(truck, WEST),
            ],
            ..Default::default()
        };
        let mut attacking = factories.clone();
        let attacker = attacking.deployments.first_mut().fixture()?;
        attacker.attack_direction = Some(Direction::North);
        assert!(AcceptedTurnPlan::validate(&board, RED, orders.clone(), attacking).is_err());
        let mut overbooked = factories.clone();
        overbooked
            .deployments
            .push(boarding(extra, Coordinate::new(0, 1)));
        assert_eq!(
            AcceptedTurnPlan::validate(&board, RED, orders.clone(), overbooked).err(),
            Some("the truck has no room for another unit.")
        );

        let mut turns = Turns::default();
        turns.submit_with_factories(&mut board, RED, 1, orders, factories)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        for id in [rider_id, infantry.id] {
            let passenger = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?;
            assert_eq!(passenger.carrier_id(), Some(truck.id));
        }
        assert_eq!(board.factory_units, [extra]);
        Ok(())
    }

    #[test]
    fn a_reinforcement_can_end_at_an_enemy_starting_square() -> TestResult {
        let exit = Coordinate::new(3, 2);
        let destination = Coordinate::new(5, 2);
        for enemy_leaves in [false, true] {
            let mut board = board()?;
            let ready = FactoryUnit {
                id: board
                    .allocate_factory_unit_id(FactoryIdSeat {
                        index: RED.index(),
                        count: PlayerNumber::ALL.len(),
                    })
                    .fixture()?,
                factory: CENTER,
                kind: UnitKind::Infantry,
                turns_left: 0,
            };
            board.factory_units.push(ready);
            board
                .units
                .iter_mut()
                .find(|unit| unit.player_number() == RED)
                .fixture()?
                .move_to(Coordinate::new(5, 3));
            let enemy = board
                .units
                .iter_mut()
                .find(|unit| unit.player_number() == BLUE)
                .fixture()?;
            enemy.move_to(destination);
            let enemy_id = enemy.unit_id();
            let visible = visibility::visible_tiles(&board, RED);
            let observed = visibility::observed_scenario(&board, RED, &visible);
            assert!(observed.units.iter().any(|unit| unit.unit_id() == enemy_id));

            let route = (3..=5).map(|x| input(Coordinate::new(x, 2))).collect();
            let mut deployment = deploy(ready, exit);
            deployment.path = Some(route);
            let mut turns = Turns::default();
            submit(
                &mut turns,
                &mut board,
                RED,
                FactoryOrdersInput {
                    deployments: vec![deployment],
                    ..Default::default()
                },
            )?;
            let mut enemy_orders = holds(&board, BLUE)?;
            if enemy_leaves {
                enemy_orders
                    .first_mut()
                    .fixture()?
                    .path
                    .push(input(Coordinate::new(6, 2)));
            }
            turns.submit(&mut board, BLUE, 1, enemy_orders).fixture()?;
            let reinforcement = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == ready.id)
                .fixture()?;
            let end = if enemy_leaves {
                destination
            } else {
                Coordinate::new(4, 2)
            };
            assert_eq!(reinforcement.board_position(), Some(end));
        }
        Ok(())
    }

    #[test]
    fn a_concealed_occupant_blocks_deployment_only_at_resolution() -> TestResult {
        let mut board = board()?;
        board.map =
            Map::from_ascii("........\n........\n.#......\n........\n........").fixture()?;
        let exit = Coordinate::new(1, 2);
        let ready = FactoryUnit {
            id: board
                .allocate_factory_unit_id(FactoryIdSeat {
                    index: RED.index(),
                    count: PlayerNumber::ALL.len(),
                })
                .fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        board.factory_units.push(ready);
        board
            .units
            .iter_mut()
            .find(|unit| unit.player_number() == BLUE)
            .fixture()?
            .move_to(exit);

        let mut turns = Turns::default();
        submit(
            &mut turns,
            &mut board,
            RED,
            FactoryOrdersInput {
                deployments: vec![deploy(ready, exit)],
                ..Default::default()
            },
        )?;
        assert!(turns.accepted_plan(RED).is_some());
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert!(board.factory_units.contains(&ready));
        assert!(board.units.iter().all(|unit| unit.unit_id() != ready.id));
        Ok(())
    }

    fn submit_west_ambush(turns: &mut Turns, board: &mut Scenario) -> TestResult {
        let mut orders = holds(board, BLUE)?;
        let ambush = orders.first_mut().fixture()?;
        ambush.ambush = Some(true);
        ambush.direction = Some(Direction::West);
        let issues = turns.submit(board, BLUE, turns.number, orders)?;
        assert!(issues.is_empty(), "{issues:?}");
        Ok(())
    }

    fn ready_infantry(board: &mut Scenario) -> TestResult<FactoryUnit> {
        let unit = FactoryUnit {
            id: board
                .allocate_factory_unit_id(factory_id_seat(RED))
                .fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        board.factory_units.push(unit);
        Ok(unit)
    }

    #[test]
    fn factory_ambush_resolves_before_the_first_step() -> TestResult {
        let exit = Coordinate::new(1, 2);
        let escape = Coordinate::new(1, 3);
        let ambusher = Coordinate::new(2, 2);
        for (destination, attack_direction) in [
            (Some(escape), None),
            (None, None),
            (Some(escape), Some(Direction::South)),
            (Some(ambusher), Some(Direction::East)),
        ] {
            let mut board = board()?;
            board.units.get_mut(1).fixture()?.move_to(ambusher);
            let ready = ready_infantry(&mut board)?;
            let mut deployment = deploy(ready, exit);
            deployment.path = destination.map(|end| vec![input(exit), input(end)]);
            deployment.attack_direction = attack_direction;
            let mut turns = Turns::default();
            let mut orders = holds(&board, RED)?;
            // An unrelated move distinguishes an opening shot from a turn-end shot.
            let ally = board.units.first().fixture()?.unit_id();
            let away = Coordinate::new(0, 3);
            orders.first_mut().fixture()?.path.push(input(away));
            let issues = turns.submit_with_factories(
                &mut board,
                RED,
                1,
                orders,
                FactoryOrdersInput {
                    deployments: vec![deployment],
                    ..Default::default()
                },
            )?;
            assert!(issues.is_empty(), "{issues:?}");
            submit_west_ambush(&mut turns, &mut board)?;

            let resolution = turns.last_resolution.as_ref().fixture()?;
            let event = resolution
                .events
                .iter()
                .find(|event| event.unit_id == ready.id)
                .fixture()?;
            assert_eq!(event.path, [exit]);
            let volley = resolution
                .frames
                .iter()
                .find(|frame| !frame.shots.is_empty())
                .fixture()?;
            let hit = volley
                .shots
                .iter()
                .find(|shot| shot.kind == CombatKind::Ambush)
                .fixture()?;
            assert_eq!(hit.target.unit_id(), ready.id);
            assert_eq!(hit.destination, exit);
            assert!(hit.damage > 0);
            let reply = volley.shots.iter().any(|shot| {
                shot.kind == CombatKind::AttackMove && shot.attacker.unit_id() == ready.id
            });
            assert_eq!(reply, destination == Some(ambusher));
            let position = |units: &[Unit]| {
                units
                    .iter()
                    .find(|unit| unit.unit_id() == ally)
                    .and_then(Unit::board_position)
            };
            assert_eq!(position(&volley.units), Some(Coordinate::new(0, 4)));
            assert_eq!(position(&board.units), Some(away));
        }
        Ok(())
    }

    #[test]
    fn factory_ambush_cannot_target_a_concealed_exit() -> TestResult {
        let mut board = board()?;
        let exit = Coordinate::new(1, 2);
        let escape = Coordinate::new(1, 3);
        board.map = Map::new(
            8,
            5,
            Terrain::Plain,
            BTreeMap::from([(exit, Terrain::Forest)]),
        )
        .fixture()?;
        board
            .units
            .get_mut(1)
            .fixture()?
            .move_to(Coordinate::new(2, 2));
        let ready = ready_infantry(&mut board)?;
        let mut deployment = deploy(ready, exit);
        deployment.path = Some(vec![input(exit), input(escape)]);
        let mut turns = Turns::default();
        submit(
            &mut turns,
            &mut board,
            RED,
            FactoryOrdersInput {
                deployments: vec![deployment],
                ..Default::default()
            },
        )?;
        submit_west_ambush(&mut turns, &mut board)?;
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(resolution.frames.iter().all(|frame| frame.shots.is_empty()));
        let unit = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == ready.id)
            .fixture()?;
        assert_eq!(unit.board_position(), Some(escape));
        let visible = visibility::visible_tiles(&board, BLUE);
        let opponent = visibility::observed_resolution(&board, BLUE, &visible, resolution);
        let opening = opponent.frames.first().fixture()?;
        assert!(opening.units.iter().all(|unit| unit.unit_id() != ready.id));
        Ok(())
    }

    #[test]
    fn factory_ambush_selects_the_nearest_visible_arrival_once() -> TestResult {
        let mut board = board()?;
        let gun = board.units.get_mut(1).fixture()?;
        *gun = Unit::starting(
            gun.unit_id(),
            BLUE,
            UnitKind::FieldGun,
            CENTER,
            Some(Direction::West),
        );
        let parked = Coordinate::new(2, 1);
        let truck = UnitId::parse("3").fixture()?;
        board
            .units
            .push(Unit::starting(truck, RED, UnitKind::Truck, parked, None));
        let near = ready_infantry(&mut board)?;
        let passenger = ready_infantry(&mut board)?;
        let far = ready_infantry(&mut board)?;
        let mut turns = Turns::default();
        submit_west_ambush(&mut turns, &mut board)?;
        submit(
            &mut turns,
            &mut board,
            RED,
            FactoryOrdersInput {
                deployments: vec![
                    deploy(far, Coordinate::new(0, 1)),
                    deploy(passenger, parked),
                    deploy(near, WEST),
                ],
                ..Default::default()
            },
        )?;

        // The closer truck started on the board and its passenger never stepped out.
        assert_eq!(board.passenger_count(truck), 1);
        let resolution = turns.last_resolution.as_ref().fixture()?;
        let mut shots = resolution.frames.iter().flat_map(|frame| &frame.shots);
        assert_eq!(shots.next().fixture()?.target.unit_id(), near.id);
        assert!(shots.next().is_none());
        Ok(())
    }

    #[test]
    fn a_tank_attack_move_intercepts_infantry_moving_out_of_a_factory() -> TestResult {
        let mut board = board()?;
        let tank_start = Coordinate::new(2, 1);
        let tank_id = board.units.get(1).fixture()?.unit_id();
        *board.units.get_mut(1).fixture()? = Unit::starting(
            tank_id,
            BLUE,
            UnitKind::Tank,
            tank_start,
            Some(Direction::West),
        );
        let ready = FactoryUnit {
            id: board
                .allocate_factory_unit_id(FactoryIdSeat {
                    index: RED.index(),
                    count: PlayerNumber::ALL.len(),
                })
                .fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        board.factory_units.push(ready);
        let mut infantry_move = deploy(ready, WEST);
        infantry_move.path = Some(vec![input(WEST), input(Coordinate::new(1, 2))]);
        let tank_attack = serde_json::from_value(json!({
            "unit_id": tank_id.to_string(),
            "path": [input(tank_start), input(WEST), input(Coordinate::new(0, 1))],
            "direction": "West",
            "attack_move": true,
        }))?;

        let mut turns = Turns::default();
        submit(
            &mut turns,
            &mut board,
            RED,
            FactoryOrdersInput {
                deployments: vec![infantry_move],
                ..Default::default()
            },
        )?;
        turns
            .submit(&mut board, BLUE, turns.number, vec![tank_attack])
            .fixture()?;

        let resolution = turns.last_resolution.as_ref().fixture()?;
        for player in [RED, BLUE] {
            let visible = visibility::visible_tiles(&board, player);
            let projected = visibility::observed_resolution(&board, player, &visible, resolution);
            let opening = projected.frames.first().fixture()?;
            let infantry = opening
                .units
                .iter()
                .find(|unit| unit.unit_id() == ready.id)
                .fixture()?;
            assert_eq!(infantry.board_position(), Some(WEST));
            let tank = opening
                .units
                .iter()
                .find(|unit| unit.unit_id() == tank_id)
                .fixture()?;
            assert_eq!(tank.board_position(), Some(tank_start));
            assert!(
                projected
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .any(|shot| {
                        shot.attacker.unit_id() == tank_id
                            && shot.target.unit_id() == ready.id
                            && shot.destination == WEST
                    })
            );
        }
        let tank = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == tank_id)
            .fixture()?;
        assert_eq!(tank.board_position(), Some(tank_start));
        Ok(())
    }

    #[test]
    fn a_legacy_factory_attack_move_can_fire_from_its_exit() -> TestResult {
        let mut board = board()?;
        board
            .units
            .get_mut(1)
            .fixture()?
            .move_to(Coordinate::new(2, 2));
        let ready = FactoryUnit {
            id: board
                .allocate_factory_unit_id(FactoryIdSeat {
                    index: RED.index(),
                    count: PlayerNumber::ALL.len(),
                })
                .fixture()?,
            factory: WEST,
            kind: UnitKind::Infantry,
            turns_left: 0,
        };
        board.factory_units.push(ready);

        let exit = Coordinate::new(1, 2);
        let mut attack = deploy(ready, exit);
        attack.attack_direction = Some(Direction::East);
        attack.path = Some(vec![input(WEST), input(exit)]);
        let deployment = FactoryOrdersInput {
            deployments: vec![attack],
            ..Default::default()
        };
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, deployment)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;

        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(
            resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .any(|shot| { shot.attacker.unit_id() == ready.id && shot.origin == exit })
        );
        Ok(())
    }

    #[test]
    fn contested_or_occupied_exits_keep_units_ready_and_destruction_clears_only_its_queue()
    -> TestResult {
        let mut board = board()?;
        board.collect_cash_income();
        let red_order = FactoryOrdersInput {
            purchases: vec![
                buy(WEST, FactoryProduct::Infantry),
                buy(CENTER, FactoryProduct::Infantry),
            ],
            ..Default::default()
        };
        let blue_order = FactoryOrdersInput {
            purchases: vec![buy(EAST, FactoryProduct::Infantry)],
            ..Default::default()
        };
        let red = accept_factories(&board, RED, red_order)?;
        let blue = accept_factories(&board, BLUE, blue_order)?;
        red.apply_purchases(&mut board, RED, CrateDelivery::Immediate)?;
        blue.apply_purchases(&mut board, BLUE, CrateDelivery::Immediate)?;
        finish_production(&mut board);
        finish_production(&mut board);
        let center = *board
            .factory_units
            .iter()
            .find(|unit| unit.factory == CENTER)
            .fixture()?;
        let east = *board
            .factory_units
            .iter()
            .find(|unit| unit.factory == EAST)
            .fixture()?;
        let destination = Coordinate::new(4, 1);
        let red = accept_factories(
            &board,
            RED,
            FactoryOrdersInput {
                deployments: vec![deploy(center, destination)],
                ..Default::default()
            },
        )?;
        let blue = accept_factories(
            &board,
            BLUE,
            FactoryOrdersInput {
                deployments: vec![deploy(east, destination)],
                ..Default::default()
            },
        )?;
        let mut issues = Vec::new();
        let contested = super::deploy(&mut board, &mut [red.clone(), blue], &mut issues);
        assert!(contested.orders.is_empty());
        assert!(contested.ids.is_empty());
        assert_eq!(board.factory_units.len(), 3);
        board.units.first_mut().fixture()?.move_to(destination);
        let blocked = super::deploy(
            &mut board,
            &mut [red, FactoryOrders::default()],
            &mut issues,
        );
        assert!(blocked.orders.is_empty());
        assert!(blocked.ids.is_empty());
        assert!(issues.is_empty());
        assert_eq!(board.factory_units.len(), 3);
        board
            .buildings
            .iter_mut()
            .find(|building| building.position == CENTER)
            .fixture()?
            .sabotage();
        finish_production(&mut board);
        assert_eq!(
            board
                .factory_units
                .iter()
                .map(|unit| unit.factory)
                .collect::<Vec<_>>(),
            vec![WEST, EAST]
        );
        Ok(())
    }
}
