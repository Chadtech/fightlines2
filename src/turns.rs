use crate::{
    combat::{self, IndirectImpact, Shot},
    factory::{
        self, CrateDelivery, DeploymentDraft, FactoryCargoInput, FactoryOrders, FactoryOrdersInput,
        FactoryPlanDraft,
    },
    map::{Coordinate, Terrain},
    money::Income,
    movement,
    movement_resolution::{self, OpeningUnits},
    player_number::PlayerNumber,
    scenario::{
        Building, BuildingKind, Direction, Entrenchment, ResourceKind, ResourceSettlement,
        Scenario, SpriteFacing, Unit, UnitId, UnitKind,
    },
    supplies::{
        self, BuildingLoad, CrateUnload, GroundFreightChange, GroundSupplyCrate, SupplyOrder,
    },
    unit_loss::UnitLoss,
    unit_order::{
        ArrivalFacing, Journey, OrderAction, TransportPlan, UnitOrder, UnitOrderKind, UnloadOrder,
    },
    visibility,
};
use juniper::{GraphQLEnum, GraphQLInputObject, GraphQLObject, graphql_object};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct CoordinateInput {
    pub(crate) x: i32,
    pub(crate) y: i32,
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct UnitOrderInput {
    pub(crate) unit_id: String,
    /// Includes the starting square. Use just that square for an order in place.
    pub(crate) path: Vec<CoordinateInput>,
    /// Facing for ambush, stand ground, or the end of an attack move.
    /// Required when attacking in place.
    pub(crate) direction: Option<Direction>,
    /// Stationary combat readiness, with direction selecting the firing line.
    pub(crate) ambush: Option<bool>,
    /// Stationary defensive readiness without firing.
    pub(crate) stand_ground: Option<bool>,
    /// Infantry spend the turn preparing persistent protection.
    pub(crate) dig_in: Option<bool>,
    /// Infantry already on a building spend the whole turn destroying it.
    pub(crate) sabotage: Option<bool>,
    /// Stationary field-gun shell aimed at a tile, independently of sight.
    pub(crate) indirect_fire: Option<CoordinateInput>,
    /// Attack along a route or from the starting square without moving.
    pub(crate) attack_move: Option<bool>,
    /// Passenger destinations after this truck moves.
    pub(crate) unloads: Option<Vec<UnloadOrderInput>>,
    pub(crate) load_crates: Option<i32>,
    /// Total fuel reserved for this truck's refinery drums, including a partial last drum.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) refinery_fuel: Option<i32>,
    /// Collect one ground load of this resource at the planned destination.
    pub(crate) pickup_ground_freight: Option<ResourceKind>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) factory_cargo: Option<FactoryCargoInput>,
    pub(crate) crate_unloads: Option<Vec<CrateUnloadInput>>,
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct UnloadOrderInput {
    unit_id: String,
    destination: CoordinateInput,
}

impl UnloadOrderInput {
    pub(crate) fn new(passenger: UnitId, destination: Coordinate) -> Self {
        Self {
            unit_id: passenger.to_string(),
            destination: CoordinateInput {
                x: destination.x(),
                y: destination.y(),
            },
        }
    }

    pub(crate) fn destination_coordinate(&self) -> Result<Coordinate, &'static str> {
        let x = u16::try_from(self.destination.x).map_err(|_| "unloading is outside the map.")?;
        let y = u16::try_from(self.destination.y).map_err(|_| "unloading is outside the map.")?;
        Ok(Coordinate::new(x, y))
    }

    pub(crate) fn is_for(&self, passenger: UnitId) -> bool {
        UnitId::parse(&self.unit_id) == Some(passenger)
    }
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct CrateUnloadInput {
    cargo_index: i32,
    pub(crate) destination: CoordinateInput,
}

impl CrateUnloadInput {
    pub(crate) fn new(cargo_index: i32, destination: Coordinate) -> Self {
        Self {
            cargo_index,
            destination: CoordinateInput {
                x: destination.x(),
                y: destination.y(),
            },
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum TurnEventKind {
    Move,
    Ambush,
    StandGround,
    Load,
    Unload,
    Hold,
    MovementStopped,
    Sabotage,
}

/// Ordered presentation events. Future attacks and interruptions belong here;
/// clients replay these outcomes rather than reimplementing resolution rules.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TurnEvent {
    pub rotation_direction: Option<Direction>,
    pub initial_direction: Option<Direction>,
    pub initial_sprite_facing: SpriteFacing,
    pub initial_carrier: Option<UnitId>,
    pub carrier_id: Option<UnitId>,
    pub kind: TurnEventKind,
    pub unit_id: UnitId,
    pub path: Vec<Coordinate>,
}

#[graphql_object]
impl TurnEvent {
    fn rotation_direction(&self) -> Option<Direction> {
        self.rotation_direction
    }
    fn initial_carrier(&self) -> Option<String> {
        self.initial_carrier.map(|id| id.to_string())
    }
    fn carrier_id(&self) -> Option<String> {
        self.carrier_id.map(|id| id.to_string())
    }
    fn initial_sprite_facing(&self) -> SpriteFacing {
        self.initial_sprite_facing
    }
    fn initial_direction(&self) -> Option<Direction> {
        self.initial_direction
    }
    fn kind(&self) -> TurnEventKind {
        self.kind
    }
    fn unit_id(&self) -> String {
        self.unit_id.to_string()
    }
    fn path(&self) -> Vec<Coordinate> {
        self.path.clone()
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct UnitDeparture {
    pub unit_id: UnitId,
    pub direction: Direction,
}

#[graphql_object]
impl UnitDeparture {
    fn unit_id(&self) -> String {
        self.unit_id.to_string()
    }
    fn direction(&self) -> Direction {
        self.direction
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct MovementCollision {
    pub first_unit_id: UnitId,
    pub second_unit_id: UnitId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub first_approach: Option<Direction>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub second_approach: Option<Direction>,
}

impl MovementCollision {
    pub fn between(first: UnitId, second: UnitId) -> Self {
        Self {
            first_unit_id: first.min(second),
            second_unit_id: first.max(second),
            first_approach: None,
            second_approach: None,
        }
    }
}

#[graphql_object]
impl MovementCollision {
    fn first_unit_id(&self) -> String {
        self.first_unit_id.to_string()
    }

    fn second_unit_id(&self) -> String {
        self.second_unit_id.to_string()
    }

    fn first_approach(&self) -> Option<Direction> {
        self.first_approach
    }

    fn second_approach(&self) -> Option<Direction> {
        self.second_approach
    }
}

#[derive(Clone, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct TurnFrame {
    /// Losses emitted at this step, never repeated in the following pause.
    #[serde(default)]
    pub losses: Vec<UnitLoss>,
    /// Successful demolitions; hidden building tiles are removed during projection.
    #[serde(default)]
    pub sabotages: Vec<Coordinate>,
    /// Observed exits toward fog; never contains a hidden destination or route.
    pub departures: Vec<UnitDeparture>,
    /// Opposing pairs involved in blocked movement at this arrival.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub collisions: Vec<MovementCollision>,
    pub indirect_impacts: Vec<IndirectImpact>,
    pub shots: Vec<Shot>,
    #[serde(rename = "depots")]
    pub buildings: Vec<Building>,
    pub supply_crates: Vec<GroundSupplyCrate>,
    /// Time from the preceding frame in milliseconds.
    pub duration_ms: i32,
    pub units: Vec<Unit>,
    pub visible_tiles: Vec<Coordinate>,
}

/// The player's opening balance and projected cash income before purchases.
#[derive(Clone, Debug, GraphQLObject)]
pub struct OpeningResources {
    pub purse: i32,
    pub cash_income_estimate: Option<i32>,
}

/// The visibility projection exposes only the viewer's report.
#[derive(Clone, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct TurnReport {
    pub player_number: PlayerNumber,
    pub units_lost: i32,
    pub enemy_units_destroyed: i32,
    /// Actual HP removed by the viewer's projected shots, capped at remaining health.
    pub damage_inflicted: i32,
    pub supplies_consumed: i32,
    /// Cash credited at settlement. Older reports omit it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub income_earned: Option<i32>,
    /// Live playback only. Archives already contain the preceding board.
    #[serde(skip)]
    pub opening_resources: Option<OpeningResources>,
    /// Remember successful factory drops without revealing subsequent stock in fog.
    #[graphql(ignore)]
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) deployed_crates: Vec<GroundSupplyCrate>,
}

impl TurnReport {
    fn start(scenario: &Scenario, player_number: PlayerNumber) -> Self {
        Self {
            player_number,
            units_lost: 0,
            enemy_units_destroyed: 0,
            damage_inflicted: 0,
            supplies_consumed: 0,
            deployed_crates: Vec::new(),
            income_earned: None,
            opening_resources: Some(OpeningResources {
                purse: scenario.purse(player_number).dollars(),
                cash_income_estimate: scenario.cash_income(player_number).map(Income::dollars),
            }),
        }
    }

    /// Capture movement/readiness/firing costs before sources refill units.
    /// Corpses retain supplies here; discarded stock is not consumption.
    fn record_supply_consumption(&mut self, initial_units: &[Unit], units: &[Unit]) {
        self.supplies_consumed = initial_units
            .iter()
            .filter(|unit| unit.player_number() == self.player_number)
            .filter_map(|initial| {
                units
                    .iter()
                    .find(|unit| unit.unit_id() == initial.unit_id())
                    .map(|unit| initial.supplies().current() - unit.supplies().current())
            })
            .sum();
    }

    fn finish(&mut self, settlement: &ResourceSettlement) {
        // The pre-cleanup snapshot includes combat casualties and late factory pickups.
        self.units_lost = settlement
            .units
            .iter()
            .filter(|unit| unit.player_number() == self.player_number && !unit.is_alive())
            .count() as i32;
        self.supplies_consumed += settlement
            .upkeep
            .iter()
            .filter(|consumption| consumption.player_number == self.player_number)
            .map(|consumption| consumption.amount)
            .sum::<i32>();
    }
}

#[derive(Clone, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct TurnResolution {
    pub reports: Vec<TurnReport>,
    pub turn_number: i32,
    pub events: Vec<TurnEvent>,
    /// Viewer-specific frames are populated when visibility projects the resolution.
    pub frames: Vec<TurnFrame>,
}

/// Terminal result; resignation carries the victorious opponent, just like victory.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum GameOutcome {
    Victory(PlayerNumber),
    Resignation(PlayerNumber),
    /// No winner means both clocks expired at the same deadline.
    Inactivity(Option<PlayerNumber>),
    Draw,
}

impl GameOutcome {
    fn from_scenario(scenario: &Scenario) -> Option<Self> {
        match PlayerNumber::ALL.map(|player| scenario.can_field_combat_units(player)) {
            [true, true] => None,
            [true, false] => Some(Self::Victory(PlayerNumber::Player1)),
            [false, true] => Some(Self::Victory(PlayerNumber::Player2)),
            [false, false] => Some(Self::Draw),
        }
    }
}

#[graphql_object]
impl GameOutcome {
    pub fn inactive(&self) -> bool {
        match self {
            Self::Inactivity(_) => true,
            Self::Victory(_) | Self::Resignation(_) | Self::Draw => false,
        }
    }

    fn resigned(&self) -> bool {
        match self {
            Self::Resignation(_) => true,
            Self::Victory(_) | Self::Inactivity(_) | Self::Draw => false,
        }
    }

    /// The victorious player, or null when the game ended in a draw.
    fn winner(&self) -> Option<PlayerNumber> {
        match self {
            Self::Victory(player) | Self::Resignation(player) => Some(*player),
            Self::Inactivity(winner) => *winner,
            Self::Draw => None,
        }
    }
}

/// Recoverable failures in an accepted plan. Only committed live turns publish these.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum ResolutionIssue {
    DeploymentUnavailable(UnitId),
    PassengerUnavailable(UnitId),
}

#[derive(Clone)]
pub struct Turns {
    pub number: i32,
    pub outcome: Option<GameOutcome>,
    pub(crate) plans: [Option<AcceptedTurnPlan>; 2],
    pub last_resolution: Option<TurnResolution>,
    pub(crate) collision_seed: u64,
    crate_delivery: CrateDelivery,
    ground_freight_changes: [Vec<GroundFreightChange>; 2],
}

#[derive(Clone, Default)]
pub(crate) struct AcceptedTurnPlan {
    pub(crate) unit_orders: Vec<UnitOrder>,
    pub(crate) factory_orders: FactoryOrders,
}

impl AcceptedTurnPlan {
    pub(crate) fn validate(
        scenario: &Scenario,
        player: PlayerNumber,
        inputs: Vec<UnitOrderInput>,
        factory_inputs: FactoryOrdersInput,
    ) -> Result<Self, &'static str> {
        // Freeze visibility before projecting any of the player's planned spawns.
        let observation = observe(scenario, player);
        let mut factory =
            FactoryPlanDraft::prepare(scenario, &observation, player, &inputs, factory_inputs)?;
        let unit_count = inputs.len();
        let mut orders = validate_orders(scenario, &observation, player, inputs, &mut factory)?;
        // Validation appends each deployment order after the battlefield orders.
        let factory_orders = factory.accept(orders.split_off(unit_count), &mut orders)?;
        Ok(Self {
            unit_orders: orders,
            factory_orders,
        })
    }
}

#[cfg(test)]
impl Default for Turns {
    fn default() -> Self {
        Self::new(1, 0)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct PlannedLoad {
    pub truck: UnitId,
    pub passenger: UnitId,
}

/// Boarding intent is determined by final destinations, independently of submission order.
/// Capacity is checked for the whole group during validation, before any unloading.
pub(crate) fn planned_loads(scenario: &Scenario, orders: &[UnitOrder]) -> Vec<PlannedLoad> {
    let mut loads = Vec::new();
    for truck_order in orders {
        if !truck_order.permits_boarding() {
            continue;
        }
        let Some(truck) = scenario.units.iter().find(|unit| {
            unit.unit_id() == truck_order.unit_id
                && unit.kind() == UnitKind::Truck
                && unit.carrier_id().is_none()
        }) else {
            continue;
        };
        for passenger_order in orders {
            if !passenger_order.permits_boarding()
                || truck_order.path().last() != passenger_order.path().last()
                || (truck_order.path().len() == 1 && passenger_order.path().len() == 1)
            {
                continue;
            }
            if let Some(passenger) = scenario
                .units
                .iter()
                .find(|unit| unit.unit_id() == passenger_order.unit_id)
                && let Some((truck, passenger)) = scenario.loading_pair(truck, passenger)
            {
                loads.push(PlannedLoad { truck, passenger });
            }
        }
    }
    loads
}

/// Infantry orders starting at a truck-planned exit run only after dismounting.
fn dismount_orders(scenario: &Scenario, orders: &[UnitOrder]) -> Vec<UnitOrder> {
    orders
        .iter()
        .filter(|order| {
            scenario.units.iter().any(|unit| {
                unit.unit_id() == order.unit_id
                    && unit.kind() == UnitKind::Infantry
                    && unit.carrier_id().is_some_and(|carrier| {
                        orders.iter().any(|truck| {
                            truck.unit_id == carrier
                                && truck.unloads().iter().any(|exit| {
                                    exit.unit_id == order.unit_id
                                        && order.path().first() == Some(&exit.destination)
                                })
                        })
                    })
            })
        })
        .cloned()
        .collect()
}

pub fn validate(
    scenario: &Scenario,
    player_number: PlayerNumber,
    inputs: Vec<UnitOrderInput>,
) -> Result<Vec<UnitOrder>, &'static str> {
    let observation = observe(scenario, player_number);
    validate_orders(
        scenario,
        &observation,
        player_number,
        inputs,
        &mut FactoryPlanDraft::default(),
    )
}

fn observe(scenario: &Scenario, player: PlayerNumber) -> Scenario {
    let visible = visibility::visible_tiles(scenario, player);
    // Occupancy may reject a draft only when it is known to its owner. Resolution
    // still checks the complete board, including concealed enemies at exits.
    visibility::observed_scenario(scenario, player, &visible)
}

fn validate_orders(
    scenario: &Scenario,
    planning_scenario: &Scenario,
    player_number: PlayerNumber,
    mut inputs: Vec<UnitOrderInput>,
    factory: &mut FactoryPlanDraft,
) -> Result<Vec<UnitOrder>, &'static str> {
    let deployments = &factory.deployments;
    let own_count = scenario
        .units
        .iter()
        .filter(|unit| unit.player_number() == player_number)
        .count();
    let supplied_count = inputs
        .iter()
        .filter(|order| {
            !UnitId::parse(&order.unit_id)
                .is_some_and(|id| deployments.iter().any(|spawn| spawn.carries(id)))
        })
        .count();
    let projected = factory.project(scenario);
    let scenario = projected.as_ref().unwrap_or(scenario);
    inputs.extend(
        deployments
            .iter()
            .map(|deployment| deployment.input.clone()),
    );
    let spawns: BTreeMap<_, _> = deployments
        .iter()
        .map(|deployment| (deployment.unit.unit_id(), deployment))
        .collect();
    // Read dependencies before validating individual orders so submission order
    // cannot decide whether an infantry order starts aboard or at its exit.
    let mut infantry_exits = BTreeMap::new();
    for truck in &inputs {
        let carrier = UnitId::parse(&truck.unit_id).ok_or("invalid unit id.")?;
        for exit in truck.unloads.iter().flatten() {
            let id = UnitId::parse(&exit.unit_id).ok_or("invalid passenger id.")?;
            // Include a truck's own preloads, but exclude direct deployments
            // onto parked trucks and passengers boarding during movement.
            let aboard = if spawns.get(&carrier).is_some_and(|spawn| spawn.carries(id)) {
                scenario
            } else {
                planning_scenario
            };
            let passenger = aboard
                .units
                .iter()
                .find(|unit| {
                    unit.unit_id() == id
                        && unit.player_number() == player_number
                        && unit.carrier_id() == Some(carrier)
                })
                .ok_or("only passengers aboard this truck can be unloaded.")?;
            if passenger.kind() == UnitKind::Infantry
                && infantry_exits
                    .insert(id, exit.destination_coordinate()?)
                    .is_some()
            {
                return Err("each passenger may only be unloaded once.");
            }
        }
    }
    if supplied_count != own_count {
        return Err("set a move or hold order for every unit before submitting.");
    }
    // Inspect intended departures independently of submission order. Every path
    // still goes through full validation before any orders are locked.
    let departing: BTreeSet<_> = inputs
        .iter()
        .filter(|input| input.path.len() > 1)
        .filter_map(|input| UnitId::parse(&input.unit_id))
        .collect();
    let mut destination_scenario = planning_scenario.clone();
    destination_scenario.units.retain(|unit| {
        unit.player_number() != player_number || !departing.contains(&unit.unit_id())
    });
    let mut unit_ids = BTreeSet::new();
    let mut orders = Vec::new();
    for input in inputs {
        let unit_id = UnitId::parse(&input.unit_id).ok_or("invalid unit id.")?;
        let unit = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == unit_id && unit.player_number() == player_number)
            .ok_or("you can only submit orders for your own units.")?;
        let mut dismounted = unit.clone();
        let starts_at_exit = infantry_exits.get(&unit_id).filter(|exit| {
            input
                .path
                .first()
                .is_some_and(|start| start.x == exit.x() && start.y == exit.y())
        });
        if unit.carrier_id().is_some_and(|id| spawns.contains_key(&id)) && starts_at_exit.is_none()
        {
            return Err("a preloaded infantry order must start at its unload square.");
        }
        let unit = if let Some(exit) = starts_at_exit {
            dismounted.follow_terrain_path(&scenario.map, &[*exit, *exit], 0);
            &dismounted
        } else {
            unit
        };
        if !unit_ids.insert(unit_id) {
            return Err("each unit must have exactly one order.");
        }
        let rule = movement::rules()
            .into_iter()
            .find(|rule| rule.kind == unit.kind())
            .ok_or("the unit has no movement rule.")?;
        if input.path.is_empty() || input.path.len() > (rule.budget + 1) as usize {
            return Err("invalid movement path length.");
        }
        let path: Vec<_> = input
            .path
            .into_iter()
            .map(|position| {
                let x = u16::try_from(position.x).map_err(|_| "movement is outside the map.")?;
                let y = u16::try_from(position.y).map_err(|_| "movement is outside the map.")?;
                let coordinate = Coordinate::new(x, y);
                scenario
                    .map
                    .tile_at(coordinate)
                    .ok_or("movement is outside the map.")?;
                Ok(coordinate)
            })
            .collect::<Result<_, &str>>()?;
        let start = spawns
            .get(&unit_id)
            .and_then(|deployment| deployment.legacy_origin)
            .or_else(|| unit.board_position())
            .or_else(|| scenario.physical_position(unit));
        if Some(path[0]) != start {
            return Err("movement must start at the unit's current position.");
        }
        let sabotage = input.sabotage == Some(true);
        if sabotage {
            let position = unit
                .board_position()
                .ok_or("sabotage requires a unit already on a building.")?;
            if !unit.kind().can_sabotage() || starts_at_exit.is_some() {
                return Err("only infantry and tanks already on the map can sabotage.");
            }
            if !planning_scenario
                .buildings
                .iter()
                .any(|building| building.position == position && !building.is_destroyed())
            {
                return Err("sabotage requires an intact building beneath the unit.");
            }
            if path.len() != 1
                || input.direction.is_some()
                || input.ambush == Some(true)
                || input.stand_ground == Some(true)
                || input.attack_move == Some(true)
                || input.dig_in == Some(true)
                || input.indirect_fire.is_some()
                || !input.unloads.as_ref().is_none_or(Vec::is_empty)
                || input.load_crates.is_some_and(|count| count != 0)
                || input.pickup_ground_freight.is_some()
                || input.factory_cargo.is_some()
                || !input.crate_unloads.as_ref().is_none_or(Vec::is_empty)
            {
                return Err("sabotage takes the whole turn without other actions.");
            }
            if unit.supplies().current() < unit.supplies().upkeep_per_turn() {
                return Err("not enough supplies for sabotage upkeep.");
            }
        }
        let dig_in = input.dig_in == Some(true);
        if dig_in {
            if unit.kind() != UnitKind::Infantry
                || unit.carrier_id().is_some()
                || starts_at_exit.is_some()
            {
                return Err("only infantry already on the map can dig in.");
            }
            if unit.entrenchment() == Entrenchment::Entrenched {
                return Err("this infantry is already entrenched.");
            }
            if unit.board_position().is_some_and(|position| {
                scenario.map.tile_at(position).is_some_and(Terrain::is_road)
            }) {
                return Err("infantry cannot dig in on roads.");
            }
            if unit.board_position().is_some_and(|position| {
                scenario
                    .buildings
                    .iter()
                    .any(|building| building.position == position)
            }) {
                return Err("infantry cannot dig in on buildings.");
            }
            if path.len() != 1
                || input.direction.is_some()
                || input.ambush == Some(true)
                || input.stand_ground == Some(true)
                || input.attack_move == Some(true)
                || input.indirect_fire.is_some()
                || !input.unloads.as_ref().is_none_or(Vec::is_empty)
                || input.load_crates.is_some_and(|count| count != 0)
                || !input.crate_unloads.as_ref().is_none_or(Vec::is_empty)
            {
                return Err("digging in takes the whole turn without other actions.");
            }
            if unit.supplies().current()
                < unit.supplies().upkeep_per_turn() + combat::rules(unit.kind()).dig_in_cost
            {
                return Err("not enough supplies to dig in.");
            }
        }
        let indirect_fire = if let Some(target) = input.indirect_fire {
            if unit.kind() != UnitKind::FieldGun || unit.carrier_id().is_some() {
                return Err("only on-map field guns can fire indirectly.");
            }
            if path.len() != 1
                || input.direction.is_some()
                || input.ambush == Some(true)
                || input.stand_ground == Some(true)
                || input.attack_move == Some(true)
                || !input.unloads.as_ref().is_none_or(Vec::is_empty)
                || input.load_crates.is_some_and(|count| count != 0)
                || !input.crate_unloads.as_ref().is_none_or(Vec::is_empty)
            {
                return Err("indirect fire must be an in-place order without other actions.");
            }
            let x = u16::try_from(target.x).map_err(|_| "target is outside the map.")?;
            let y = u16::try_from(target.y).map_err(|_| "target is outside the map.")?;
            let target = Coordinate::new(x, y);
            if scenario.map.tile_at(target).is_none() {
                return Err("target is outside the map.");
            }
            if !combat::within_indirect_range(
                path[0],
                target,
                combat::rules(unit.kind()).indirect_range,
            ) {
                return Err("target is outside indirect fire range.");
            }
            if !combat::can_afford_indirect_fire(unit) {
                return Err("not enough supplies for indirect fire.");
            }
            Some(target)
        } else {
            None
        };
        let stand_ground = input.stand_ground == Some(true);
        if stand_ground {
            if unit.direction().is_none() || unit.carrier_id().is_some() {
                return Err("only on-map combat units can stand ground.");
            }
            if input.direction.is_none() {
                return Err("stand ground requires a facing direction.");
            }
            if path.len() != 1
                || input.ambush == Some(true)
                || input.attack_move == Some(true)
                || !input.unloads.as_ref().is_none_or(Vec::is_empty)
            {
                return Err("stand ground must be an in-place order without other actions.");
            }
            let required =
                unit.supplies().upkeep_per_turn() + combat::rules(unit.kind()).readiness_cost;
            if unit.supplies().current() < required {
                return Err("not enough supplies to stand ground.");
            }
        }
        let attack_move = input.attack_move == Some(true);
        if attack_move {
            let combat_mover = match unit.kind() {
                UnitKind::Infantry | UnitKind::Tank => true,
                UnitKind::FieldGun | UnitKind::Truck => false,
            };
            if !combat_mover || unit.carrier_id().is_some() {
                return Err("only on-map infantry and tanks can attack move.");
            }
            if path.len() == 1 && input.direction.is_none() {
                return Err("an attack move in place requires a facing direction.");
            }
            if input.ambush == Some(true) || !input.unloads.as_ref().is_none_or(Vec::is_empty) {
                return Err("attack move cannot include ambush or unloading.");
            }
            let required = unit.supplies().upkeep_per_turn()
                + unit.supplies().movement_cost(&scenario.map, &path)
                + combat::rules(unit.kind()).readiness_cost
                + combat::rules(unit.kind()).shot_cost;
            if unit.supplies().current() < required {
                return Err("not enough supplies to attack move.");
            }
        }
        let ambush = input.ambush == Some(true);
        if ambush {
            if starts_at_exit.is_some() {
                return Err("passengers cannot ambush on the turn they unload.");
            }
            if input.direction.is_none() {
                return Err("ambush requires a facing direction.");
            }
            let required =
                unit.supplies().upkeep_per_turn() + combat::rules(unit.kind()).readiness_cost;
            if unit.supplies().current() < required {
                return Err("not enough supplies to maintain ambush readiness.");
            }
        }
        if input.direction.is_some() && !attack_move && !stand_ground {
            if !ambush {
                return Err("a facing direction requires an ambush order.");
            }
            if unit.direction().is_none() || unit.carrier_id().is_some() {
                return Err("only units on the map with a facing can ambush.");
            }
            if path.len() != 1 || !input.unloads.as_ref().is_none_or(Vec::is_empty) {
                return Err("ambush requires an in-place order without unloading.");
            }
        }
        let mut visited = BTreeSet::from([path[0]]);
        let mut cost = 0;
        for step in path.windows(2) {
            let adjacent =
                (step[0].x() - step[1].x()).abs() + (step[0].y() - step[1].y()).abs() == 1;
            if !adjacent || !visited.insert(step[1]) {
                return Err("movement must follow a path of distinct adjacent squares.");
            }
            let terrain = scenario
                .map
                .tile_at(step[1])
                .ok_or("movement is outside the map.")?;
            cost += rule
                .entry_cost(terrain)
                .ok_or("this terrain cannot be crossed.")?;
        }
        if cost > rule.budget {
            return Err("movement exceeds the unit's budget.");
        }
        let fuel_path = if spawns
            .get(&unit_id)
            .is_some_and(|deployment| deployment.legacy_origin.is_some())
        {
            // Older clients include the step onto the deployment square as placement.
            &path[1..]
        } else {
            &path
        };
        if let Some(fuel) = unit.fuel()
            && unit.fuel_movement_cost(
                &scenario.map,
                fuel_path,
                scenario.passenger_count(unit.unit_id()),
            ) > fuel.current
        {
            return Err("movement exceeds the unit's available fuel.");
        }
        if !unit.supplies().can_afford_movement(&scenario.map, &path) {
            return Err("movement exceeds supplies available after upkeep.");
        }
        let destination = *path
            .last()
            .ok_or("movement requires a starting position.")?;
        if unit.carrier_id().is_some() {
            if path.len() > 2 {
                return Err("unloading must end on an adjacent square.");
            }
            if path.len() > 1
                && planning_scenario.units.iter().any(|other| {
                    other.carrier_id().is_none()
                        && other.board_position() == Some(destination)
                        && (other.player_number() != player_number
                            || !departing.contains(&other.unit_id()))
                })
            {
                return Err("unloading requires an empty square.");
            }
        }
        let mut unloads: Vec<UnloadOrder> = Vec::new();
        for unload in input.unloads.unwrap_or_default() {
            let passenger_id = UnitId::parse(&unload.unit_id).ok_or("invalid passenger id.")?;
            if unloads.iter().any(|other| other.unit_id == passenger_id) {
                return Err("each passenger may only be unloaded once.");
            }
            let passenger = scenario
                .units
                .iter()
                .find(|passenger| {
                    passenger.unit_id() == passenger_id
                        && passenger.player_number() == player_number
                        && passenger.carrier_id() == Some(unit_id)
                })
                .ok_or("only passengers aboard this truck can be unloaded.")?;
            let exit = unload.destination_coordinate()?;
            if (exit.x() - destination.x()).abs() + (exit.y() - destination.y()).abs() != 1 {
                return Err("unloading must end beside the truck's destination.");
            }
            if !legal_unload(&destination_scenario, passenger, exit, Some(unit_id)) {
                return Err("unloading requires an empty affordable adjacent square.");
            }
            unloads.push(UnloadOrder {
                unit_id: passenger_id,
                destination: exit,
            });
        }
        let load_crates = usize::try_from(input.load_crates.unwrap_or_default())
            .map_err(|_| "crate count cannot be negative.")?;
        let crate_inputs = input.crate_unloads.unwrap_or_default();
        let supply_action = load_crates > 0
            || !crate_inputs.is_empty()
            || input.pickup_ground_freight.is_some()
            || input.factory_cargo.is_some();
        if supply_action
            && (unit.kind() != UnitKind::Truck
                || unit.carrier_id().is_some()
                || input.direction.is_some()
                || attack_move
                || ambush
                || stand_ground)
        {
            return Err("only on-map trucks can handle freight.");
        }
        let occupied_after_dismounts = if supply_action {
            supplies::occupied_berths(scenario, unit) - unloads.len()
        } else {
            0
        };
        if let Some(kind) = input.pickup_ground_freight {
            if !crate_inputs.is_empty() {
                return Err("ground pickup cannot combine with freight unloading.");
            }
            if occupied_after_dismounts >= unit.cargo_capacity() as usize {
                return Err("the truck has no room for ground freight.");
            }
            if !planning_scenario
                .supply_crates
                .iter()
                .any(|freight| freight.position == destination && freight.stock.kind == kind)
            {
                return Err("ground pickup requires matching visible freight at the destination.");
            }
        }
        let mut crate_unloads: Vec<CrateUnload> = Vec::new();
        for unload in crate_inputs {
            let cargo_index =
                usize::try_from(unload.cargo_index).map_err(|_| "invalid crate slot.")?;
            // A separate crate placement or exit pickup is not a preload.
            let carried = match spawns.get(&unit_id) {
                Some(spawn) => spawn.preloaded_freight(),
                None => planning_scenario
                    .units
                    .iter()
                    .find(|original| original.unit_id() == unit_id)
                    .map_or(0, |original| original.supply_cargo.len()),
            };
            if cargo_index >= carried
                || crate_unloads
                    .iter()
                    .any(|other| other.cargo_index == cargo_index)
            {
                return Err("choose each carried crate at most once.");
            }
            let x = u16::try_from(unload.destination.x)
                .map_err(|_| "crate unloading is outside the map.")?;
            let y = u16::try_from(unload.destination.y)
                .map_err(|_| "crate unloading is outside the map.")?;
            let exit = Coordinate::new(x, y);
            if !supplies::legal_crate_exit(&destination_scenario, player_number, destination, exit)
                || !factory.reservations.crate_exits.insert(exit)
            {
                return Err(
                    "crates require distinct squares beside the truck destination without enemies or crates.",
                );
            }
            crate_unloads.push(CrateUnload {
                cargo_index,
                destination: exit,
            });
        }
        let reserved = occupied_after_dismounts - crate_unloads.len()
            + usize::from(input.pickup_ground_freight.is_some());
        let building_room = (unit.cargo_capacity() as usize).saturating_sub(reserved);
        if load_crates > building_room {
            return Err("the truck has no room for these crates.");
        }
        let refinery_balance = if load_crates > 0 {
            supplies::refinery_fuel_at(planning_scenario, destination, player_number)
        } else {
            None
        };
        if input.refinery_fuel.is_some() && refinery_balance.is_none() {
            return Err("reserving fuel requires loading drums at a friendly refinery.");
        }
        let building = if let Some(input_cargo) = input.factory_cargo {
            if load_crates > 0 || spawns.contains_key(&unit_id) {
                return Err(
                    "factory pickup requires an existing truck and cannot combine with depot loading.",
                );
            }
            let cargo = factory::validate_cargo(
                scenario,
                player_number,
                destination,
                building_room,
                input_cargo,
                &mut factory.reservations,
            )?;
            Some(BuildingLoad::Factory(cargo))
        } else if let Some(available) = refinery_balance {
            let fuel = supplies::drum_fuel(available, load_crates as i32, input.refinery_fuel)?;
            Some(BuildingLoad::Refinery { fuel })
        } else if load_crates > 0 {
            let nearby: Vec<_> = planning_scenario
                .buildings
                .iter()
                .filter(|depot| {
                    destination == depot.position
                        && !depot.is_destroyed()
                        && depot.kind.resource_kind().is_some()
                })
                .collect();
            let depot_kind = nearby.first().and_then(|depot| depot.kind.resource_kind());
            if !crate_unloads.is_empty()
                && (depot_kind != Some(ResourceKind::Supply)
                    || crate_unloads.iter().any(|unload| {
                        unit.supply_cargo
                            .get(unload.cargo_index)
                            .is_none_or(|cargo| cargo.kind != ResourceKind::Fuel)
                    }))
            {
                return Err("only fuel drum unloads can combine with supply depot loading.");
            }
            let unknown_stock = nearby.iter().any(|depot| !depot.stock_visible);
            let known_stock: i32 = nearby.iter().map(|depot| depot.stock.current).sum();
            let capacity = depot_kind.map(|kind| supplies::rules().cargo_capacity(kind));
            let enough_stock = capacity.is_some_and(|capacity| {
                known_stock > (load_crates.saturating_sub(1) as i32) * capacity
            });
            if depot_kind.is_none() || (!unknown_stock && !enough_stock) {
                return Err("loading cargo requires a stocked depot at the destination.");
            }
            Some(BuildingLoad::Depot(load_crates))
        } else {
            None
        };
        let supply = if let Some(kind) = input.pickup_ground_freight {
            SupplyOrder::PickUpGroundFreight {
                position: destination,
                kind,
                building,
            }
        } else if !crate_unloads.is_empty() {
            match building {
                Some(BuildingLoad::Factory(cargo)) => SupplyOrder::UnloadAndLoadFactory {
                    position: destination,
                    unloads: crate_unloads,
                    cargo,
                },
                Some(BuildingLoad::Depot(count)) => SupplyOrder::UnloadFuelAndLoadSupplies {
                    position: destination,
                    unloads: crate_unloads,
                    load_crates: count,
                },
                Some(BuildingLoad::Refinery { .. }) => {
                    return Err("refinery loading cannot combine with freight unloading.");
                }
                None => SupplyOrder::UnloadCrates(crate_unloads),
            }
        } else if let Some(source) = building {
            SupplyOrder::LoadBuilding {
                position: destination,
                source,
            }
        } else {
            SupplyOrder::None
        };
        let position = *path
            .first()
            .ok_or("an order requires a starting position.")?;
        let action = if sabotage {
            OrderAction::Sabotage(position)
        } else if dig_in {
            OrderAction::DigIn(position)
        } else if let Some(target) = indirect_fire {
            OrderAction::IndirectFire { position, target }
        } else if stand_ground {
            OrderAction::StandGround {
                position,
                direction: input
                    .direction
                    .ok_or("stand ground requires a facing direction.")?,
            }
        } else if attack_move {
            let facing = match input.direction {
                Some(direction) => {
                    if let [.., previous, destination] = path.as_slice()
                        && Direction::between(*destination, *previous) == Some(direction)
                    {
                        return Err("attack move cannot face back along its final route segment.");
                    }
                    ArrivalFacing::Face(direction)
                }
                // Older clients retain the route's final facing.
                None => ArrivalFacing::AlongRoute,
            };
            OrderAction::AttackMove {
                journey: Journey::from_path(path)?,
                facing,
            }
        } else if ambush {
            OrderAction::Ambush {
                position,
                direction: input
                    .direction
                    .ok_or("ambush requires a facing direction.")?,
            }
        } else if !unloads.is_empty() || supply_action {
            OrderAction::Transport(TransportPlan {
                journey: Journey::from_path(path)?,
                unloads,
                supply,
            })
        } else {
            match Journey::from_path(path)? {
                Journey::Stationary(position) => OrderAction::Hold(position),
                Journey::Moving(route) => OrderAction::Move(route),
            }
        };
        let order = UnitOrder { unit_id, action };
        orders.push(match spawns.get(&unit_id) {
            Some(deployment) => {
                factory::normalize_deployment_order(unit_id, deployment.destination, Some(order))?
            }
            None => order,
        });
    }
    validate_order_claims(scenario, &orders, &spawns)?;
    Ok(orders)
}

fn validate_order_claims(
    scenario: &Scenario,
    orders: &[UnitOrder],
    spawns: &BTreeMap<UnitId, &DeploymentDraft>,
) -> Result<(), &'static str> {
    let mut spawn_exits = BTreeMap::new();
    for deployment in spawns.values() {
        if let Some(carrier) = deployment.unit.carrier_id() {
            if !orders.iter().any(|order| {
                order.unit_id == carrier && order.permits_boarding() && order.path().len() == 1
            }) {
                return Err("the truck must stay parked for direct infantry deployment.");
            }
        } else {
            spawn_exits.insert(deployment.destination, deployment.unit.unit_id());
        }
    }
    let dismounts = dismount_orders(scenario, orders);
    for order in orders {
        for unload in order.unloads() {
            // Deployment supplies a hold for every passenger without an explicit order.
            if spawns
                .get(&order.unit_id)
                .is_some_and(|spawn| spawn.carries(unload.unit_id))
            {
                continue;
            }
            if !orders.iter().any(|other| {
                other.unit_id == unload.unit_id
                    && (other.path().len() == 1
                        || dismounts.iter().any(|plan| plan.unit_id == other.unit_id))
            }) {
                return Err("passengers unloading with a truck must have hold orders.");
            }
        }
    }
    let loads = planned_loads(scenario, orders);
    let mut arrivals: BTreeMap<Coordinate, Vec<UnitId>> = BTreeMap::new();
    for order in orders {
        let unit = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == order.unit_id)
            .ok_or("the order references a missing unit.")?;
        if let Some(carrier) = unit.carrier_id() {
            if dismounts.iter().any(|plan| plan.unit_id == order.unit_id) {
                continue;
            }
            if order.path().len() > 1 {
                if orders
                    .iter()
                    .any(|other| other.unit_id == carrier && other.path().len() > 1)
                {
                    return Err("the truck must hold while unloading.");
                }
            } else {
                continue;
            }
        }
        let destination = *order
            .path()
            .last()
            .ok_or("movement requires a starting position.")?;
        arrivals.entry(destination).or_default().push(order.unit_id);
    }
    // All passengers need distinct, free exits before any follow-up movement.
    let mut occupied: BTreeSet<_> = arrivals.keys().chain(spawn_exits.keys()).copied().collect();
    for unload in orders.iter().flat_map(|order| order.unloads()) {
        if !occupied.insert(unload.destination) {
            return Err("units must have different destinations.");
        }
    }
    // Replace the dismounts' origins with their final positions simultaneously.
    // Passengers without follow-up orders keep their exits.
    for origin in dismounts.iter().filter_map(|order| order.path().first()) {
        occupied.remove(origin);
    }
    for order in &dismounts {
        let destination = *order
            .path()
            .last()
            .ok_or("movement requires a starting position.")?;
        if !occupied.insert(destination) {
            return Err("units must have different destinations.");
        }
    }
    for (destination, ids) in &arrivals {
        // A departing reinforcement keeps its exit reserved. A holding
        // reinforcement may share it under the usual boarding rules below.
        if let Some(spawning) = spawn_exits.get(destination)
            && !ids.contains(spawning)
        {
            return Err("each factory deployment needs its own available exit.");
        }
        if ids.len() < 2 {
            continue;
        }
        let conflict_error = if orders
            .iter()
            .any(|order| ids.contains(&order.unit_id) && order.path().len() == 1)
        {
            "occupied squares cannot be destinations."
        } else {
            "units must have different destinations."
        };
        let truck = ids
            .iter()
            .find(|id| loads.iter().any(|load| load.truck == **id))
            .ok_or(conflict_error)?;
        if !ids.iter().all(|id| {
            id == truck
                || loads.contains(&PlannedLoad {
                    truck: *truck,
                    passenger: *id,
                })
        }) {
            return Err(conflict_error);
        }
    }
    for order in orders {
        let truck = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == order.unit_id)
            .ok_or("the order references a missing unit.")?;
        if truck.kind() != UnitKind::Truck {
            continue;
        }
        let incoming = loads
            .iter()
            .filter(|load| load.truck == order.unit_id)
            .count();
        // Direct factory passengers are already aboard the projected truck.
        // Other passengers board before unloading. Freight loads after exits.
        let occupied_before_unloading = supplies::occupied_berths(scenario, truck) + incoming;
        let occupied_after_dismounting = occupied_before_unloading - order.unloads().len();
        let occupied_after_loading = order.supply().map_or(occupied_after_dismounting, |supply| {
            supply.occupied_berths_after(occupied_after_dismounting)
        });
        if occupied_before_unloading > truck.cargo_capacity() as usize
            || occupied_after_loading > truck.cargo_capacity() as usize
        {
            return Err("the truck has no room for another unit.");
        }
    }
    Ok(())
}

/// Declaration order keeps movement and holds before transport so the first
/// event still restores a unit's origin. Sabotage attempts have their own
/// group so they do not change how the other actions interleave.
#[derive(PartialEq, Eq, PartialOrd, Ord)]
enum PlaybackGroup {
    Movement,
    Stationary,
    Load,
    Unload,
    Sabotage,
}

/// Presentation order never determines outcomes. Complete routes alternate when
/// counts match and spread proportionally when counts differ. Initiative switches
/// each turn; both viewers replay the same schedule, regardless of submission order.
fn playback_order(
    scenario: &Scenario,
    turn_number: i32,
    events: Vec<TurnEvent>,
) -> Result<Vec<TurnEvent>, &'static str> {
    let player_indices: BTreeMap<_, _> = scenario
        .units
        .iter()
        .map(|unit| (unit.unit_id(), unit.player_number().index()))
        .collect();
    let mut ordered = Vec::with_capacity(events.len());
    let mut groups = BTreeMap::<PlaybackGroup, [Vec<TurnEvent>; 2]>::new();
    for event in events {
        let player_index = *player_indices
            .get(&event.unit_id)
            .ok_or("playback references a missing unit.")?;
        let group = match event.kind {
            TurnEventKind::Move | TurnEventKind::Ambush => PlaybackGroup::Movement,
            TurnEventKind::Hold | TurnEventKind::StandGround | TurnEventKind::MovementStopped => {
                PlaybackGroup::Stationary
            }
            TurnEventKind::Load => PlaybackGroup::Load,
            TurnEventKind::Unload => PlaybackGroup::Unload,
            TurnEventKind::Sabotage => PlaybackGroup::Sabotage,
        };
        groups.entry(group).or_default()[player_index].push(event);
    }
    for mut queues in groups.into_values() {
        let counts = queues.each_ref().map(Vec::len);
        // Reverse for efficient removal while preserving stable within-player order.
        for queue in &mut queues {
            queue.sort_by_key(|event| event.unit_id);
            queue.reverse();
        }
        let mut emitted = [0usize; 2];
        let initiative = if turn_number % 2 == 1 { 0 } else { 1 };
        let mut preferred = initiative;
        while !queues.iter().all(Vec::is_empty) {
            let player_index = if queues[0].is_empty() {
                1
            } else if queues[1].is_empty() {
                0
            } else if emitted == [0, 0] {
                initiative
            } else {
                // Compare the next normalized midpoint without floating point.
                let next = [
                    (2 * emitted[0] + 1) * counts[1],
                    (2 * emitted[1] + 1) * counts[0],
                ];
                match next[0].cmp(&next[1]) {
                    std::cmp::Ordering::Less => 0,
                    std::cmp::Ordering::Greater => 1,
                    std::cmp::Ordering::Equal => preferred,
                }
            };
            if let Some(event) = queues[player_index].pop() {
                ordered.push(event);
                emitted[player_index] += 1;
                preferred = 1 - player_index;
            }
        }
    }
    Ok(ordered)
}

impl Turns {
    pub(crate) fn new(number: i32, collision_seed: u64) -> Self {
        Self {
            number,
            outcome: None,
            plans: [None, None],
            last_resolution: None,
            collision_seed,
            crate_delivery: CrateDelivery::Immediate,
            ground_freight_changes: [Vec::new(), Vec::new()],
        }
    }

    /// Only archive verification needs the historical two-turn crate queue.
    pub(crate) fn with_legacy_crate_production(mut self) -> Self {
        self.crate_delivery = CrateDelivery::LegacyProduction;
        self
    }

    pub(crate) fn accepted_plan(&self, player: PlayerNumber) -> Option<&AcceptedTurnPlan> {
        self.plans[player.index()].as_ref()
    }

    pub(crate) fn ground_freight_changes(
        &self,
        turn_number: i32,
        player: PlayerNumber,
    ) -> &[GroundFreightChange] {
        if self
            .last_resolution
            .as_ref()
            .is_some_and(|resolution| resolution.turn_number == turn_number)
        {
            &self.ground_freight_changes[player.index()]
        } else {
            &[]
        }
    }

    pub fn end_by_inactivity(&mut self, winner: Option<PlayerNumber>) {
        if self.outcome.is_none() {
            self.outcome = Some(GameOutcome::Inactivity(winner));
            self.plans = [None, None];
        }
    }

    /// Resignation ends the game without resolving pending orders or changing the board.
    pub fn resign(&mut self, player: PlayerNumber) {
        if self.outcome.is_some() {
            return;
        }
        self.outcome = Some(GameOutcome::Resignation(player.opponent()));
        self.plans = [None, None];
    }

    pub(crate) fn submit(
        &mut self,
        scenario: &mut Scenario,
        player_number: PlayerNumber,
        number: i32,
        inputs: Vec<UnitOrderInput>,
    ) -> Result<Vec<ResolutionIssue>, &'static str> {
        self.submit_with_factories(
            scenario,
            player_number,
            number,
            inputs,
            FactoryOrdersInput::default(),
        )
    }

    pub(crate) fn submit_with_factories(
        &mut self,
        scenario: &mut Scenario,
        player_number: PlayerNumber,
        number: i32,
        inputs: Vec<UnitOrderInput>,
        factory_inputs: FactoryOrdersInput,
    ) -> Result<Vec<ResolutionIssue>, &'static str> {
        let mut next_turns = self.clone();
        let mut next_scenario = scenario.clone();
        let issues = next_turns.submit_pending(
            &mut next_scenario,
            player_number,
            number,
            inputs,
            factory_inputs,
        )?;
        *self = next_turns;
        *scenario = next_scenario;
        Ok(issues)
    }

    fn submit_pending(
        &mut self,
        scenario: &mut Scenario,
        player_number: PlayerNumber,
        number: i32,
        inputs: Vec<UnitOrderInput>,
        factory_inputs: FactoryOrdersInput,
    ) -> Result<Vec<ResolutionIssue>, &'static str> {
        if self.outcome.is_some() {
            return Err("the game has ended.");
        }
        if number != self.number {
            return Err("the turn has changed. refresh before submitting.");
        }
        let index = player_number.index();
        // A retry after a lost response cannot alter or duplicate locked orders.
        if self.plans[index].is_some() {
            return Ok(Vec::new());
        }
        self.plans[index] = Some(AcceptedTurnPlan::validate(
            scenario,
            player_number,
            inputs,
            factory_inputs,
        )?);
        let mut issues = Vec::new();
        if let [Some(first), Some(second)] = &mut self.plans {
            let plans = [std::mem::take(first), std::mem::take(second)];
            self.plans = [None, None];
            let mut reports = PlayerNumber::ALL.map(|player| TurnReport::start(scenario, player));
            let mut orders = Vec::new();
            let mut factory_orders = Vec::new();
            for (player, plan) in PlayerNumber::ALL.into_iter().zip(plans) {
                plan.factory_orders
                    .apply_purchases(scenario, player, self.crate_delivery)?;
                orders.extend(plan.unit_orders);
                factory_orders.push(plan.factory_orders);
            }
            let reinforcements = factory::deploy(scenario, &mut factory_orders, &mut issues);
            orders.extend(reinforcements.orders);
            factory::deploy_crates(scenario, &factory_orders, &mut reports);
            // Stable unit order, independent of which player's request arrives first.
            orders.sort_by_key(|order| order.unit_id);
            let initial_units = scenario.units.clone();
            let dismounts = dismount_orders(scenario, &orders);
            let opening = OpeningUnits {
                deployed: reinforcements.ids,
                awaiting_unload: dismounts.iter().map(|order| order.unit_id).collect(),
            };
            let movement = movement_resolution::resolve_transport(
                scenario,
                &orders,
                self.number,
                self.collision_seed,
                &opening,
            )
            .map_err(|error| error.message())?;
            let conflicts = &movement.stopped;
            let mut position_reveals = movement.contact_reveals;
            let mut frames = movement.frames;
            let mut combat = movement.combat;
            let mut combat_stopped = BTreeSet::new();
            let mut events = Vec::new();
            let loads = planned_loads(scenario, &orders);
            // Capture event origins and facing before adopting the resolved board.
            for order in &orders {
                let unit = scenario
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == order.unit_id)
                    .ok_or("the order references a missing unit.")?;
                let conflict = conflicts.contains(&order.unit_id);
                let waiting = opening.awaiting_unload.contains(&order.unit_id);
                let kind = if waiting {
                    TurnEventKind::Hold
                } else if conflict {
                    TurnEventKind::MovementStopped
                } else if order.kind() == UnitOrderKind::Sabotage {
                    TurnEventKind::Sabotage
                } else if order.kind() == UnitOrderKind::StandGround {
                    TurnEventKind::StandGround
                } else if order.kind() == UnitOrderKind::Ambush {
                    TurnEventKind::Ambush
                } else if order.path().len() == 1 {
                    TurnEventKind::Hold
                } else if unit.carrier_id().is_some() {
                    TurnEventKind::Unload
                } else {
                    TurnEventKind::Move
                };
                let path = movement
                    .paths
                    .get(&order.unit_id)
                    .ok_or("the unit has no resolved movement path.")?
                    .clone();
                events.push(TurnEvent {
                    rotation_direction: if waiting { None } else { order.direction() },
                    initial_direction: unit.direction(),
                    initial_sprite_facing: unit.sprite_facing(),
                    initial_carrier: unit.carrier_id(),
                    carrier_id: None,
                    kind,
                    unit_id: order.unit_id,
                    path,
                });
            }
            *scenario = movement.board;
            // Board at resolved rendezvous positions after all movement has completed.
            // Explicit events preserve the transport transitions for playback.
            for PlannedLoad { truck, passenger } in loads {
                let carrier = scenario.units.iter().find(|unit| unit.unit_id() == truck);
                let carrier_alive = carrier.is_some_and(Unit::is_alive);
                let carrier_position = carrier.and_then(Unit::board_position);
                let unit = scenario
                    .units
                    .iter_mut()
                    .find(|unit| unit.unit_id() == passenger)
                    .ok_or("the order references a missing unit.")?;
                let reached = orders
                    .iter()
                    .find(|order| order.unit_id == passenger)
                    .and_then(|order| order.path().last());
                if !unit.is_alive()
                    || !carrier_alive
                    || conflicts.contains(&truck)
                    || conflicts.contains(&passenger)
                    || unit.board_position() != carrier_position
                    || unit.board_position().as_ref() != reached
                {
                    continue;
                }
                events.push(TurnEvent {
                    rotation_direction: None,
                    initial_direction: unit.direction(),
                    initial_sprite_facing: unit.sprite_facing(),
                    initial_carrier: None,
                    carrier_id: Some(truck),
                    kind: TurnEventKind::Load,
                    unit_id: passenger,
                    path: vec![
                        unit.board_position()
                            .ok_or("loading requires a unit on the board.")?,
                    ],
                });
                unit.board(truck);
                frames.push(TurnFrame {
                    losses: Vec::new(),
                    sabotages: Vec::new(),
                    departures: Vec::new(),
                    collisions: Vec::new(),
                    indirect_impacts: Vec::new(),
                    buildings: scenario.buildings.clone(),
                    supply_crates: scenario.supply_crates.clone(),
                    shots: Vec::new(),
                    units: combat.frame_units(&scenario.units),
                    visible_tiles: Vec::new(),
                    duration_ms: 180,
                });
                combat.engage(scenario, &mut combat_stopped, &mut frames);
            }

            // Resolve unloading after all vehicle movement and loading. A blocked
            // truck or a passenger without a legal exit keeps its cargo aboard.
            for order in &orders {
                let truck_arrived = events.iter().any(|event| {
                    event.unit_id == order.unit_id && event.kind != TurnEventKind::MovementStopped
                });
                if !truck_arrived {
                    continue;
                }
                for unload in order.unloads() {
                    let passenger = scenario
                        .units
                        .iter()
                        .find(|unit| unit.unit_id() == unload.unit_id)
                        .ok_or("the order references a missing unit.")?;
                    let origin = scenario
                        .physical_position(passenger)
                        .ok_or("the passenger has no physical position.")?;
                    let destination = unload.destination;
                    if !passenger.is_alive()
                        || !scenario
                            .units
                            .iter()
                            .any(|unit| unit.unit_id() == order.unit_id && unit.is_alive())
                        || !legal_unload(scenario, passenger, destination, None)
                    {
                        continue;
                    }
                    let event = TurnEvent {
                        rotation_direction: None,
                        initial_direction: passenger.direction(),
                        initial_sprite_facing: passenger.sprite_facing(),
                        initial_carrier: Some(order.unit_id),
                        carrier_id: None,
                        kind: TurnEventKind::Unload,
                        unit_id: unload.unit_id,
                        path: vec![origin, destination],
                    };
                    scenario
                        .units
                        .iter_mut()
                        .find(|unit| unit.unit_id() == unload.unit_id)
                        .ok_or("the order references a missing unit.")?
                        .follow_terrain_path(&scenario.map, &event.path, 0);
                    events.push(event);
                    if let Some(order) =
                        dismounts.iter().find(|plan| plan.unit_id == unload.unit_id)
                    {
                        combat.activate(scenario, std::slice::from_ref(order));
                    }
                    frames.push(TurnFrame {
                        losses: Vec::new(),
                        sabotages: Vec::new(),
                        departures: Vec::new(),
                        collisions: Vec::new(),
                        indirect_impacts: Vec::new(),
                        buildings: scenario.buildings.clone(),
                        supply_crates: scenario.supply_crates.clone(),
                        shots: Vec::new(),
                        units: combat.frame_units(&scenario.units),
                        visible_tiles: Vec::new(),
                        duration_ms: 180,
                    });
                    combat.engage(scenario, &mut combat_stopped, &mut frames);
                }
            }

            let mut dismount_events = Vec::new();
            let active_dismounts: Vec<_> = dismounts
                .into_iter()
                .filter(|order| {
                    scenario.units.iter().any(|unit| {
                        unit.unit_id() == order.unit_id
                            && unit.is_alive()
                            && unit.board_position().as_ref() == order.path().first()
                            && !combat_stopped.contains(&unit.unit_id())
                    })
                })
                .collect();
            if !active_dismounts.is_empty() {
                // Collision rollback needs a resident path for every unit, even
                // though only the successfully dismounted infantry may travel.
                let mut action_orders = active_dismounts.clone();
                for unit in &scenario.units {
                    if !active_dismounts
                        .iter()
                        .any(|order| order.unit_id == unit.unit_id())
                    {
                        action_orders.push(UnitOrder::hold(
                            unit.unit_id(),
                            scenario
                                .physical_position(unit)
                                .ok_or("the unit has no physical position.")?,
                        ));
                    }
                }
                let action = movement_resolution::resolve_dismounts(
                    scenario,
                    &action_orders,
                    self.number,
                    self.collision_seed,
                    &combat,
                )
                .map_err(|error| error.message())?;
                for order in &active_dismounts {
                    let unit = scenario
                        .units
                        .iter()
                        .find(|unit| unit.unit_id() == order.unit_id)
                        .ok_or("the order references a missing unit.")?;
                    dismount_events.push(TurnEvent {
                        rotation_direction: order.direction(),
                        initial_direction: unit.direction(),
                        initial_sprite_facing: unit.sprite_facing(),
                        initial_carrier: None,
                        carrier_id: None,
                        kind: if action.stopped.contains(&order.unit_id) {
                            TurnEventKind::MovementStopped
                        } else if order.kind() == UnitOrderKind::Ambush {
                            TurnEventKind::Ambush
                        } else if order.kind() == UnitOrderKind::Sabotage {
                            TurnEventKind::Sabotage
                        } else if order.kind() == UnitOrderKind::StandGround {
                            TurnEventKind::StandGround
                        } else if order.path().len() > 1 {
                            TurnEventKind::Move
                        } else {
                            TurnEventKind::Hold
                        },
                        unit_id: order.unit_id,
                        path: action
                            .paths
                            .get(&order.unit_id)
                            .ok_or("the unit has no resolved movement path.")?
                            .clone(),
                    });
                }
                *scenario = action.board;
                combat = action.combat;
                position_reveals.extend(action.contact_reveals);
                frames.extend(action.frames);
            }
            combat.finish(scenario, &mut combat_stopped, &mut frames);
            // Capture spending before city raids or other sources refill supplies.
            for report in &mut reports {
                report.record_supply_consumption(&initial_units, &scenario.units);
            }
            let mut sabotages = Vec::new();
            for order in orders
                .iter()
                .filter(|order| order.kind() == UnitOrderKind::Sabotage)
            {
                let Some(unit) = scenario
                    .units
                    .iter_mut()
                    .find(|unit| unit.unit_id() == order.unit_id && unit.is_alive())
                else {
                    continue;
                };
                let Some(position) = unit.board_position() else {
                    continue;
                };
                if let Some(building) = scenario
                    .buildings
                    .iter_mut()
                    .find(|building| building.position == position && !building.is_destroyed())
                {
                    building.sabotage();
                    if building.owner == Some(unit.player_number().opponent()) {
                        unit.reveal_position();
                        position_reveals.insert(unit.unit_id());
                    }
                    if building.kind == BuildingKind::City {
                        let supplies = unit.supplies();
                        unit.receive_supplies(supplies.maximum() - supplies.current());
                    }
                    sabotages.push(position);
                }
            }
            if !sabotages.is_empty() {
                frames.push(TurnFrame {
                    losses: Vec::new(),
                    sabotages,
                    departures: Vec::new(),
                    collisions: Vec::new(),
                    indirect_impacts: Vec::new(),
                    buildings: scenario.buildings.clone(),
                    supply_crates: scenario.supply_crates.clone(),
                    shots: Vec::new(),
                    units: combat.frame_units(&scenario.units),
                    visible_tiles: Vec::new(),
                    duration_ms: 180,
                });
                let mut pause = frames.last().cloned().ok_or("missing sabotage frame")?;
                pause.sabotages.clear();
                pause.duration_ms = 1000;
                frames.push(pause);
            }
            for unit in &mut scenario.units {
                let id = unit.unit_id();
                let renewed = combat.has_firing_reveal(id) || position_reveals.contains(&id);
                unit.finish_position_reveal(renewed);
            }
            let mut events = playback_order(scenario, self.number, events)?;
            events.extend(dismount_events);
            let supply_orders: Vec<_> = orders
                .iter()
                .filter(|order| {
                    events.iter().any(|event| {
                        event.unit_id == order.unit_id
                            && event.kind != TurnEventKind::MovementStopped
                    })
                })
                .filter_map(|order| order.supply().map(|supply| (order.unit_id, supply.clone())))
                .collect();
            // Surviving diggers gain protection after indirect fire and before settlement.
            for order in orders
                .iter()
                .filter(|order| order.kind() == UnitOrderKind::DigIn)
            {
                if let Some(unit) = scenario
                    .units
                    .iter_mut()
                    .find(|unit| unit.unit_id() == order.unit_id)
                {
                    unit.dig_in();
                }
            }
            self.ground_freight_changes =
                supplies::resolve_orders(scenario, &supply_orders, self.number, &mut issues);
            // Remember the resolved fronts before replenishment and upkeep change readiness.
            let facings: BTreeMap<_, _> = scenario
                .units
                .iter()
                .filter_map(|unit| {
                    combat
                        .presentation_facing(unit)
                        .map(|facing| (unit.unit_id(), facing))
                })
                .collect();
            let with_facings = |mut units: Vec<Unit>| {
                for unit in units.iter_mut().filter(|unit| unit.is_alive()) {
                    unit.combat_facing = facings.get(&unit.unit_id()).copied();
                }
                units
            };
            scenario.produce_refinery_fuel();
            let settlement = scenario.finish_turn_resources(self.number);
            let cash_income = scenario.collect_cash_income();
            for report in &mut reports {
                report.income_earned = cash_income[report.player_number.index()];
                report.finish(&settlement);
            }
            let resource_snapshot = settlement.units;
            let deaths = resource_snapshot.len() != scenario.units.len();
            // Bombardments retain identical settlement timing for empty and unseen hits.
            let settlement_pause = deaths
                || frames
                    .iter()
                    .any(|frame| !frame.indirect_impacts.is_empty());
            if settlement_pause {
                frames.push(TurnFrame {
                    sabotages: Vec::new(),
                    departures: Vec::new(),
                    collisions: Vec::new(),
                    indirect_impacts: Vec::new(),
                    buildings: scenario.buildings.clone(),
                    supply_crates: scenario.supply_crates.clone(),
                    shots: Vec::new(),
                    units: with_facings(resource_snapshot),
                    losses: settlement.losses,
                    visible_tiles: Vec::new(),
                    duration_ms: 180,
                });
            }
            factory::finish_production(scenario);
            frames.push(TurnFrame {
                losses: Vec::new(),
                sabotages: Vec::new(),
                departures: Vec::new(),
                collisions: Vec::new(),
                indirect_impacts: Vec::new(),
                buildings: scenario.buildings.clone(),
                supply_crates: scenario.supply_crates.clone(),
                shots: Vec::new(),
                units: with_facings(scenario.units.clone()),
                visible_tiles: Vec::new(),
                duration_ms: if settlement_pause { 1400 } else { 180 },
            });
            self.last_resolution = Some(TurnResolution {
                reports: reports.into(),
                turn_number: self.number,
                events,
                frames,
            });
            self.outcome = GameOutcome::from_scenario(scenario);
            self.number += 1;
        }
        Ok(issues)
    }
}

pub(crate) fn legal_unload(
    scenario: &Scenario,
    passenger: &Unit,
    destination: Coordinate,
    moving_truck: Option<UnitId>,
) -> bool {
    if !passenger
        .supplies()
        .can_afford_movement(&scenario.map, &[destination, destination])
    {
        return false;
    }
    let Some(rule) = movement::rules()
        .into_iter()
        .find(|rule| rule.kind == passenger.kind())
    else {
        return false;
    };
    let Some(terrain) = scenario.map.tile_at(destination) else {
        return false;
    };
    let affordable = rule
        .terrain_costs
        .iter()
        .any(|entry| entry.terrain == terrain && entry.cost > 0 && entry.cost <= rule.budget);
    let occupied = scenario.units.iter().any(|unit| {
        unit.is_alive()
            && Some(unit.unit_id()) != moving_truck
            && unit.board_position() == Some(destination)
    });
    affordable && !occupied
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        combat::CombatKind,
        map::{self, Map, RoadShape},
        map_definition::MapDefinition,
        scenario::FUEL_PER_REFINERY_PER_TURN,
        test_support::{FixtureValue, TestResult},
        visibility,
    };

    #[test]
    fn game_outcome_graphql_preserves_winner_draw_and_ongoing_game() -> TestResult<()> {
        #[derive(GraphQLObject)]
        struct OutcomeQuery {
            outcome: Option<GameOutcome>,
        }

        for (outcome, expected) in [
            (None, serde_json::Value::Null),
            (
                Some(GameOutcome::Victory(PlayerNumber::Player1)),
                serde_json::json!({ "winner": "PLAYER1" }),
            ),
            (
                Some(GameOutcome::Victory(PlayerNumber::Player2)),
                serde_json::json!({ "winner": "PLAYER2" }),
            ),
            (
                Some(GameOutcome::Draw),
                serde_json::json!({ "winner": null }),
            ),
        ] {
            let schema = juniper::RootNode::new(
                OutcomeQuery { outcome },
                juniper::EmptyMutation::<()>::new(),
                juniper::EmptySubscription::<()>::new(),
            );
            let (data, errors) = juniper::execute_sync(
                "{ outcome { winner } }",
                None,
                &schema,
                &juniper::Variables::new(),
                &(),
            )?;
            assert!(errors.is_empty(), "{errors:?}");
            assert_eq!(serde_json::to_value(data)?["outcome"], expected);
        }
        Ok(())
    }

    #[test]
    fn victory_counts_each_combat_kind_and_embarked_passengers() -> TestResult<()> {
        for player in [PlayerNumber::Player1, PlayerNumber::Player2] {
            for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
                let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                scenario.units.retain(|unit| {
                    unit.player_number() != player
                        || unit.kind() == UnitKind::Truck
                        || unit.kind() == kind
                });
                assert_eq!(GameOutcome::from_scenario(&scenario), None);
                if kind != UnitKind::Tank {
                    let truck = scenario
                        .units
                        .iter()
                        .find(|unit| {
                            unit.player_number() == player && unit.kind() == UnitKind::Truck
                        })
                        .fixture()?
                        .unit_id();
                    for unit in &mut scenario.units {
                        if unit.player_number() == player && unit.kind() == kind {
                            unit.board(truck);
                        }
                    }
                    assert_eq!(GameOutcome::from_scenario(&scenario), None);
                }
                for unit in &mut scenario.units {
                    if unit.player_number() == player && unit.kind() != UnitKind::Truck {
                        unit.take_damage(16);
                    }
                }
                let winner = match player {
                    PlayerNumber::Player1 => GameOutcome::Victory(PlayerNumber::Player2),
                    PlayerNumber::Player2 => GameOutcome::Victory(PlayerNumber::Player1),
                };
                assert_eq!(GameOutcome::from_scenario(&scenario), Some(winner));
            }
        }
        Ok(())
    }

    #[test]
    fn last_passenger_keeps_stranded_army_alive_until_carrier_is_lost() -> TestResult<()> {
        for passenger_id in ["1", "12"] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.buildings.clear();
            scenario.units.retain(|unit| {
                unit.player_number() == PlayerNumber::Player2
                    || unit.id() == "4"
                    || unit.id() == passenger_id
            });
            vehicle(&mut scenario, passenger_id)?.board(UnitId::parse("4").fixture()?);
            vehicle(&mut scenario, "4")?.set_fuel_for_test(0);
            let mut turns = Turns::default();
            resolve_holds(&mut scenario, &mut turns)?;
            assert_eq!(turns.outcome, None);
            vehicle(&mut scenario, "4")?.set_supplies_for_test(4);
            for _ in 0..2 {
                resolve_holds(&mut scenario, &mut turns)?;
                assert_eq!(turns.outcome, None);
            }
            resolve_holds(&mut scenario, &mut turns)?;
            assert_eq!(
                turns.outcome,
                Some(GameOutcome::Victory(PlayerNumber::Player2))
            );
            assert!(
                scenario
                    .units
                    .iter()
                    .all(|unit| unit.player_number() == PlayerNumber::Player2)
            );
        }
        Ok(())
    }

    #[test]
    fn final_upkeep_ends_game_and_rejects_further_orders_atomically() -> TestResult<()> {
        for exhausted in [
            vec![PlayerNumber::Player1],
            vec![PlayerNumber::Player2],
            vec![PlayerNumber::Player1, PlayerNumber::Player2],
        ] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.buildings.clear();
            for unit in &mut scenario.units {
                if exhausted.contains(&unit.player_number()) && unit.kind() != UnitKind::Truck {
                    unit.set_supplies_for_test(4);
                }
            }
            let mut turns = Turns::default();
            for _ in 0..2 {
                resolve_holds(&mut scenario, &mut turns)?;
                assert_eq!(turns.outcome, None);
            }
            resolve_holds(&mut scenario, &mut turns)?;
            let expected = if exhausted.len() == 2 {
                GameOutcome::Draw
            } else if exhausted.contains(&PlayerNumber::Player1) {
                GameOutcome::Victory(PlayerNumber::Player2)
            } else {
                GameOutcome::Victory(PlayerNumber::Player1)
            };
            assert_eq!(turns.outcome, Some(expected));
            assert!(
                scenario
                    .units
                    .iter()
                    .any(|unit| unit.kind() == UnitKind::Truck)
            );
            let units = scenario.units.clone();
            assert_eq!(
                turns.submit(
                    &mut scenario,
                    PlayerNumber::Player1,
                    turns.number,
                    Vec::new()
                ),
                Err("the game has ended.")
            );
            assert_eq!(turns.number, 4);
            assert!(turns.plans.iter().all(Option::is_none));
            assert_eq!(scenario.units.len(), units.len());
            for (actual, before) in scenario.units.iter().zip(units) {
                assert_eq!(actual.unit_id(), before.unit_id());
                assert_eq!(actual.supplies(), before.supplies());
                assert_eq!(actual.hit_points(), before.hit_points());
            }
        }
        Ok(())
    }

    fn playback_fixture(scenario: &Scenario, counts: [usize; 2]) -> TestResult<Vec<TurnEvent>> {
        Ok({
            [PlayerNumber::Player1, PlayerNumber::Player2]
                .into_iter()
                .flat_map(|player_number| {
                    scenario
                        .units
                        .iter()
                        .filter(move |unit| unit.player_number() == player_number)
                        .take(counts[player_number.index()])
                })
                .map(|unit| TurnEvent {
                    unit_id: unit.unit_id(),
                    kind: TurnEventKind::Move,
                    path: vec![Coordinate::new(0, 0), Coordinate::new(1, 0)],
                    initial_direction: unit.direction(),
                    initial_sprite_facing: unit.sprite_facing(),
                    rotation_direction: None,
                    initial_carrier: None,
                    carrier_id: None,
                })
                .collect()
        })
    }

    #[test]
    fn playback_interleaves_three_moves_and_two_moves_and_switches_initiative() -> TestResult<()> {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let events = playback_fixture(&scenario, [3, 2])?;
        let ids: Vec<_> = events.iter().map(|event| event.unit_id).collect();
        let order = |turn, events| -> TestResult<Vec<UnitId>> {
            Ok(playback_order(&scenario, turn, events)?
                .into_iter()
                .map(|event| event.unit_id)
                .collect::<Vec<_>>())
        };
        assert_eq!(
            order(1, events.clone())?,
            vec![ids[0], ids[3], ids[1], ids[4], ids[2]]
        );
        assert_eq!(
            order(2, events.clone())?,
            vec![ids[3], ids[0], ids[1], ids[4], ids[2]]
        );
        let mut reversed = events.clone();
        reversed.reverse();
        assert_eq!(order(1, events)?, order(1, reversed)?);

        Ok(())
    }

    #[test]
    fn playback_spreads_unequal_forces_and_handles_empty_player_numbers() -> TestResult<()> {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        for counts in [[8, 3], [3, 8], [8, 8], [0, 3], [3, 0], [0, 0]] {
            for turn in [1, 2] {
                let events = playback_fixture(&scenario, counts)?;
                let ordered = playback_order(&scenario, turn, events.clone())?;
                assert_eq!(ordered.len(), counts.iter().sum::<usize>());
                assert_eq!(
                    ordered
                        .iter()
                        .map(|event| event.unit_id)
                        .collect::<BTreeSet<_>>(),
                    events.iter().map(|event| event.unit_id).collect()
                );
                let mut seen = [0usize; 2];
                for event in ordered {
                    let unit = scenario
                        .units
                        .iter()
                        .find(|unit| unit.unit_id() == event.unit_id)
                        .fixture()?;
                    seen[unit.player_number().index()] += 1;
                    let total = seen.iter().sum::<usize>();
                    let expected =
                        total as f64 * counts[0] as f64 / counts.iter().sum::<usize>() as f64;
                    assert!((seen[0] as f64 - expected).abs() <= 1.0);
                }
            }
        }

        Ok(())
    }

    #[test]
    fn playback_orders_every_event_kind_once_with_sabotage_after_transport() -> TestResult<()> {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let kinds = [
            TurnEventKind::Move,
            TurnEventKind::Ambush,
            TurnEventKind::Hold,
            TurnEventKind::StandGround,
            TurnEventKind::MovementStopped,
            TurnEventKind::Load,
            TurnEventKind::Unload,
            TurnEventKind::Sabotage,
        ];
        let mut events = playback_fixture(&scenario, [kinds.len(), 0])?;
        events.sort_by_key(|event| event.unit_id);
        for (event, kind) in events.iter_mut().zip(kinds) {
            event.kind = kind;
        }
        events.reverse();
        let ordered = playback_order(&scenario, 1, events)?;
        assert_eq!(
            ordered.iter().map(|event| event.kind).collect::<Vec<_>>(),
            kinds
        );
        Ok(())
    }

    #[test]
    fn playback_keeps_transport_after_all_movement() -> TestResult<()> {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut events = playback_fixture(&scenario, [2, 2])?;
        let mut load = events[0].clone();
        load.kind = TurnEventKind::Load;
        let mut unload = events[1].clone();
        unload.kind = TurnEventKind::Unload;
        events.insert(0, unload);
        events.insert(1, load);
        let ordered = playback_order(&scenario, 2, events)?;
        assert!(
            ordered[..4]
                .iter()
                .all(|event| event.kind == TurnEventKind::Move)
        );
        assert_eq!(ordered[4].kind, TurnEventKind::Load);
        assert_eq!(ordered[5].kind, TurnEventKind::Unload);

        Ok(())
    }

    fn holds(scenario: &Scenario, player_number: PlayerNumber) -> TestResult<Vec<UnitOrderInput>> {
        Ok({
            scenario
                .units
                .iter()
                .filter(|unit| unit.player_number() == player_number)
                .map(|unit| {
                    let position = scenario.physical_position(unit).fixture()?;
                    Ok(UnitOrderInput {
                        ambush: None,
                        stand_ground: None,
                        dig_in: None,
                        sabotage: None,
                        indirect_fire: None,
                        attack_move: None,
                        direction: None,
                        unit_id: unit.id(),
                        unloads: None,
                        load_crates: None,
                        refinery_fuel: None,
                        pickup_ground_freight: None,
                        factory_cargo: None,
                        crate_unloads: None,
                        path: vec![CoordinateInput {
                            x: position.x(),
                            y: position.y(),
                        }],
                    })
                })
                .collect::<TestResult<Vec<_>>>()?
        })
    }

    #[test]
    fn water_blocks_every_unit_while_beaches_accept_plain_cost_paths() -> TestResult<()> {
        for kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::Truck,
            UnitKind::FieldGun,
        ] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii(".~.").fixture()?;
            scenario.units.retain(|unit| {
                unit.player_number() == PlayerNumber::Player1 && unit.kind() == kind
            });
            scenario.units.truncate(1);
            let unit = scenario.units.first_mut().fixture()?;
            unit.move_to(Coordinate::new(0, 0));
            let id = unit.id();
            for path in [vec![(0, 0), (1, 0)], vec![(0, 0), (1, 0), (2, 0)]] {
                let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
                set_path(&mut inputs, &id, &path)?;
                assert_eq!(
                    validate(&scenario, PlayerNumber::Player1, inputs).err(),
                    Some("this terrain cannot be crossed."),
                    "{kind:?} must not enter or cross water"
                );
            }
            assert!(!legal_unload(
                &scenario,
                scenario.units.first().fixture()?,
                Coordinate::new(1, 0),
                None
            ));
            scenario.map = Map::from_ascii(".:.").fixture()?;
            let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut inputs, &id, &[(0, 0), (1, 0)])?;
            validate(&scenario, PlayerNumber::Player1, inputs).fixture()?;
            let supplies = scenario.units.first().fixture()?.supplies();
            let beach_cost = supplies.movement_cost(
                &scenario.map,
                &[Coordinate::new(0, 0), Coordinate::new(1, 0)],
            );
            let plain = Map::from_ascii("...").fixture()?;
            assert_eq!(
                beach_cost,
                supplies.movement_cost(&plain, &[Coordinate::new(0, 0), Coordinate::new(1, 0)])
            );
        }
        Ok(())
    }

    #[test]
    fn carried_infantry_and_guns_cannot_unload_onto_water() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::FieldGun] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            let carrier = scenario
                .units
                .iter()
                .find(|unit| unit.kind() == UnitKind::Truck)
                .fixture()?
                .unit_id();
            let passenger = scenario
                .units
                .iter()
                .find(|unit| unit.kind() == kind)
                .fixture()?
                .unit_id();
            scenario
                .units
                .retain(|unit| [carrier, passenger].contains(&unit.unit_id()));
            scenario.map = Map::from_ascii(".~.").fixture()?;
            vehicle(&mut scenario, &carrier.to_string())?.move_to(Coordinate::new(0, 0));
            vehicle(&mut scenario, &passenger.to_string())?.board(carrier);
            scenario.map = Map::from_ascii(".:.").fixture()?;
            assert!(legal_unload(
                &scenario,
                scenario
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == passenger)
                    .fixture()?,
                Coordinate::new(1, 0),
                None
            ));
            scenario.map = Map::from_ascii(".~.").fixture()?;
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            orders
                .iter_mut()
                .find(|order| order.unit_id == carrier.to_string())
                .fixture()?
                .unloads = Some(vec![UnloadOrderInput {
                unit_id: passenger.to_string(),
                destination: CoordinateInput { x: 1, y: 0 },
            }]);
            assert_eq!(
                validate(&scenario, PlayerNumber::Player1, orders).err(),
                Some("unloading requires an empty affordable adjacent square.")
            );
        }
        Ok(())
    }

    #[test]
    fn mountain_paths_validate_entry_budget_and_vehicle_impassability() -> TestResult<()> {
        for kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::Truck,
            UnitKind::FieldGun,
        ] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii(".^.").fixture()?;
            scenario.units.retain(|unit| {
                unit.player_number() == PlayerNumber::Player1 && unit.kind() == kind
            });
            scenario.units.truncate(1);
            scenario.units[0].move_to(Coordinate::new(0, 0));
            let id = scenario.units[0].id();
            let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut inputs, &id, &[(0, 0), (1, 0)])?;
            let result = validate(&scenario, PlayerNumber::Player1, inputs);
            if kind == UnitKind::Infantry {
                let orders = result.fixture()?;
                assert_eq!(orders[0].path().last(), Some(&Coordinate::new(1, 0)));
                let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
                set_path(&mut inputs, &id, &[(0, 0), (1, 0), (2, 0)])?;
                assert_eq!(
                    validate(&scenario, PlayerNumber::Player1, inputs).err(),
                    Some("movement exceeds the unit's budget.")
                );
            } else {
                assert_eq!(result.err(), Some("this terrain cannot be crossed."));
                assert!(!legal_unload(
                    &scenario,
                    &scenario.units[0],
                    Coordinate::new(1, 0),
                    None
                ));
            }
        }
        Ok(())
    }

    #[test]
    fn turn_report_counts_spending_without_refills_or_discarded_cargo_stock() -> TestResult<()> {
        for replenished in [false, true] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario
                .units
                .retain(|unit| ["1", "4", "6"].contains(&unit.id().as_str()));
            let carrier = UnitId::parse("4").fixture()?;
            let depot = scenario.buildings.first().fixture()?.position;
            for unit in &mut scenario.units {
                if unit.player_number() == PlayerNumber::Player1 {
                    unit.move_to(depot);
                    if unit.id() == "1" {
                        unit.board(carrier);
                    }
                    if unit.id() == "4" {
                        unit.set_supplies_for_test(4);
                        unit.set_exhaustion_for_test(1);
                    }
                }
            }
            if !replenished {
                scenario.buildings.clear();
            }
            let mut turns = Turns::default();
            resolve_holds(&mut scenario, &mut turns)?;
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let visible = crate::visibility::visible_tiles(&scenario, PlayerNumber::Player1);
            let observed = crate::visibility::observed_resolution(
                &scenario,
                PlayerNumber::Player1,
                &visible,
                resolution,
            );
            assert_eq!(observed.reports.len(), 1);
            let report = observed.reports.first().fixture()?;
            assert_eq!(report.player_number, PlayerNumber::Player1);
            assert_eq!(report.units_lost, if replenished { 0 } else { 2 });
            assert_eq!(report.supplies_consumed, 8);
            assert_eq!(report.damage_inflicted, 0);
            assert_eq!(report.enemy_units_destroyed, 0);
        }
        Ok(())
    }

    #[test]
    fn turn_report_caps_known_damage_and_withholds_unobserved_enemy_losses() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.map = Map::from_ascii(".##").fixture()?;
        scenario.buildings.clear();
        scenario
            .units
            .retain(|unit| ["11", "9", "6"].contains(&unit.id().as_str()));
        for unit in &mut scenario.units {
            match unit.id().as_str() {
                "11" => {
                    unit.move_to(Coordinate::new(0, 0));
                    unit.rotate(Direction::East);
                }
                "9" => {
                    unit.move_to(Coordinate::new(1, 0));
                    unit.take_damage(15);
                }
                _ => {
                    unit.move_to(Coordinate::new(2, 0));
                    unit.set_supplies_for_test(4);
                    unit.set_exhaustion_for_test(1);
                }
            }
        }
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        let attack = player1.first_mut().fixture()?;
        attack.attack_move = Some(true);
        attack.path.push(CoordinateInput { x: 1, y: 0 });
        let mut turns = Turns::default();
        resolve_orders(&mut scenario, &mut turns, player1)?;
        let resolution = turns.last_resolution.as_ref().fixture()?;
        for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let visible = crate::visibility::visible_tiles(&scenario, player_number);
            let observed = crate::visibility::observed_resolution(
                &scenario,
                player_number,
                &visible,
                resolution,
            );
            assert_eq!(observed.reports.len(), 1);
            let report = observed.reports.first().fixture()?;
            assert_eq!(report.player_number, player_number);
            if player_number == PlayerNumber::Player1 {
                assert_eq!(report.units_lost, 0);
                assert_eq!(report.enemy_units_destroyed, 1);
                assert_eq!(report.damage_inflicted, 1);
                assert_eq!(report.supplies_consumed, 36);
            } else {
                assert_eq!(report.units_lost, 2);
                assert_eq!(report.enemy_units_destroyed, 0);
                assert_eq!(report.damage_inflicted, 0);
                assert_eq!(report.supplies_consumed, 8);
            }
        }
        Ok(())
    }

    #[test]
    fn stationary_attack_moves_interrupt_only_visible_departures() -> TestResult {
        let red = PlayerNumber::Player1;
        let blue = PlayerNumber::Player2;
        for (terrain, fires) in [("...", true), (".#.", false)] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii(terrain).fixture()?;
            scenario.buildings.clear();
            scenario
                .units
                .retain(|unit| unit.id() == "1" || unit.id() == "6");
            let origin = Coordinate::new(0, 0);
            let target = Coordinate::new(1, 0);
            let attacker = vehicle(&mut scenario, "1")?;
            attacker.move_to(origin);
            attacker.rotate(Direction::North);
            attacker.dig_in();
            let stock = attacker.supplies();
            vehicle(&mut scenario, "6")?.move_to(target);

            let mut attack = holds(&scenario, red)?;
            let order = attack.first_mut().fixture()?;
            order.attack_move = Some(true);
            order.direction = Some(Direction::East);
            let mut retreat = holds(&scenario, blue)?;
            set_path(&mut retreat, "6", &[(1, 0), (2, 0)])?;
            let mut turns = Turns::default();
            turns.submit(&mut scenario, red, 1, attack)?;
            let plan = turns.accepted_plan(red).fixture()?;
            let accepted = plan.unit_orders.first().fixture()?;
            assert_eq!(accepted.kind(), UnitOrderKind::AttackMove);
            assert_eq!(accepted.path(), [origin]);
            assert_eq!(accepted.arrival_direction(), Some(Direction::East));
            turns.submit(&mut scenario, blue, 1, retreat)?;

            let resolution = turns.last_resolution.as_ref().fixture()?;
            let shots = resolution.frames.iter().flat_map(|frame| &frame.shots);
            assert_eq!(shots.count(), usize::from(fires));
            let defender = vehicle(&mut scenario, "6")?;
            let destination = if fires { target } else { Coordinate::new(2, 0) };
            assert_eq!(defender.board_position(), Some(destination));
            let attacker = vehicle(&mut scenario, "1")?;
            assert_eq!(attacker.board_position(), Some(origin));
            assert_eq!(attacker.direction(), Some(Direction::East));
            assert_eq!(attacker.entrenchment(), Entrenchment::Entrenched);
            let rule = combat::rules(attacker.kind());
            let cost = stock.upkeep_per_turn()
                + rule.readiness_cost
                + if fires { rule.shot_cost } else { 0 };
            assert_eq!(attacker.supplies().current(), stock.current() - cost);
        }
        Ok(())
    }

    #[test]
    fn stationary_tanks_need_supplies_but_no_fuel_for_a_mutual_volley() -> TestResult {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.map = Map::from_ascii("..").fixture()?;
        scenario.buildings.clear();
        scenario.units.retain(|unit| unit.kind() == UnitKind::Tank);
        vehicle(&mut scenario, "11")?.move_to(Coordinate::new(0, 0));
        vehicle(&mut scenario, "14")?.move_to(Coordinate::new(1, 0));
        let mut turns = Turns::default();
        let mut attacks = Vec::new();
        for (id, facing) in [("11", Direction::East), ("14", Direction::West)] {
            let tank = vehicle(&mut scenario, id)?;
            tank.set_fuel_for_test(0);
            let player = tank.player_number();
            let rule = combat::rules(tank.kind());
            let cost = tank.supplies().upkeep_per_turn() + rule.readiness_cost + rule.shot_cost;
            tank.set_supplies_for_test(cost - 1);
            let mut attack = holds(&scenario, player)?;
            let order = attack.first_mut().fixture()?;
            order.attack_move = Some(true);
            order.direction = Some(facing);
            assert_eq!(
                turns.submit(&mut scenario, player, 1, attack.clone()),
                Err("not enough supplies to attack move.")
            );
            assert!(turns.accepted_plan(player).is_none());
            vehicle(&mut scenario, id)?.set_supplies_for_test(cost);
            attacks.push((player, attack));
        }
        for (player, attack) in attacks {
            turns.submit(&mut scenario, player, 1, attack)?;
        }
        let resolution = turns.last_resolution.as_ref().fixture()?;
        let volley = resolution
            .frames
            .iter()
            .find(|frame| !frame.shots.is_empty())
            .fixture()?;
        assert_eq!(volley.shots.len(), 2);
        for shot in &volley.shots {
            assert_eq!(shot.kind, CombatKind::AttackMove);
            assert_eq!(shot.attacker_health.before.current(), 16);
            assert_eq!(shot.damage, 4);
        }
        for tank in &scenario.units {
            assert_eq!(tank.supplies().current(), 0);
            assert_eq!(tank.fuel().fixture()?.current, 0);
        }
        Ok(())
    }

    #[test]
    fn attack_move_charges_readiness_each_turn_without_an_encounter() -> TestResult<()> {
        for (attacker_id, movement_cost) in [("1", 13), ("11", 0)] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii(".....").fixture()?;
            scenario.buildings.clear();
            scenario
                .units
                .retain(|unit| unit.id() == attacker_id || unit.id() == "6");
            for unit in &mut scenario.units {
                unit.move_to(Coordinate::new(
                    if unit.player_number() == PlayerNumber::Player1 {
                        0
                    } else {
                        4
                    },
                    0,
                ));
                unit.set_supplies_for_test(128);
            }
            let mut turns = Turns::default();
            for (turn, origin, destination) in [(1, 0, 1), (2, 1, 0)] {
                let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
                set_path(&mut inputs, attacker_id, &[(origin, 0), (destination, 0)])?;
                inputs.first_mut().fixture()?.attack_move = Some(true);
                let enemy = holds(&scenario, PlayerNumber::Player2)?;
                turns
                    .submit(&mut scenario, PlayerNumber::Player1, turn, inputs)
                    .fixture()?;
                turns
                    .submit(&mut scenario, PlayerNumber::Player2, turn, enemy)
                    .fixture()?;
                let attacker = scenario
                    .units
                    .iter()
                    .find(|unit| unit.id() == attacker_id)
                    .fixture()?;
                assert_eq!(
                    attacker.supplies().current(),
                    128 - turn
                        * (4 + combat::rules(attacker.kind()).readiness_cost + movement_cost)
                );
                assert!(
                    turns
                        .last_resolution
                        .as_ref()
                        .fixture()?
                        .frames
                        .iter()
                        .all(|frame| frame.shots.is_empty())
                );
                let report = turns
                    .last_resolution
                    .as_ref()
                    .fixture()?
                    .reports
                    .iter()
                    .find(|report| report.player_number == PlayerNumber::Player1)
                    .fixture()?;
                assert_eq!(
                    report.supplies_consumed,
                    4 + combat::rules(attacker.kind()).readiness_cost + movement_cost
                );
                let defender = scenario
                    .units
                    .iter()
                    .find(|unit| unit.id() == "6")
                    .fixture()?;
                assert_eq!(defender.supplies().current(), 128 - turn * 4);
            }
        }
        Ok(())
    }

    #[test]
    fn attack_move_carries_damage_and_pays_for_each_affordable_encounter() -> TestResult<()> {
        // The tank trades fire with the ambusher on arrival. Two trucks then
        // try to enter its square from the front at different times.
        let mut initial = Scenario::combined_arms_fixture().fixture()?;
        initial.map = Map::from_ascii(".......").fixture()?;
        initial.buildings.clear();
        initial
            .units
            .retain(|unit| ["11", "6", "9", "10"].contains(&unit.id().as_str()));
        for (id, x) in [("11", 0), ("6", 2), ("9", 4), ("10", 6)] {
            vehicle(&mut initial, id)?.move_to(Coordinate::new(x, 0));
        }
        let mut red = holds(&initial, PlayerNumber::Player1)?;
        set_path(&mut red, "11", &[(0, 0), (1, 0)])?;
        let tank = red.first_mut().fixture()?;
        tank.attack_move = Some(true);
        tank.direction = Some(Direction::East);
        let mut blue = holds(&initial, PlayerNumber::Player2)?;
        let infantry = blue
            .iter_mut()
            .find(|order| order.unit_id == "6")
            .fixture()?;
        infantry.ambush = Some(true);
        infantry.direction = Some(Direction::West);
        set_path(&mut blue, "9", &[(4, 0), (3, 0), (2, 0), (1, 0)])?;
        set_path(
            &mut blue,
            "10",
            &[(6, 0), (5, 0), (4, 0), (3, 0), (2, 0), (1, 0), (0, 0)],
        )?;

        let rule = combat::rules(UnitKind::Tank);
        let upkeep = vehicle(&mut initial, "11")?.supplies().upkeep_per_turn();
        let fixed_cost = rule.readiness_cost + upkeep;
        let full_cost = fixed_cost + 3 * rule.shot_cost;
        for (stock, targets) in [
            (full_cost, ["6", "9", "10"].as_slice()),
            (full_cost - 1, ["6", "9"].as_slice()),
        ] {
            let mut scenario = initial.clone();
            vehicle(&mut scenario, "11")?.set_supplies_for_test(stock);
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, red.clone())?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, blue.clone())?;
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let collisions = resolution.frames.iter().flat_map(|frame| &frame.collisions);
            assert_eq!(collisions.count(), 2);
            let shots: Vec<_> = resolution
                .frames
                .iter()
                .filter_map(|frame| {
                    frame
                        .shots
                        .iter()
                        .find(|shot| shot.kind == CombatKind::AttackMove)
                })
                .collect();
            assert_eq!(
                shots
                    .iter()
                    .map(|shot| shot.target.id())
                    .collect::<Vec<_>>(),
                targets
            );
            let first = shots.first().fixture()?.attacker_health;
            assert!(first.after.current() < first.before.current());
            for shot in shots.iter().skip(1) {
                assert_eq!(shot.attacker_health.before, first.after);
            }
            let consumed = fixed_cost + i32::try_from(targets.len())? * rule.shot_cost;
            let tank = vehicle(&mut scenario, "11")?;
            assert_eq!(tank.hit_points(), first.after);
            assert_eq!(tank.supplies().current(), stock - consumed);
            let report = resolution
                .reports
                .iter()
                .find(|report| report.player_number == PlayerNumber::Player1)
                .fixture()?;
            assert_eq!(report.supplies_consumed, consumed);
        }
        Ok(())
    }

    #[test]
    fn attack_move_validation_and_submission_preserve_combat_resources() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.map = Map::from_ascii("....").fixture()?;
        scenario
            .units
            .retain(|unit| unit.id() == "1" || unit.id() == "6");
        for unit in &mut scenario.units {
            unit.move_to(Coordinate::new(
                if unit.player_number() == PlayerNumber::Player1 {
                    0
                } else {
                    2
                },
                0,
            ));
        }
        let attack = |board: &Scenario| -> TestResult<Vec<UnitOrderInput>> {
            let mut inputs = holds(board, PlayerNumber::Player1)?;
            inputs[0].attack_move = Some(true);
            inputs[0].path.extend([
                CoordinateInput { x: 1, y: 0 },
                CoordinateInput { x: 2, y: 0 },
            ]);
            Ok(inputs)
        };
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, attack(&scenario)?)?[0].kind(),
            UnitOrderKind::AttackMove
        );
        let mut invalid = attack(&scenario)?;
        invalid[0].direction = Some(Direction::North);
        let directed = validate(&scenario, PlayerNumber::Player1, invalid)?;
        match directed.first().fixture()?.arrival_direction() {
            Some(direction) => assert_eq!(direction, Direction::North),
            _ => return Err("attack move lost its final facing".into()),
        }
        let mut invalid = attack(&scenario)?;
        invalid[0].direction = Some(Direction::West);
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, invalid).err(),
            Some("attack move cannot face back along its final route segment.")
        );
        let mut turning_scenario = scenario.clone();
        turning_scenario.map = Map::from_ascii("...\n...\n...").fixture()?;
        for direction in [
            Direction::North,
            Direction::East,
            Direction::South,
            Direction::West,
        ] {
            let mut inputs = attack(&turning_scenario)?;
            inputs[0].path = vec![
                CoordinateInput { x: 0, y: 0 },
                CoordinateInput { x: 1, y: 0 },
                CoordinateInput { x: 1, y: 1 },
            ];
            inputs[0].direction = Some(direction);
            assert_eq!(
                validate(&turning_scenario, PlayerNumber::Player1, inputs).is_ok(),
                direction != Direction::North
            );
        }
        let mut invalid = attack(&scenario)?;
        invalid.first_mut().fixture()?.path.truncate(1);
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, invalid).err(),
            Some("an attack move in place requires a facing direction.")
        );
        for (sketch, required) in [("....", 38), (".%%.", 46), (".##.", 46)] {
            let mut terrain_scenario = scenario.clone();
            terrain_scenario.map = Map::from_ascii(sketch).fixture()?;
            terrain_scenario.units[0].set_supplies_for_test(required - 1);
            assert!(
                validate(
                    &terrain_scenario,
                    PlayerNumber::Player1,
                    attack(&terrain_scenario)?
                )
                .is_err()
            );
            terrain_scenario.units[0].set_supplies_for_test(required);
            assert!(
                validate(
                    &terrain_scenario,
                    PlayerNumber::Player1,
                    attack(&terrain_scenario)?
                )
                .is_ok()
            );
        }
        for destination in [1, 2] {
            let mut scenario = scenario.clone();
            let enemy_holds = holds(&scenario, PlayerNumber::Player2)?;
            let mut attacks = attack(&scenario)?;
            attacks[0].path.truncate(destination + 1);
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, attacks)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, enemy_holds)?;
            let attacker = scenario
                .units
                .iter()
                .find(|unit| unit.id() == "1")
                .fixture()?;
            let target = scenario
                .units
                .iter()
                .find(|unit| unit.id() == "6")
                .fixture()?;
            assert_eq!(attacker.board_position(), Some(Coordinate::new(1, 0)));
            assert_eq!(attacker.supplies().current(), 167);
            assert_eq!(target.hit_points().current(), 2);
            assert_eq!(target.supplies().current(), 188);
            assert_eq!(
                turns
                    .last_resolution
                    .as_ref()
                    .fixture()?
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .count(),
                1
            );
        }
        Ok(())
    }

    #[test]
    fn attack_moves_reveal_firing_units_in_forests_for_one_turn() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank] {
            for player in [PlayerNumber::Player1, PlayerNumber::Player2] {
                let enemy = player.opponent();
                let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                scenario.map = Map::from_ascii("##.#").fixture()?;
                scenario.buildings.clear();
                let mut attacker = scenario
                    .units
                    .iter()
                    .find(|unit| unit.player_number() == player && unit.kind() == kind)
                    .fixture()?
                    .clone();
                attacker.move_to(Coordinate::new(0, 0));
                attacker.take_damage(8);
                let attacker_id = attacker.unit_id();
                let mut target = scenario
                    .units
                    .iter()
                    .find(|unit| unit.player_number() == enemy && unit.kind() == UnitKind::FieldGun)
                    .fixture()?
                    .clone();
                target.move_to(Coordinate::new(2, 0));
                let target_id = target.unit_id();
                scenario.units = vec![attacker, target];
                let project = |board: &Scenario| {
                    let visible = visibility::visible_tiles(board, enemy);
                    visibility::observed_scenario(board, enemy, &visible)
                };
                assert!(
                    !project(&scenario)
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == attacker_id)
                );
                let mut inputs = holds(&scenario, player)?;
                let attack = inputs.first_mut().fixture()?;
                attack.attack_move = Some(true);
                attack.path.push(CoordinateInput { x: 1, y: 0 });
                let enemy_inputs = holds(&scenario, enemy)?;
                let mut turns = Turns::default();
                turns.submit(&mut scenario, player, 1, inputs)?;
                turns.submit(&mut scenario, enemy, 1, enemy_inputs)?;
                let observed = project(&scenario);
                let revealed = observed
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == attacker_id)
                    .fixture()?;
                assert_eq!(revealed.board_position(), Some(Coordinate::new(1, 0)));
                assert!(revealed.resources().is_none());
                // Only the shooter gains a firing reveal.
                assert!(
                    !scenario
                        .units
                        .iter()
                        .find(|unit| unit.unit_id() == target_id)
                        .fixture()?
                        .position_revealed()
                );
                let visible = visibility::visible_tiles(&scenario, enemy);
                assert!(visible.contains(&Coordinate::new(1, 0)));
                assert!(!visible.contains(&Coordinate::new(0, 0)));
                assert!(!visible.contains(&Coordinate::new(3, 0)));
                let resolution = visibility::observed_resolution(
                    &scenario,
                    enemy,
                    &visible,
                    turns.last_resolution.as_ref().fixture()?,
                );
                assert!(
                    !resolution
                        .frames
                        .first()
                        .fixture()?
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == attacker_id)
                );
                assert!(
                    resolution
                        .frames
                        .last()
                        .fixture()?
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == attacker_id)
                );
                assert!(
                    resolution
                        .frames
                        .iter()
                        .flat_map(|frame| &frame.shots)
                        .any(|shot| shot.attacker.unit_id() == attacker_id)
                );
                resolve_holds(&mut scenario, &mut turns)?;
                assert!(
                    !project(&scenario)
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == attacker_id)
                );
                let visible = visibility::visible_tiles(&scenario, enemy);
                let resolution = visibility::observed_resolution(
                    &scenario,
                    enemy,
                    &visible,
                    turns.last_resolution.as_ref().fixture()?,
                );
                assert!(
                    resolution
                        .frames
                        .first()
                        .fixture()?
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == attacker_id)
                );
                assert!(
                    !resolution
                        .frames
                        .last()
                        .fixture()?
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == attacker_id)
                );
            }
        }
        Ok(())
    }

    #[test]
    fn firing_field_guns_are_revealed_for_the_following_turn_only() -> TestResult<()> {
        for gun_player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            for terrain in ["............", "..#........."] {
                let enemy_player_number = gun_player_number.opponent();
                let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                scenario.map = Map::from_ascii(terrain).fixture()?;
                let mut gun = scenario
                    .units
                    .iter()
                    .find(|unit| {
                        unit.player_number() == gun_player_number
                            && unit.kind() == UnitKind::FieldGun
                    })
                    .fixture()?
                    .clone();
                gun.move_to(Coordinate::new(2, 0));
                gun.take_damage(7);
                let gun_id = gun.unit_id();
                let mut target = scenario
                    .units
                    .iter()
                    .find(|unit| {
                        unit.player_number() == enemy_player_number && unit.kind() == UnitKind::Tank
                    })
                    .fixture()?
                    .clone();
                target.move_to(Coordinate::new(5, 0));
                let mut reserve = scenario
                    .units
                    .iter()
                    .find(|unit| {
                        unit.player_number() == enemy_player_number
                            && unit.kind() == UnitKind::Infantry
                    })
                    .fixture()?
                    .clone();
                reserve.move_to(Coordinate::new(11, 0));
                scenario.units = vec![gun, target, reserve];
                let projected = |board: &Scenario| {
                    let visible = crate::visibility::visible_tiles(board, enemy_player_number);
                    crate::visibility::observed_scenario(board, enemy_player_number, &visible)
                };
                assert!(
                    !projected(&scenario)
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == gun_id)
                );
                let mut turns = Turns::default();
                // A second shot renews the reveal, even when it kills the nearby observer.
                for number in [1, 2] {
                    let mut inputs = holds(&scenario, gun_player_number)?;
                    inputs[0].ambush = Some(true);
                    inputs[0].direction = Some(Direction::East);
                    let enemy_inputs = holds(&scenario, enemy_player_number)?;
                    turns.submit(&mut scenario, gun_player_number, number, inputs)?;
                    turns.submit(&mut scenario, enemy_player_number, number, enemy_inputs)?;
                    let observed = projected(&scenario);
                    let revealed = observed
                        .units
                        .iter()
                        .find(|unit| unit.unit_id() == gun_id)
                        .fixture()?;
                    assert_eq!(revealed.board_position(), Some(Coordinate::new(2, 0)));
                    assert!(revealed.resources().is_none());
                    let visible = crate::visibility::visible_tiles(&scenario, enemy_player_number);
                    assert!(visible.contains(&Coordinate::new(2, 0)));
                    assert!(!visible.contains(&Coordinate::new(1, 0)));
                    let resolution = crate::visibility::observed_resolution(
                        &scenario,
                        enemy_player_number,
                        &visible,
                        turns.last_resolution.as_ref().fixture()?,
                    );
                    assert_eq!(
                        resolution
                            .frames
                            .first()
                            .fixture()?
                            .units
                            .iter()
                            .any(|unit| unit.unit_id() == gun_id),
                        number == 2
                    );
                    assert!(
                        resolution
                            .frames
                            .last()
                            .fixture()?
                            .units
                            .iter()
                            .any(|unit| unit.unit_id() == gun_id)
                    );
                }
                resolve_holds(&mut scenario, &mut turns)?;
                assert!(
                    !projected(&scenario)
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == gun_id)
                );
                let visible = crate::visibility::visible_tiles(&scenario, enemy_player_number);
                let resolution = crate::visibility::observed_resolution(
                    &scenario,
                    enemy_player_number,
                    &visible,
                    turns.last_resolution.as_ref().fixture()?,
                );
                assert!(
                    resolution
                        .frames
                        .first()
                        .fixture()?
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == gun_id)
                );
                assert!(
                    !resolution
                        .frames
                        .last()
                        .fixture()?
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == gun_id)
                );
            }
        }
        Ok(())
    }

    #[test]
    fn firing_reveal_ends_when_infantry_leaves_its_forest_tile() -> TestResult<()> {
        let initial = MapDefinition::parse(
            r#"{
                "width": 4, "height": 1, "theme": "GreenForest", "depots": [],
                "features": [],
                "units": [
                    {"id": 1, "position": {"x": 2, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 0, "y": 0}, "playerNumber": "Player2", "kind": "FieldGun", "direction": "East"},
                    {"id": 3, "position": {"x": 3, "y": 0}, "playerNumber": "Player2", "kind": "Truck"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let infantry_id = UnitId::parse("1").fixture()?;
        let firing_tile = Coordinate::new(2, 0);
        let friendly = PlayerNumber::Player1;
        let enemy = friendly.opponent();
        for (terrain, moves, expected_shot) in [
            (".##.", false, true),
            (".##.", true, false),
            ("..#.", true, true),
        ] {
            let mut scenario = initial.clone();
            scenario.map = Map::from_ascii(terrain).fixture()?;
            // The wounded gun makes the hit cases survivable.
            vehicle(&mut scenario, "2")?.take_damage(8);

            let mut turns = Turns::default();
            let mut orders = holds(&scenario, friendly)?;
            let ambush = orders.first_mut().fixture()?;
            ambush.ambush = Some(true);
            ambush.direction = Some(Direction::East);
            let enemy_orders = holds(&scenario, enemy)?;
            turns.submit(&mut scenario, friendly, 1, orders)?;
            turns.submit(&mut scenario, enemy, 1, enemy_orders)?;
            assert!(vehicle(&mut scenario, "1")?.position_revealed());

            let mut orders = holds(&scenario, friendly)?;
            if moves {
                orders
                    .first_mut()
                    .fixture()?
                    .path
                    .push(CoordinateInput { x: 1, y: 0 });
            }
            let mut enemy_orders = holds(&scenario, enemy)?;
            let ambush = enemy_orders
                .iter_mut()
                .find(|order| order.unit_id == "2")
                .fixture()?;
            ambush.ambush = Some(true);
            ambush.direction = Some(Direction::East);
            turns.submit(&mut scenario, friendly, 2, orders)?;
            turns.submit(&mut scenario, enemy, 2, enemy_orders)?;

            let destination = if moves {
                Coordinate::new(1, 0)
            } else {
                firing_tile
            };
            let infantry = vehicle(&mut scenario, "1")?;
            assert_eq!(infantry.board_position(), Some(destination));
            let resolution = turns.last_resolution.as_ref().fixture()?;
            assert_eq!(
                resolution.frames.iter().any(|frame| {
                    frame.shots.iter().any(|shot| {
                        shot.kind == CombatKind::Ambush && shot.target.unit_id() == infantry_id
                    })
                }),
                expected_shot,
                "{terrain} with movement {moves}"
            );
            if !expected_shot {
                let visible = visibility::visible_tiles(&scenario, enemy);
                let observed =
                    visibility::observed_resolution(&scenario, enemy, &visible, resolution);
                let first = observed.frames.first().fixture()?;
                assert!(first.units.iter().any(|unit| unit.unit_id() == infantry_id));
                assert!(observed.frames.iter().all(|frame| {
                    !frame.visible_tiles.contains(&destination)
                        && frame.units.iter().all(|unit| {
                            unit.unit_id() != infantry_id
                                || unit.board_position() == Some(firing_tile)
                        })
                }));
                assert!(
                    !observed
                        .events
                        .iter()
                        .any(|event| event.unit_id == infantry_id)
                );
            }
        }
        Ok(())
    }

    #[test]
    fn ambush_submission_resolves_damage_costs_and_facing_in_both_submission_orders()
    -> TestResult<()> {
        for first in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.buildings.clear();
            scenario
                .units
                .retain(|unit| unit.id() == "1" || unit.id() == "6");
            scenario.units[0].move_to(Coordinate::new(7, 8));
            scenario.units[1].move_to(Coordinate::new(8, 8));
            let mut turns = Turns::default();
            for player_number in [first, first.opponent()] {
                let mut inputs = holds(&scenario, player_number)?;
                if player_number == PlayerNumber::Player1 {
                    inputs[0].ambush = Some(true);
                    inputs[0].direction = Some(Direction::East);
                }
                turns.submit(&mut scenario, player_number, 1, inputs)?;
            }
            assert_eq!(turns.number, 2);
            assert_eq!(scenario.units[0].hit_points().current(), 16);
            assert_eq!(scenario.units[1].hit_points().current(), 2);
            assert_eq!(scenario.units[0].supplies().current(), 180);
            assert_eq!(scenario.units[1].supplies().current(), 188);
            assert_eq!(scenario.units[0].direction(), Some(Direction::East));
            let resolution = turns.last_resolution.as_ref().fixture()?;
            assert_eq!(
                resolution
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .count(),
                1
            );
            assert_eq!(
                resolution.frames.last().fixture()?.units[0].supplies(),
                scenario.units[0].supplies()
            );
            assert_eq!(
                resolution
                    .events
                    .iter()
                    .find(|event| event.unit_id == scenario.units[0].unit_id())
                    .fixture()?
                    .kind,
                TurnEventKind::Ambush
            );
            let visible = crate::visibility::visible_tiles(&scenario, PlayerNumber::Player1);
            let projected = crate::visibility::observed_resolution(
                &scenario,
                PlayerNumber::Player1,
                &visible,
                resolution,
            );
            assert_eq!(
                projected
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .count(),
                1
            );
        }
        Ok(())
    }

    #[test]
    fn ambush_initial_contacts_resolve_at_covered_arrival_or_turn_end() -> TestResult<()> {
        for first in [PlayerNumber::Player1, PlayerNumber::Player2] {
            for (destinations, damage) in [
                (vec![], 11),
                (vec![(9, 8)], 11),
                (vec![(9, 8), (9, 7)], 11),
                (vec![(8, 7)], 0),
            ] {
                let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                scenario
                    .units
                    .retain(|unit| unit.id() == "12" || unit.id() == "6");
                scenario.map =
                    map::Map::new(17, 17, map::Terrain::Plain, BTreeMap::new()).fixture()?;
                for unit in &mut scenario.units {
                    unit.move_to(if unit.player_number() == PlayerNumber::Player1 {
                        Coordinate::new(7, 8)
                    } else {
                        Coordinate::new(8, 8)
                    });
                }
                scenario
                    .units
                    .iter_mut()
                    .find(|unit| unit.id() == "12")
                    .fixture()?
                    .take_damage(7);
                let mut turns = Turns::default();
                let second = first.opponent();
                for player_number in [first, second] {
                    let mut inputs = holds(&scenario, player_number)?;
                    let order = inputs.first_mut().fixture()?;
                    if player_number == PlayerNumber::Player1 {
                        order.ambush = Some(true);
                        order.direction = Some(Direction::East);
                    } else {
                        order.path.extend(
                            destinations
                                .iter()
                                .map(|(x, y)| CoordinateInput { x: *x, y: *y }),
                        );
                    }
                    turns.submit(&mut scenario, player_number, 1, inputs)?;
                }
                let target = scenario
                    .units
                    .iter()
                    .find(|unit| unit.id() == "6")
                    .fixture()?;
                assert_eq!(target.hit_points().current(), 16 - damage);
                let destination = if damage > 0 {
                    destinations.first()
                } else {
                    destinations.last()
                };
                let (x, y) = destination.copied().unwrap_or((8, 8));
                assert_eq!(
                    target.board_position(),
                    Some(Coordinate::new(u16::try_from(x)?, u16::try_from(y)?))
                );
                let resolution = turns.last_resolution.as_ref().fixture()?;
                let movement = resolution
                    .events
                    .iter()
                    .find(|event| event.unit_id == target.unit_id())
                    .fixture()?;
                let steps = if damage > 0 {
                    destinations.len().min(1)
                } else {
                    destinations.len()
                };
                assert_eq!(movement.path.len(), steps + 1);
                if !destinations.is_empty() && damage > 0 {
                    let arrival = resolution
                        .frames
                        .iter()
                        .position(|frame| {
                            frame.units.iter().any(|unit| {
                                unit.unit_id() == target.unit_id()
                                    && unit.board_position() == target.board_position()
                            })
                        })
                        .fixture()?;
                    let shot = resolution
                        .frames
                        .iter()
                        .position(|frame| !frame.shots.is_empty())
                        .fixture()?;
                    assert!(shot > arrival);
                }
            }
        }
        Ok(())
    }

    #[test]
    fn ambush_engages_a_passenger_unloading_from_a_concealed_truck() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        scenario
            .units
            .retain(|unit| ["6", "9", "12"].contains(&unit.id().as_str()));
        scenario.map = map::Map::new(
            17,
            17,
            map::Terrain::Plain,
            BTreeMap::from([(Coordinate::new(9, 8), map::Terrain::Forest)]),
        )
        .fixture()?;
        let truck_id = UnitId::parse("9").fixture()?;
        for unit in &mut scenario.units {
            if unit.id() == "6" {
                unit.board(truck_id);
            } else if unit.id() == "9" {
                unit.move_to(Coordinate::new(9, 8));
            } else {
                unit.move_to(Coordinate::new(7, 8));
            }
        }
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "12")
            .fixture()?
            .take_damage(6);
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        player1[0].ambush = Some(true);
        player1[0].direction = Some(Direction::East);
        let mut player2 = holds(&scenario, PlayerNumber::Player2)?;
        player2
            .iter_mut()
            .find(|order| order.unit_id == "9")
            .fixture()?
            .unloads = Some(vec![UnloadOrderInput {
            unit_id: "6".into(),
            destination: CoordinateInput { x: 8, y: 8 },
        }]);
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, player1)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, player2)?;
        let passenger = scenario
            .units
            .iter()
            .find(|unit| unit.id() == "6")
            .fixture()?;
        assert_eq!(passenger.board_position(), Some(Coordinate::new(8, 8)));
        assert_eq!(passenger.hit_points().current(), 2);
        assert_eq!(passenger.supplies().current(), 175);
        let gun = scenario
            .units
            .iter()
            .find(|unit| unit.id() == "12")
            .fixture()?;
        assert_eq!(gun.hit_points().current(), 10);
        assert_eq!(gun.supplies().current(), 484);
        let resolution = turns.last_resolution.fixture()?;
        let unload_frame = resolution
            .frames
            .iter()
            .position(|frame| {
                frame
                    .units
                    .iter()
                    .any(|unit| unit.id() == "6" && unit.board_position().is_some())
            })
            .fixture()?;
        let shot_frame = resolution
            .frames
            .iter()
            .position(|frame| !frame.shots.is_empty())
            .fixture()?;
        assert!(shot_frame > unload_frame);
        assert_eq!(
            resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .count(),
            1
        );
        Ok(())
    }

    #[test]
    fn digging_spends_supplies_and_completes_only_at_turn_end() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        let initial = scenario.units.first().fixture()?.clone();
        let id = initial.unit_id();
        let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
        inputs.first_mut().fixture()?.dig_in = Some(true);
        let mut turns = Turns::default();
        resolve_orders(&mut scenario, &mut turns, inputs)?;
        let unit = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == id)
            .fixture()?;
        assert_eq!(unit.entrenchment(), Entrenchment::Entrenched);
        assert_eq!(unit.supplies().current(), initial.supplies().current() - 8);
        assert_eq!(unit.board_position(), initial.board_position());
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(resolution.frames.iter().all(|frame| frame.shots.is_empty()));
        let (last, earlier) = resolution.frames.split_last().fixture()?;
        assert!(earlier.iter().all(|frame| {
            frame
                .units
                .iter()
                .filter(|unit| unit.unit_id() == id)
                .all(|unit| unit.entrenchment() == Entrenchment::Exposed)
        }));
        assert_eq!(
            last.units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?
                .entrenchment(),
            Entrenchment::Entrenched
        );
        let inputs = holds(&scenario, PlayerNumber::Player1)?;
        resolve_orders(&mut scenario, &mut turns, inputs)?;
        let unit = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == id)
            .fixture()?;
        assert_eq!(unit.entrenchment(), Entrenchment::Entrenched);
        assert_eq!(unit.supplies().current(), initial.supplies().current() - 12);
        Ok(())
    }

    #[test]
    fn indirect_fire_kills_diggers_before_protection_but_barely_hurts_entrenched_infantry()
    -> TestResult<()> {
        for already_entrenched in [false, true] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.buildings.clear();
            let infantry = scenario
                .units
                .iter()
                .find(|unit| {
                    unit.kind() == UnitKind::Infantry
                        && unit.player_number() == PlayerNumber::Player1
                })
                .fixture()?
                .unit_id();
            let gun = scenario
                .units
                .iter()
                .find(|unit| {
                    unit.kind() == UnitKind::FieldGun
                        && unit.player_number() == PlayerNumber::Player2
                })
                .fixture()?
                .unit_id();
            scenario
                .units
                .retain(|unit| unit.unit_id() == infantry || unit.unit_id() == gun);
            scenario.map = Map::new(9, 9, Terrain::Plain, BTreeMap::new()).fixture()?;
            for unit in &mut scenario.units {
                if unit.unit_id() == infantry {
                    unit.move_to(Coordinate::new(3, 3));
                    if already_entrenched {
                        unit.dig_in();
                    }
                } else {
                    unit.move_to(Coordinate::new(3, 6));
                }
            }
            let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
            player1.first_mut().fixture()?.dig_in = Some(!already_entrenched);
            let mut player2 = holds(&scenario, PlayerNumber::Player2)?;
            player2.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 3, y: 3 });
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, player1)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, player2)?;
            let survivor = scenario
                .units
                .iter()
                .find(|unit| unit.unit_id() == infantry);
            if already_entrenched {
                assert_eq!(survivor.fixture()?.hit_points().current(), 14);
                assert_eq!(survivor.fixture()?.entrenchment(), Entrenchment::Entrenched);
            } else {
                assert!(survivor.is_none());
            }
        }
        Ok(())
    }

    #[test]
    fn digging_rejects_every_road_shape_and_preserves_other_land() -> TestResult<()> {
        let initial = MapDefinition::parse(
            r#"{
                "width": 3, "height": 3, "theme": "GreenForest",
                "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 2, "y": 2}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let terrains = [
            Terrain::Plain,
            Terrain::Hills,
            Terrain::Forest,
            Terrain::Mountains,
            Terrain::Beach,
        ]
        .into_iter()
        .chain(RoadShape::ALL.into_iter().map(Terrain::Road));
        for terrain in terrains {
            let mut scenario = initial.clone();
            scenario.map = Map::new(3, 3, terrain, BTreeMap::new()).fixture()?;
            let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
            inputs.first_mut().fixture()?.dig_in = Some(true);
            let mut turns = Turns::default();
            let result = turns.submit(&mut scenario, PlayerNumber::Player1, 1, inputs);
            if terrain.is_road() {
                assert_eq!(result, Err("infantry cannot dig in on roads."));
                assert!(turns.plans.iter().all(Option::is_none));
                assert_eq!(scenario.units, initial.units);
            } else {
                result?;
            }
        }
        Ok(())
    }

    #[test]
    fn digging_rejects_buildings_and_wreckage_but_allows_adjacent_tiles() -> TestResult<()> {
        let initial = MapDefinition::parse(
            r#"{
                "width": 3, "height": 3, "theme": "GreenForest",
                "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 2, "y": 2}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        for kind in [
            BuildingKind::Supply,
            BuildingKind::Fuel,
            BuildingKind::Fortress,
        ] {
            for destroyed in [false, true] {
                for position in [Coordinate::new(0, 0), Coordinate::new(1, 0)] {
                    let mut scenario = initial.clone();
                    let mut depot = Building::new(kind, position, None);
                    if destroyed {
                        depot.sabotage();
                    }
                    scenario.buildings = vec![depot];
                    let before = serde_json::to_value(&scenario)?;
                    let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
                    inputs.first_mut().fixture()?.dig_in = Some(true);
                    let mut turns = Turns::default();
                    let result = turns.submit(&mut scenario, PlayerNumber::Player1, 1, inputs);
                    if position == Coordinate::new(0, 0) {
                        assert_eq!(result, Err("infantry cannot dig in on buildings."));
                        assert!(turns.plans.iter().all(Option::is_none));
                        assert_eq!(serde_json::to_value(&scenario)?, before);
                    } else {
                        result?;
                    }
                }
            }
        }
        Ok(())
    }

    #[test]
    fn digging_rejects_combined_actions_and_insufficient_supplies() -> TestResult<()> {
        for action in 0..9 {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
            let input = inputs.first_mut().fixture()?;
            input.dig_in = Some(true);
            match action {
                0 => input.ambush = Some(true),
                1 => input.stand_ground = Some(true),
                2 => input.attack_move = Some(true),
                3 => input.direction = Some(Direction::East),
                4 => input.indirect_fire = Some(CoordinateInput { x: 1, y: 1 }),
                5 => input.path.push(CoordinateInput { x: 2, y: 1 }),
                6 => input.load_crates = Some(1),
                7 => scenario
                    .units
                    .first_mut()
                    .fixture()?
                    .set_supplies_for_test(7),
                _ => scenario.units.first_mut().fixture()?.dig_in(),
            }
            assert!(validate(&scenario, PlayerNumber::Player1, inputs).is_err());
        }
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
        inputs.first_mut().fixture()?.dig_in = Some(true);
        scenario
            .units
            .first_mut()
            .fixture()?
            .set_supplies_for_test(8);
        assert!(validate(&scenario, PlayerNumber::Player1, inputs).is_ok());
        for kind in [UnitKind::Tank, UnitKind::Truck, UnitKind::FieldGun] {
            let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
            let id = scenario
                .units
                .iter()
                .find(|unit| unit.kind() == kind && unit.player_number() == PlayerNumber::Player1)
                .fixture()?
                .id();
            inputs
                .iter_mut()
                .find(|input| input.unit_id == id)
                .fixture()?
                .dig_in = Some(true);
            assert!(validate(&scenario, PlayerNumber::Player1, inputs).is_err());
        }
        Ok(())
    }

    #[test]
    fn stand_ground_validates_and_resolves_with_readiness_and_upkeep() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        let original = scenario.units[0].clone();
        scenario.units[0].rotate(Direction::South);
        let mut turns = Turns::default();
        let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
        inputs[0].stand_ground = Some(true);
        inputs[0].direction = Some(Direction::North);
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, inputs)?;
        let other = holds(&scenario, PlayerNumber::Player2)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, other)?;
        assert_eq!(
            scenario.units[0].board_position(),
            original.board_position()
        );
        assert_eq!(scenario.units[0].direction(), Some(Direction::North));
        assert_eq!(
            scenario.units[0].supplies().current(),
            original.supplies().current() - 8
        );
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(resolution.frames.iter().all(|frame| frame.shots.is_empty()));
        let settled_unit = resolution
            .frames
            .last()
            .fixture()?
            .units
            .iter()
            .find(|unit| unit.unit_id() == original.unit_id())
            .fixture()?;
        assert_eq!(settled_unit.direction(), Some(Direction::North));
        assert_eq!(
            settled_unit.combat_facing(),
            Some(combat::CombatFacing::StandGround(Direction::North))
        );
        assert!(scenario.units[0].combat_facing().is_none());
        assert_eq!(
            resolution
                .events
                .iter()
                .find(|event| event.unit_id == original.unit_id())
                .fixture()?
                .kind,
            TurnEventKind::StandGround
        );
        Ok(())
    }

    #[test]
    fn stand_ground_rejects_other_actions_trucks_and_low_supplies() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        for other in 0..6 {
            let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
            inputs[0].stand_ground = Some(true);
            inputs[0].direction = Some(Direction::North);
            match other {
                0 => inputs[0].path.push(CoordinateInput { x: 4, y: 7 }),
                1 => inputs[0].direction = None,
                2 => inputs[0].ambush = Some(true),
                3 => inputs[0].attack_move = Some(true),
                4 => inputs[0].load_crates = Some(1),
                _ => {
                    inputs[0].stand_ground = None;
                    inputs[0].direction = None;
                    inputs[3].direction = Some(Direction::North);
                    inputs[3].stand_ground = Some(true);
                }
            }
            assert!(validate(&scenario, PlayerNumber::Player1, inputs).is_err());
        }
        let carrier_id = scenario.units[3].unit_id();
        let mut aboard = scenario.clone();
        aboard.units[0].board(carrier_id);
        let mut inputs = holds(&aboard, PlayerNumber::Player1)?;
        inputs[0].stand_ground = Some(true);
        inputs[0].direction = Some(Direction::North);
        assert!(validate(&aboard, PlayerNumber::Player1, inputs).is_err());
        scenario.units[0].set_supplies_for_test(7);
        let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
        inputs[0].stand_ground = Some(true);
        inputs[0].direction = Some(Direction::North);
        let mut turns = Turns::default();
        assert!(
            turns
                .submit(&mut scenario, PlayerNumber::Player1, 1, inputs)
                .is_err()
        );
        assert!(turns.plans[0].is_none());
        assert_eq!(scenario.units[0].supplies().current(), 7);
        Ok(())
    }

    #[test]
    fn ambush_validation_rejects_missing_direction_trucks_movement_and_insufficient_readiness()
    -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders[0].ambush = Some(true);
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders[0].ambush = Some(true);
        orders[0].direction = Some(Direction::East);
        orders[0].path.push(CoordinateInput { x: 4, y: 7 });
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders[3].ambush = Some(true);
        orders[3].direction = Some(Direction::East);
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        scenario.units[0].set_supplies_for_test(7);
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders[0].ambush = Some(true);
        orders[0].direction = Some(Direction::East);
        let mut turns = Turns::default();
        assert!(
            turns
                .submit(&mut scenario, PlayerNumber::Player1, 1, orders)
                .is_err()
        );
        assert!(turns.plans[0].is_none());
        assert_eq!(scenario.units[0].supplies().current(), 7);
        Ok(())
    }

    #[test]
    fn standalone_rotation_is_rejected_without_changing_state() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let originals = scenario.units.clone();
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders.first_mut().fixture()?.direction = Some(Direction::West);
        let mut turns = Turns::default();
        assert_eq!(
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, orders),
            Err("a facing direction requires an ambush order.")
        );
        assert_eq!(turns.number, 1);
        assert!(turns.last_resolution.is_none());
        for (unit, original) in scenario.units.iter().zip(&originals) {
            assert_eq!(unit.direction(), original.direction());
            assert_eq!(unit.supplies(), original.supplies());
        }
        let holds = holds(&scenario, PlayerNumber::Player1)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, holds)
            .fixture()?;
        Ok(())
    }

    #[test]
    fn ambush_rejects_trucks_passengers_movement_and_load_receivers() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        let truck_order = orders
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?;
        truck_order.ambush = Some(true);
        truck_order.direction = Some(Direction::North);
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders.first_mut().fixture()?.ambush = Some(true);
        orders[0].direction = Some(Direction::North);
        set_path(&mut orders, "1", &[(3, 7), (3, 6)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        vehicle(&mut scenario, "1")?.board(UnitId::parse("4").fixture()?);
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders.first_mut().fixture()?.ambush = Some(true);
        orders[0].direction = Some(Direction::North);
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        vehicle(&mut scenario, "1")?.move_to(Coordinate::new(3, 7));
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders.first_mut().fixture()?.ambush = Some(true);
        orders[0].direction = Some(Direction::North);
        set_path(&mut orders, "4", &[(2, 7), (3, 7)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());

        Ok(())
    }

    fn set_path(orders: &mut [UnitOrderInput], id: &str, path: &[(i32, i32)]) -> TestResult<()> {
        orders
            .iter_mut()
            .find(|order| order.unit_id == id)
            .fixture()?
            .path = path
            .iter()
            .map(|&(x, y)| CoordinateInput { x, y })
            .collect();

        Ok(())
    }

    fn vehicle<'a>(scenario: &'a mut Scenario, id: &str) -> TestResult<&'a mut Unit> {
        Ok({
            scenario
                .units
                .iter_mut()
                .find(|unit| unit.id() == id)
                .fixture()?
        })
    }

    fn resolve_holds(scenario: &mut Scenario, turns: &mut Turns) -> TestResult<()> {
        let player1 = holds(scenario, PlayerNumber::Player1)?;
        let player2 = holds(scenario, PlayerNumber::Player2)?;
        let number = turns.number;
        turns
            .submit(scenario, PlayerNumber::Player1, number, player1)
            .fixture()?;
        turns
            .submit(scenario, PlayerNumber::Player2, number, player2)
            .fixture()?;

        Ok(())
    }

    fn resolve_orders(
        scenario: &mut Scenario,
        turns: &mut Turns,
        player1: Vec<UnitOrderInput>,
    ) -> TestResult<()> {
        let player2 = holds(scenario, PlayerNumber::Player2)?;
        let number = turns.number;
        turns
            .submit(scenario, PlayerNumber::Player1, number, player1)
            .fixture()?;
        turns
            .submit(scenario, PlayerNumber::Player2, number, player2)
            .fixture()?;

        Ok(())
    }

    #[test]
    fn two_units_board_then_ride_and_unload_without_walking_costs() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        let mut turns = Turns::default();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(3, 7), (2, 7)])?;
        set_path(&mut player1, "2", &[(3, 8), (2, 8), (2, 7)])?;
        resolve_orders(&mut scenario, &mut turns, player1)?;
        let truck = UnitId::parse("4").fixture()?;
        for id in ["1", "2"] {
            assert_eq!(vehicle(&mut scenario, id)?.carrier_id(), Some(truck));
            assert_eq!(
                scenario
                    .physical_position(
                        scenario
                            .units
                            .iter()
                            .find(|unit| unit.id() == id)
                            .fixture()?
                    )
                    .fixture()?,
                Coordinate::new(2, 7)
            );
        }
        assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 175);
        assert_eq!(vehicle(&mut scenario, "2")?.supplies().current(), 162);
        assert_eq!(
            turns
                .last_resolution
                .as_ref()
                .fixture()?
                .events
                .iter()
                .filter(|event| event.kind == TurnEventKind::Load)
                .count(),
            2
        );
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(2, 7), (2, 8), (1, 8)])?;
        resolve_orders(&mut scenario, &mut turns, player1)?;
        for id in ["1", "2"] {
            assert_eq!(
                scenario
                    .physical_position(
                        scenario
                            .units
                            .iter()
                            .find(|unit| unit.id() == id)
                            .fixture()?
                    )
                    .fixture()?,
                Coordinate::new(1, 8)
            );
        }
        assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 171);
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 232);
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(1, 8), (0, 8)])?;
        set_path(&mut player1, "2", &[(1, 8), (1, 7)])?;
        resolve_orders(&mut scenario, &mut turns, player1)?;
        assert_eq!(vehicle(&mut scenario, "1")?.carrier_id(), None);
        assert_eq!(vehicle(&mut scenario, "2")?.carrier_id(), None);
        assert_eq!(
            scenario
                .physical_position(
                    scenario
                        .units
                        .iter()
                        .find(|unit| unit.id() == "1")
                        .fixture()?
                )
                .fixture()?,
            Coordinate::new(0, 8)
        );
        assert_eq!(
            scenario
                .physical_position(
                    scenario
                        .units
                        .iter()
                        .find(|unit| unit.id() == "2")
                        .fixture()?
                )
                .fixture()?,
            Coordinate::new(1, 7)
        );
        assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 154);

        Ok(())
    }

    #[test]
    fn dismounted_infantry_gets_a_fresh_order_after_truck_movement() -> TestResult<()> {
        let advance = [(0, 8), (0, 9), (0, 10)].as_slice();
        let in_place = [(0, 8)].as_slice();
        for (action, path) in [
            (UnitOrderKind::Move, advance),
            (UnitOrderKind::AttackMove, advance),
            (UnitOrderKind::AttackMove, in_place),
            (UnitOrderKind::StandGround, in_place),
            (UnitOrderKind::Hold, in_place),
        ] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            let truck = UnitId::parse("4").fixture()?;
            let infantry_id = UnitId::parse("1").fixture()?;
            vehicle(&mut scenario, "1")?.board(truck);
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "4", &[(2, 7), (2, 8), (1, 8)])?;
            orders
                .iter_mut()
                .find(|order| order.unit_id == "4")
                .fixture()?
                .unloads = Some(vec![UnloadOrderInput {
                unit_id: "1".into(),
                destination: CoordinateInput { x: 0, y: 8 },
            }]);
            let moving = path.len() > 1;
            let attacking = action == UnitOrderKind::AttackMove;
            set_path(&mut orders, "1", path)?;
            let passenger = orders
                .iter_mut()
                .find(|order| order.unit_id == "1")
                .fixture()?;
            if attacking {
                passenger.attack_move = Some(true);
                passenger.direction = Some(Direction::South);
                let target = Coordinate::new(0, if moving { 11 } else { 9 });
                vehicle(&mut scenario, "6")?.move_to(target);
            } else if action == UnitOrderKind::StandGround {
                passenger.direction = Some(Direction::South);
                passenger.stand_ground = Some(true);
            }
            // Reversing the wire order must not change validation dependencies.
            orders.reverse();
            let mut turns = Turns::default();
            resolve_orders(&mut scenario, &mut turns, orders)?;
            let infantry = vehicle(&mut scenario, "1")?;
            assert_eq!(
                infantry.board_position(),
                Some(Coordinate::new(0, if moving { 10 } else { 8 }))
            );
            assert_eq!(infantry.carrier_id(), None);
            let ready = attacking || action == UnitOrderKind::StandGround;
            let expected = 192
                - 13
                - 4
                - if moving { 26 } else { 0 }
                - if ready { 4 } else { 0 }
                - if attacking { 4 } else { 0 };
            assert_eq!(
                infantry.supplies().current(),
                expected,
                "{action:?} {path:?}"
            );
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let unload = resolution
                .events
                .iter()
                .position(|event| {
                    event.unit_id == infantry_id && event.kind == TurnEventKind::Unload
                })
                .fixture()?;
            assert!(
                resolution
                    .events
                    .iter()
                    .skip(unload + 1)
                    .any(|event| event.unit_id == infantry_id)
            );
            if attacking {
                assert!(
                    resolution
                        .frames
                        .iter()
                        .flat_map(|frame| &frame.shots)
                        .any(|shot| shot.attacker.unit_id() == infantry_id)
                );
            }
        }
        Ok(())
    }

    fn infantry_dismount_fixture() -> TestResult<Scenario> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.map = Map::new(17, 17, Terrain::Plain, BTreeMap::new()).fixture()?;
        scenario.buildings.clear();
        let truck = UnitId::parse("4").fixture()?;
        vehicle(&mut scenario, "1")?.board(truck);
        Ok(scenario)
    }

    fn infantry_dismount_inputs(scenario: &Scenario) -> TestResult<Vec<UnitOrderInput>> {
        let mut orders = holds(scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "4", &[(2, 7), (2, 8), (1, 8)])?;
        orders
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .unloads = Some(vec![UnloadOrderInput {
            unit_id: "1".into(),
            destination: CoordinateInput { x: 0, y: 8 },
        }]);
        set_path(&mut orders, "1", &[(0, 8), (0, 9)])?;
        Ok(orders)
    }

    fn following_infantry() -> TestResult<(Scenario, Vec<UnitOrderInput>)> {
        let mut scenario = infantry_dismount_fixture()?;
        let truck = UnitId::parse("4").fixture()?;
        let follower = vehicle(&mut scenario, "2")?;
        follower.board(truck);
        let exit = UnloadOrderInput::new(follower.unit_id(), Coordinate::new(1, 7));
        let mut orders = infantry_dismount_inputs(&scenario)?;
        orders
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .unloads
            .as_mut()
            .fixture()?
            .push(exit);
        set_path(&mut orders, "2", &[(1, 7), (0, 7), (0, 8)])?;
        Ok((scenario, orders))
    }

    #[test]
    fn dismounted_infantry_can_move_onto_a_vacated_exit() -> TestResult<()> {
        let (mut scenario, mut orders) = following_infantry()?;
        // Check both submission orders, including the follower before the departure.
        validate(&scenario, PlayerNumber::Player1, orders.clone())?;
        orders.reverse();
        resolve_orders(&mut scenario, &mut Turns::default(), orders)?;
        assert_eq!(
            vehicle(&mut scenario, "1")?.board_position(),
            Some(Coordinate::new(0, 9))
        );
        assert_eq!(
            vehicle(&mut scenario, "2")?.board_position(),
            Some(Coordinate::new(0, 8))
        );
        Ok(())
    }

    #[test]
    fn an_interrupted_dismount_move_keeps_the_follower_off_the_exit() -> TestResult<()> {
        let (mut scenario, orders) = following_infantry()?;
        vehicle(&mut scenario, "6")?.move_to(Coordinate::new(0, 9));
        resolve_orders(&mut scenario, &mut Turns::default(), orders)?;
        assert_eq!(
            vehicle(&mut scenario, "1")?.board_position(),
            Some(Coordinate::new(0, 8))
        );
        assert_eq!(
            vehicle(&mut scenario, "2")?.board_position(),
            Some(Coordinate::new(0, 7))
        );
        Ok(())
    }

    #[test]
    fn dismount_exits_must_be_free_at_unload_and_at_arrival() -> TestResult<()> {
        let (scenario, orders) = following_infantry()?;
        let mut holding = orders.clone();
        set_path(&mut holding, "1", &[(0, 8)])?;
        let mut same_destination = orders;
        set_path(&mut same_destination, "1", &[(0, 8), (0, 7)])?;
        set_path(&mut same_destination, "2", &[(1, 7), (0, 7)])?;
        let mut early_arrival = infantry_dismount_inputs(&scenario)?;
        set_path(&mut early_arrival, "5", &[(2, 9), (1, 9), (0, 9), (0, 8)])?;
        for conflict in [holding, same_destination, early_arrival] {
            assert_eq!(
                validate(&scenario, PlayerNumber::Player1, conflict).err(),
                Some("units must have different destinations.")
            );
        }
        Ok(())
    }

    #[test]
    fn passenger_exit_frees_depot_freight_space_unless_blocked() -> TestResult<()> {
        for moving in [false, true] {
            for blocked in [false, true] {
                for kind in [BuildingKind::Supply, BuildingKind::Fuel] {
                    let depot = Building::new(kind, Coordinate::new(1, 8), None);
                    let mut scenario = infantry_dismount_fixture()?;
                    scenario.buildings.push(depot);
                    if blocked {
                        let exit = Coordinate::new(0, 8);
                        scenario.map = Map::new(
                            17,
                            17,
                            Terrain::Plain,
                            BTreeMap::from([(exit, Terrain::Forest)]),
                        )
                        .fixture()?;
                        vehicle(&mut scenario, "6")?.move_to(exit);
                    }
                    let mut orders = infantry_dismount_inputs(&scenario)?;
                    if !moving {
                        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(1, 8));
                        set_path(&mut orders, "4", &[(1, 8)])?;
                    }
                    orders
                        .iter_mut()
                        .find(|order| order.unit_id == "4")
                        .fixture()?
                        .load_crates = Some(2);
                    let mut turns = Turns::default();
                    resolve_orders(&mut scenario, &mut turns, orders)?;
                    let truck = vehicle(&mut scenario, "4")?;
                    assert_eq!(truck.supply_cargo.len(), if blocked { 1 } else { 2 });
                    assert!(
                        truck
                            .supply_cargo
                            .iter()
                            .all(|cargo| Some(cargo.kind) == kind.resource_kind())
                    );
                    assert_eq!(
                        vehicle(&mut scenario, "1")?.carrier_id(),
                        if blocked { UnitId::parse("4") } else { None }
                    );
                    assert_eq!(
                        supplies::occupied_berths(
                            &scenario,
                            scenario
                                .units
                                .iter()
                                .find(|unit| unit.id() == "4")
                                .fixture()?
                        ),
                        2
                    );
                }
            }
        }
        Ok(())
    }

    #[test]
    fn passengers_can_ambush_only_from_the_turn_after_unloading() -> TestResult<()> {
        for id in ["1", "12"] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            let truck = UnitId::parse("4").fixture()?;
            let passenger = vehicle(&mut scenario, id)?;
            passenger.board(truck);
            let exit = Coordinate::new(1, 7);
            let unload = UnloadOrderInput::new(passenger.unit_id(), exit);
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            orders
                .iter_mut()
                .find(|order| order.unit_id == "4")
                .fixture()?
                .unloads = Some(vec![unload]);

            let ambush_at_exit = |inputs: &mut [UnitOrderInput]| -> TestResult<()> {
                set_path(inputs, id, &[(exit.x(), exit.y())])?;
                let order = inputs
                    .iter_mut()
                    .find(|order| order.unit_id == id)
                    .fixture()?;
                order.ambush = Some(true);
                order.direction = Some(Direction::North);
                Ok(())
            };
            let mut ambushing = orders.clone();
            ambush_at_exit(&mut ambushing)?;
            let mut turns = Turns::default();
            assert!(
                turns
                    .submit(&mut scenario, PlayerNumber::Player1, 1, ambushing)
                    .is_err()
            );
            resolve_orders(&mut scenario, &mut turns, orders)?;
            assert_eq!(vehicle(&mut scenario, id)?.board_position(), Some(exit));

            let mut next = holds(&scenario, PlayerNumber::Player1)?;
            ambush_at_exit(&mut next)?;
            resolve_orders(&mut scenario, &mut turns, next)?;
        }
        Ok(())
    }

    #[test]
    fn dismount_orders_reserve_unloading_cost_and_require_the_assigned_exit() -> TestResult<()> {
        let mut scenario = infantry_dismount_fixture()?;
        let infantry = vehicle(&mut scenario, "1")?;
        infantry.set_supplies_for_test(37);
        let mut orders = infantry_dismount_inputs(&scenario)?;
        let order = orders
            .iter_mut()
            .find(|order| order.unit_id == "1")
            .fixture()?;
        order.attack_move = Some(true);
        order.direction = Some(Direction::South);
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, orders).err(),
            Some("not enough supplies to attack move.")
        );
        vehicle(&mut scenario, "1")?.receive_supplies(1);
        let mut orders = infantry_dismount_inputs(&scenario)?;
        let order = orders
            .iter_mut()
            .find(|order| order.unit_id == "1")
            .fixture()?;
        order.attack_move = Some(true);
        order.direction = Some(Direction::South);
        validate(&scenario, PlayerNumber::Player1, orders)?;
        let mut orders = infantry_dismount_inputs(&scenario)?;
        set_path(&mut orders, "1", &[(0, 9), (0, 10)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        let mut orders = infantry_dismount_inputs(&scenario)?;
        orders
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .unloads = None;
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        Ok(())
    }

    #[test]
    fn blocked_transport_or_concealed_exit_cancels_the_dismount_order() -> TestResult<()> {
        for blocked_truck in [true, false] {
            let mut scenario = infantry_dismount_fixture()?;
            let blocked = if blocked_truck {
                Coordinate::new(2, 8)
            } else {
                Coordinate::new(0, 8)
            };
            scenario.map = Map::new(
                17,
                17,
                Terrain::Plain,
                BTreeMap::from([(blocked, Terrain::Forest)]),
            )
            .fixture()?;
            vehicle(&mut scenario, "6")?.move_to(blocked);
            let orders = infantry_dismount_inputs(&scenario)?;
            let mut turns = Turns::default();
            resolve_orders(&mut scenario, &mut turns, orders)?;
            let infantry = vehicle(&mut scenario, "1")?;
            assert_eq!(infantry.carrier_id(), UnitId::parse("4"));
            assert_eq!(infantry.supplies().current(), 188);
        }
        Ok(())
    }

    #[test]
    fn completed_attack_move_can_fire_on_a_dismount_collision() -> TestResult<()> {
        let mut scenario = infantry_dismount_fixture()?;
        vehicle(&mut scenario, "14")?.move_to(Coordinate::new(0, 10));
        let own = infantry_dismount_inputs(&scenario)?;
        let mut enemy = holds(&scenario, PlayerNumber::Player2)?;
        set_path(&mut enemy, "14", &[(0, 10), (0, 9)])?;
        let tank = enemy
            .iter_mut()
            .find(|order| order.unit_id == "14")
            .fixture()?;
        tank.attack_move = Some(true);
        tank.direction = Some(Direction::North);
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, own)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, enemy)?;
        let frames = &turns.last_resolution.as_ref().fixture()?.frames;
        let collision = frames
            .iter()
            .position(|frame| !frame.collisions.is_empty())
            .fixture()?;
        let volley = frames.get(collision + 1).fixture()?;
        let [shot] = volley.shots.as_slice() else {
            return Err("expected the tank to engage the dismounted infantry".into());
        };
        assert_eq!(shot.kind, CombatKind::AttackMove);
        assert_eq!(shot.attacker.id(), "14");
        assert_eq!(shot.target.id(), "1");
        Ok(())
    }

    #[test]
    fn ambush_on_unloading_stops_the_follow_up_attack_move() -> TestResult<()> {
        for attacker in ["6", "14"] {
            let mut scenario = infantry_dismount_fixture()?;
            vehicle(&mut scenario, attacker)?.move_to(Coordinate::new(0, 9));
            let mut own = infantry_dismount_inputs(&scenario)?;
            let infantry = own
                .iter_mut()
                .find(|order| order.unit_id == "1")
                .fixture()?;
            infantry.attack_move = Some(true);
            infantry.direction = Some(Direction::South);
            let mut enemy = holds(&scenario, PlayerNumber::Player2)?;
            let ambusher = enemy
                .iter_mut()
                .find(|order| order.unit_id == attacker)
                .fixture()?;
            ambusher.ambush = Some(true);
            ambusher.direction = Some(Direction::North);
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, own)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, enemy)?;
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let shots: Vec<_> = resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .collect();
            let [ambush] = shots.as_slice() else {
                return Err("expected only the ambush at the unload square".into());
            };
            assert_eq!(ambush.kind, CombatKind::Ambush);
            assert_eq!(ambush.attacker.id(), attacker);
            assert_eq!(ambush.target.id(), "1");
            assert_eq!(ambush.destination, Coordinate::new(0, 8));
            if attacker == "14" {
                assert!(!scenario.units.iter().any(|unit| unit.id() == "1"));
            } else {
                assert_eq!(
                    vehicle(&mut scenario, "1")?.board_position(),
                    Some(Coordinate::new(0, 8))
                );
            }
        }
        Ok(())
    }

    #[test]
    fn dismount_movement_retracts_interrupted_allied_passage() -> TestResult<()> {
        let mut scenario = infantry_dismount_fixture()?;
        vehicle(&mut scenario, "2")?.move_to(Coordinate::new(0, 9));
        vehicle(&mut scenario, "6")?.move_to(Coordinate::new(0, 10));
        scenario.map = Map::new(
            17,
            17,
            Terrain::Plain,
            BTreeMap::from([(Coordinate::new(0, 10), Terrain::Forest)]),
        )
        .fixture()?;
        let mut orders = infantry_dismount_inputs(&scenario)?;
        set_path(&mut orders, "1", &[(0, 8), (0, 9), (0, 10)])?;
        let mut turns = Turns::default();
        resolve_orders(&mut scenario, &mut turns, orders)?;
        assert_eq!(
            vehicle(&mut scenario, "1")?.board_position(),
            Some(Coordinate::new(0, 8))
        );
        assert_eq!(
            vehicle(&mut scenario, "2")?.board_position(),
            Some(Coordinate::new(0, 9))
        );
        assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 175);
        Ok(())
    }

    #[test]
    fn dismount_movement_retracts_before_an_interrupted_truck() -> TestResult<()> {
        for freight in 0..=2 {
            let mut scenario = infantry_dismount_fixture()?;
            scenario.map = Map::new(
                17,
                17,
                Terrain::Plain,
                BTreeMap::from([(Coordinate::new(0, 11), Terrain::Forest)]),
            )
            .fixture()?;
            let truck = vehicle(&mut scenario, "5")?;
            truck.move_to(Coordinate::new(0, 9));
            truck.supply_cargo = vec![supplies::CargoStock::new(ResourceKind::Fuel, 256); freight];
            vehicle(&mut scenario, "6")?.move_to(Coordinate::new(0, 11));
            let mut orders = infantry_dismount_inputs(&scenario)?;
            set_path(&mut orders, "5", &[(0, 9), (0, 10), (0, 11)])?;
            set_path(&mut orders, "1", &[(0, 8), (0, 9), (0, 10)])?;
            let mut turns = Turns::default();
            resolve_orders(&mut scenario, &mut turns, orders)?;
            let infantry = vehicle(&mut scenario, "1")?;
            let infantry_id = infantry.unit_id();
            assert_eq!(infantry.board_position(), Some(Coordinate::new(0, 9)));
            assert_eq!(infantry.carrier_id(), None);
            assert_eq!(infantry.supplies().current(), 162);
            assert_eq!(
                vehicle(&mut scenario, "5")?.board_position(),
                Some(Coordinate::new(0, 10))
            );
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let movement = resolution
                .events
                .iter()
                .find(|event| {
                    event.unit_id == infantry_id && event.kind == TurnEventKind::MovementStopped
                })
                .fixture()?;
            assert_eq!(
                movement.path,
                vec![Coordinate::new(0, 8), Coordinate::new(0, 9)]
            );
        }
        Ok(())
    }

    #[test]
    fn truck_moves_then_unloads_selected_passengers_at_chosen_squares() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut turns = Turns::default();
        let truck = UnitId::parse("4").fixture()?;
        vehicle(&mut scenario, "1")?.board(truck);
        vehicle(&mut scenario, "2")?.board(truck);
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "4", &[(2, 7), (2, 8), (1, 8)])?;
        orders
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .unloads = Some(vec![UnloadOrderInput {
            unit_id: "1".into(),
            destination: CoordinateInput { x: 0, y: 8 },
        }]);
        resolve_orders(&mut scenario, &mut turns, orders)?;
        assert_eq!(
            vehicle(&mut scenario, "1")?.board_position(),
            Some(Coordinate::new(0, 8))
        );
        assert_eq!(vehicle(&mut scenario, "2")?.carrier_id(), Some(truck));
        assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 175);
        assert_eq!(vehicle(&mut scenario, "2")?.supplies().current(), 188);
        let events = &turns.last_resolution.as_ref().fixture()?.events;
        let movement_index = events
            .iter()
            .position(|event| event.unit_id == truck)
            .fixture()?;
        let unload_index = events
            .iter()
            .position(|event| event.kind == TurnEventKind::Unload)
            .fixture()?;
        assert!(unload_index > movement_index);
        assert_eq!(
            events[unload_index].path,
            vec![Coordinate::new(1, 8), Coordinate::new(0, 8)]
        );

        Ok(())
    }

    #[test]
    fn truck_unloads_validate_cargo_adjacency_and_reserved_destinations() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let truck = UnitId::parse("4").fixture()?;
        vehicle(&mut scenario, "1")?.board(truck);
        vehicle(&mut scenario, "2")?.board(truck);
        for (passenger, x, y) in [("3", 1, 8), ("1", 0, 8), ("1", 2, 9)] {
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "4", &[(2, 7), (2, 8)])?;
            orders
                .iter_mut()
                .find(|order| order.unit_id == "4")
                .fixture()?
                .unloads = Some(vec![UnloadOrderInput {
                unit_id: passenger.into(),
                destination: CoordinateInput { x, y },
            }]);
            if passenger == "1" && x == 2 {
                // Two passengers cannot share one exit.
                orders
                    .iter_mut()
                    .find(|order| order.unit_id == "4")
                    .fixture()?
                    .unloads
                    .as_mut()
                    .fixture()?
                    .push(UnloadOrderInput {
                        unit_id: "2".into(),
                        destination: CoordinateInput { x, y },
                    });
            }
            assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        }

        Ok(())
    }

    #[test]
    fn visible_enemy_unload_exits_still_reject_the_draft_atomically() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.map = Map::from_ascii("...\n...\n...").fixture()?;
        scenario
            .units
            .retain(|unit| ["1", "4", "6"].contains(&unit.id().as_str()));
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(1, 0));
        vehicle(&mut scenario, "1")?.board(UnitId::parse("4").fixture()?);
        vehicle(&mut scenario, "6")?.move_to(Coordinate::new(1, 1));
        let mut own = holds(&scenario, PlayerNumber::Player1)?;
        own.iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .unloads = Some(vec![UnloadOrderInput {
            unit_id: "1".into(),
            destination: CoordinateInput { x: 1, y: 1 },
        }]);
        let mut turns = Turns::default();
        assert_eq!(
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, own),
            Err("unloading requires an empty affordable adjacent square.")
        );
        assert!(turns.plans[0].is_none());
        assert_eq!(turns.number, 1);
        assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 192);

        Ok(())
    }

    #[test]
    fn concealed_unload_exits_accept_orders_and_resolve_against_actual_occupancy() -> TestResult<()>
    {
        for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let (passenger_id, truck_id, enemy_id) = if player_number == PlayerNumber::Player1 {
                ("1", "4", "6")
            } else {
                ("6", "9", "1")
            };
            let opponent = player_number.opponent();
            for first in [player_number, opponent] {
                for moving_truck in [false, true] {
                    for direct_unload in [false, true] {
                        if moving_truck && direct_unload {
                            continue;
                        }
                        for enemy_leaves in [false, true] {
                            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                            scenario.map = Map::from_ascii("...\n.#.\n...").fixture()?;
                            scenario.units.retain(|unit| {
                                [passenger_id, truck_id, enemy_id].contains(&unit.id().as_str())
                            });
                            let truck_origin = if moving_truck {
                                Coordinate::new(0, 0)
                            } else {
                                Coordinate::new(1, 0)
                            };
                            vehicle(&mut scenario, truck_id)?.move_to(truck_origin);
                            vehicle(&mut scenario, passenger_id)?
                                .board(UnitId::parse(truck_id).fixture()?);
                            vehicle(&mut scenario, enemy_id)?.move_to(Coordinate::new(1, 1));
                            let mut own = holds(&scenario, player_number)?;
                            if moving_truck {
                                set_path(&mut own, truck_id, &[(0, 0), (1, 0)])?;
                            }
                            if direct_unload {
                                set_path(&mut own, passenger_id, &[(1, 0), (1, 1)])?;
                            } else {
                                own.iter_mut()
                                    .find(|order| order.unit_id == truck_id)
                                    .fixture()?
                                    .unloads = Some(vec![UnloadOrderInput {
                                    unit_id: passenger_id.into(),
                                    destination: CoordinateInput { x: 1, y: 1 },
                                }]);
                            }
                            // A hidden blocker must not change submission acceptance.
                            let mut opposing = holds(&scenario, opponent)?;
                            if enemy_leaves {
                                set_path(&mut opposing, enemy_id, &[(1, 1), (2, 1)])?;
                            }
                            let submissions = if first == player_number {
                                [(player_number, own), (opponent, opposing)]
                            } else {
                                [(opponent, opposing), (player_number, own)]
                            };
                            let mut turns = Turns::default();
                            for (owner, orders) in submissions {
                                turns.submit(&mut scenario, owner, 1, orders).fixture()?;
                            }
                            assert_eq!(turns.number, 2);
                            assert_eq!(
                                vehicle(&mut scenario, truck_id)?.board_position(),
                                Some(Coordinate::new(1, 0))
                            );
                            assert_eq!(
                                vehicle(&mut scenario, truck_id)?.fuel().fixture()?.current,
                                if moving_truck { 246 } else { 256 }
                            );
                            let passenger = vehicle(&mut scenario, passenger_id)?;
                            if enemy_leaves {
                                assert_eq!(passenger.board_position(), Some(Coordinate::new(1, 1)));
                                assert_eq!(
                                    passenger.supplies().current(),
                                    188 - passenger.supplies().movement_per_tile()
                                        - passenger.supplies().rough_terrain_surcharge()
                                );
                            } else {
                                assert_eq!(passenger.carrier_id(), UnitId::parse(truck_id));
                                assert_eq!(passenger.supplies().current(), 188);
                                let visible =
                                    crate::visibility::visible_tiles(&scenario, player_number);
                                let projected = crate::visibility::observed_resolution(
                                    &scenario,
                                    player_number,
                                    &visible,
                                    turns.last_resolution.as_ref().fixture()?,
                                );
                                assert!(projected.frames.iter().all(|frame| {
                                    frame
                                        .units
                                        .iter()
                                        .all(|unit| unit.player_number() == player_number)
                                }));
                            }
                        }
                    }
                }
            }
        }

        Ok(())
    }

    #[test]
    fn blocked_truck_and_occupied_exit_keep_passengers_aboard() -> TestResult<()> {
        for block_truck in [false, true] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            let mut turns = Turns::default();
            let truck = UnitId::parse("4").fixture()?;
            vehicle(&mut scenario, "1")?.board(truck);
            vehicle(&mut scenario, "6")?.move_to(Coordinate::new(0, 9));
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "4", &[(2, 7), (2, 8), (1, 8)])?;
            orders
                .iter_mut()
                .find(|order| order.unit_id == "4")
                .fixture()?
                .unloads = Some(vec![UnloadOrderInput {
                unit_id: "1".into(),
                destination: CoordinateInput { x: 0, y: 8 },
            }]);
            let mut opponent = holds(&scenario, PlayerNumber::Player2)?;
            if block_truck {
                set_path(&mut opponent, "6", &[(0, 9), (1, 9), (1, 8)])?;
            } else {
                set_path(&mut opponent, "6", &[(0, 9), (0, 8)])?;
            }
            turns
                .submit(&mut scenario, PlayerNumber::Player1, 1, orders)
                .fixture()?;
            turns
                .submit(&mut scenario, PlayerNumber::Player2, 1, opponent)
                .fixture()?;
            assert_eq!(vehicle(&mut scenario, "1")?.carrier_id(), Some(truck));
            assert!(
                !turns
                    .last_resolution
                    .as_ref()
                    .fixture()?
                    .events
                    .iter()
                    .any(|event| event.kind == TurnEventKind::Unload)
            );
        }

        Ok(())
    }

    #[test]
    fn trucks_collect_field_guns_and_can_fill_the_second_berth() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut turns = Turns::default();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(2, 7), (3, 7), (4, 7)])?;
        resolve_orders(&mut scenario, &mut turns, player1)?;
        assert_eq!(
            vehicle(&mut scenario, "12")?.carrier_id(),
            UnitId::parse("4")
        );
        assert_eq!(vehicle(&mut scenario, "12")?.supplies().current(), 508);
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(4, 7), (3, 7)])?;
        resolve_orders(&mut scenario, &mut turns, player1)?;
        assert_eq!(
            vehicle(&mut scenario, "1")?.carrier_id(),
            UnitId::parse("4")
        );
        assert_eq!(
            scenario
                .physical_position(
                    scenario
                        .units
                        .iter()
                        .find(|unit| unit.id() == "12")
                        .fixture()?
                )
                .fixture()?,
            Coordinate::new(3, 7)
        );
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "2", &[(3, 8), (3, 7)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, player1).is_err());

        Ok(())
    }

    #[test]
    fn transport_rejects_overcapacity_tanks_moving_receivers_and_invalid_unloads() -> TestResult<()>
    {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        vehicle(&mut scenario, "3")?.move_to(Coordinate::new(2, 6));
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(3, 7), (2, 7)])?;
        set_path(&mut player1, "2", &[(3, 8), (2, 8), (2, 7)])?;
        set_path(&mut player1, "3", &[(2, 6), (2, 7)])?;
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, player1)
                .err()
                .fixture()?,
            "the truck has no room for another unit."
        );
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(2, 7), (3, 7), (4, 7), (4, 8)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, player1).is_err());
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(3, 7), (2, 7)])?;
        set_path(&mut player1, "4", &[(2, 7), (2, 8)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, player1).is_ok());
        vehicle(&mut scenario, "1")?.board(UnitId::parse("4").fixture()?);

        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(2, 7), (1, 7), (0, 7)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, player1).is_err());
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(2, 7), (1, 7)])?;
        set_path(&mut player1, "4", &[(2, 7), (2, 8)])?;
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, player1)
                .err()
                .fixture()?,
            "the truck must hold while unloading."
        );
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(2, 7), (2, 6)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, player1).is_err());

        Ok(())
    }

    #[test]
    fn infantry_march_range_without_resupply() -> TestResult<()> {
        for (terrain, distance, remaining) in
            [(map::Terrain::Plain, 12, 12), (map::Terrain::Forest, 10, 2)]
        {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::new(16, 1, terrain, BTreeMap::new()).fixture()?;
            scenario.buildings.clear();
            scenario
                .units
                .retain(|unit| unit.id() == "1" || unit.id() == "6");
            vehicle(&mut scenario, "1")?.move_to(Coordinate::new(0, 0));
            vehicle(&mut scenario, "6")?.move_to(Coordinate::new(15, 0));

            let mut turns = Turns::default();
            let player = PlayerNumber::Player1;
            for x in (0..distance).step_by(2) {
                let mut orders = holds(&scenario, player)?;
                set_path(&mut orders, "1", &[(x, 0), (x + 1, 0), (x + 2, 0)])?;
                resolve_orders(&mut scenario, &mut turns, orders)?;
            }
            let infantry = vehicle(&mut scenario, "1")?;
            assert_eq!(infantry.supplies().current(), remaining);
            let mut orders = holds(&scenario, player)?;
            set_path(&mut orders, "1", &[(distance, 0), (distance + 1, 0)])?;
            assert_eq!(
                validate(&scenario, player, orders).err(),
                Some("movement exceeds supplies available after upkeep.")
            );
        }
        Ok(())
    }

    #[test]
    fn supplies_charge_upkeep_once_and_walking_movement_only() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        let mut turns = Turns::default();
        for unit in &mut scenario.units {
            let supplies = match unit.kind() {
                UnitKind::Infantry => 30,
                UnitKind::FieldGun => 28,
                UnitKind::Tank => 20,
                UnitKind::Truck => 12,
            };
            unit.set_supplies_for_test(supplies);
        }
        let number = turns.number;
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(3, 7), (3, 6), (4, 6)])?;
        set_path(&mut player1, "13", &[(4, 9), (4, 10)])?;
        set_path(&mut player1, "4", &[(2, 7), (2, 6)])?;
        set_path(&mut player1, "11", &[(4, 8), (5, 8)])?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, number, player1)
            .fixture()?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, number, vec![])
            .fixture()?;
        assert!(scenario.units.iter().all(|unit| unit.supplies().current()
            == match unit.kind() {
                UnitKind::Infantry => 30,
                UnitKind::FieldGun => 28,
                UnitKind::Tank => 20,
                UnitKind::Truck => 12,
            }));
        let player2 = holds(&scenario, PlayerNumber::Player2)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, number, player2)
            .fixture()?;
        assert!(scenario.units.iter().any(|unit| unit.id() == "1"));
        let resolution = turns.last_resolution.as_ref().fixture()?;
        let exhaustion_frame = resolution.frames.last().fixture()?;
        let exhausted = exhaustion_frame
            .units
            .iter()
            .find(|unit| unit.id() == "1")
            .fixture()?;
        assert_eq!(exhausted.supplies().current(), 0);
        assert_eq!(resolution.frames.last().fixture()?.duration_ms, 180);
        let visible = crate::visibility::visible_tiles(&scenario, PlayerNumber::Player1);
        let observed = crate::visibility::observed_resolution(
            &scenario,
            PlayerNumber::Player1,
            &visible,
            resolution,
        );
        assert!(
            observed
                .events
                .iter()
                .any(|event| event.unit_id == exhausted.unit_id())
        );
        assert!(
            observed
                .frames
                .last()
                .fixture()?
                .units
                .iter()
                .any(|unit| unit.id() == "1")
        );
        assert!(
            observed
                .frames
                .iter()
                .all(|frame| !frame.units.iter().any(|unit| unit.id() == "6"))
        );
        for id in ["2", "6"] {
            assert_eq!(vehicle(&mut scenario, id)?.supplies().current(), 26);
        }
        // The gun spends 24 walking supplies and 4 upkeep, exhausting its 28.
        assert!(scenario.units.iter().any(|unit| unit.id() == "13"));
        assert!(
            resolution
                .frames
                .iter()
                .all(|frame| frame.losses.is_empty())
        );
        assert!(!exhausted.destroyed());
        assert_eq!(vehicle(&mut scenario, "4")?.supplies().current(), 8);
        assert_eq!(vehicle(&mut scenario, "11")?.supplies().current(), 16);
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 248);
        assert_eq!(vehicle(&mut scenario, "11")?.fuel().fixture()?.current, 491);

        Ok(())
    }

    #[test]
    fn tank_movement_spends_fuel_without_movement_supplies() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        vehicle(&mut scenario, "11")?.set_supplies_for_test(5);
        let mut turns = Turns::default();
        let number = turns.number;
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "11", &[(4, 8), (5, 8)])?;
        let player2 = holds(&scenario, PlayerNumber::Player2)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, number, player1)
            .fixture()?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, number, player2)
            .fixture()?;
        let tank = vehicle(&mut scenario, "11")?;
        assert_eq!(tank.board_position(), Some(Coordinate::new(5, 8)));
        assert_eq!(tank.supplies().current(), 1);
        assert_eq!(tank.fuel().fixture()?.current, 491);

        Ok(())
    }

    #[test]
    fn supplies_reserve_upkeep_reject_movement_and_die_after_exhaustion() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        let mut turns = Turns::default();
        for unit in &mut scenario.units {
            unit.set_supplies_for_test(8);
        }
        resolve_holds(&mut scenario, &mut turns)?;
        let number = turns.number;
        for (id, path) in [("1", vec![(3, 7), (3, 6)]), ("12", vec![(4, 7), (4, 6)])] {
            let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut player1, id, &path)?;
            assert_eq!(
                turns.submit(&mut scenario, PlayerNumber::Player1, number, player1),
                Err("movement exceeds supplies available after upkeep.")
            );
            assert!(turns.plans[0].is_none());
            assert_eq!(vehicle(&mut scenario, id)?.supplies().current(), 4);
        }
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(turns.outcome, None);
        assert!(scenario.units.iter().all(|unit| !unit.destroyed()));
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(turns.outcome, None);
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(turns.outcome, Some(GameOutcome::Draw));
        assert!(scenario.units.is_empty());
        assert!(
            turns
                .last_resolution
                .as_ref()
                .fixture()?
                .frames
                .last()
                .fixture()?
                .units
                .is_empty()
        );

        Ok(())
    }

    #[test]
    fn friendly_city_supplies_the_final_occupant_once_per_turn() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let mut turns = Turns::default();
        let owner = PlayerNumber::Player2;
        let city = Coordinate::new(8, 1);
        scenario
            .buildings
            .push(Building::new(BuildingKind::City, city, Some(owner)));
        let infantry = scenario.units.last_mut().fixture()?;
        let id = infantry.id();
        infantry.set_supplies_for_test(20);
        let mut orders = holds(&scenario, owner)?;
        set_path(&mut orders, &id, &[(9, 1), (8, 1)])?;
        let other = holds(&scenario, owner.opponent())?;
        turns.submit(&mut scenario, owner, 1, orders)?;
        assert_eq!(scenario.units.last().fixture()?.supplies().current(), 20);
        turns.submit(&mut scenario, owner.opponent(), 1, other)?;

        // Walking costs 13. The city adds 1 before the normal 4 upkeep.
        for (turn, expected, spending) in [(1, 4, 17), (2, 1, 4)] {
            if turn == 2 {
                resolve_holds(&mut scenario, &mut turns)?;
            }
            let infantry = scenario.units.last().fixture()?;
            assert_eq!(infantry.board_position(), Some(city));
            assert_eq!(infantry.supplies().current(), expected);
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let settled = resolution.frames.last().fixture()?;
            assert_eq!(
                settled.units.last().fixture()?.supplies(),
                infantry.supplies()
            );
            let report = resolution
                .reports
                .iter()
                .find(|report| report.player_number == owner)
                .fixture()?;
            assert_eq!(report.supplies_consumed, spending);
        }
        Ok(())
    }

    #[test]
    fn depots_replenish_supplies_before_upkeep() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(14, 8));
        vehicle(&mut scenario, "9")?.move_to(Coordinate::new(2, 8));
        vehicle(&mut scenario, "5")?.move_to(Coordinate::new(8, 8));
        for id in ["4", "5", "9"] {
            vehicle(&mut scenario, id)?.set_supplies_for_test(4);
        }
        let mut turns = Turns::default();
        resolve_holds(&mut scenario, &mut turns)?;
        for id in ["4", "5", "9"] {
            assert_eq!(vehicle(&mut scenario, id)?.supplies().current(), 92);
        }
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(2, 8));
        vehicle(&mut scenario, "9")?.move_to(Coordinate::new(14, 8));
        resolve_holds(&mut scenario, &mut turns)?;
        for id in ["4", "9"] {
            assert_eq!(vehicle(&mut scenario, id)?.supplies().current(), 92);
        }
        assert_eq!(vehicle(&mut scenario, "5")?.supplies().current(), 92);

        Ok(())
    }

    #[test]
    fn walking_encounters_charge_only_traversed_tiles() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        vehicle(&mut scenario, "6")?.move_to(Coordinate::new(5, 6));
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        let mut player2 = holds(&scenario, PlayerNumber::Player2)?;
        set_path(&mut player1, "1", &[(3, 7), (3, 6), (4, 6)])?;
        set_path(&mut player2, "6", &[(5, 6), (4, 6)])?;
        let mut turns = Turns::default();
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 175);
        assert_eq!(vehicle(&mut scenario, "6")?.supplies().current(), 175);
        assert_eq!(
            scenario
                .physical_position(
                    scenario
                        .units
                        .iter()
                        .find(|unit| unit.id() == "1")
                        .fixture()?
                )
                .fixture()?,
            Coordinate::new(3, 6)
        );
        assert_eq!(
            scenario
                .physical_position(
                    scenario
                        .units
                        .iter()
                        .find(|unit| unit.id() == "6")
                        .fixture()?
                )
                .fixture()?,
            Coordinate::new(4, 6)
        );

        Ok(())
    }

    #[test]
    fn tank_chase_resolves_identically_in_either_submission_order() -> TestResult<()> {
        let mut initial = Scenario::combined_arms_fixture().fixture()?;
        initial.map = map::Map::new(17, 17, map::Terrain::Plain, BTreeMap::new()).fixture()?;
        initial
            .units
            .retain(|unit| ["11", "6"].contains(&unit.id().as_str()));
        vehicle(&mut initial, "11")?.move_to(Coordinate::new(0, 0));
        vehicle(&mut initial, "6")?.move_to(Coordinate::new(2, 0));
        let mut outcomes = Vec::new();
        for first in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let mut scenario = initial.clone();
            let mut p1 = holds(&scenario, PlayerNumber::Player1)?;
            let mut p2 = holds(&scenario, PlayerNumber::Player2)?;
            set_path(
                &mut p1,
                "11",
                &[(0, 0), (1, 0), (2, 0), (3, 0), (4, 0), (5, 0), (6, 0)],
            )?;
            set_path(&mut p2, "6", &[(2, 0), (3, 0), (4, 0)])?;
            let submissions = if first == PlayerNumber::Player1 {
                [(PlayerNumber::Player1, p1), (PlayerNumber::Player2, p2)]
            } else {
                [(PlayerNumber::Player2, p2), (PlayerNumber::Player1, p1)]
            };
            let mut turns = Turns::default();
            for (player_number, orders) in submissions {
                turns
                    .submit(&mut scenario, player_number, 1, orders)
                    .fixture()?;
            }
            assert_eq!(
                vehicle(&mut scenario, "11")?.board_position(),
                Some(Coordinate::new(1, 0))
            );
            assert_eq!(vehicle(&mut scenario, "11")?.fuel().fixture()?.current, 491);
            assert_eq!(
                vehicle(&mut scenario, "6")?.board_position(),
                Some(Coordinate::new(2, 0))
            );
            assert_eq!(vehicle(&mut scenario, "6")?.supplies().current(), 188);
            assert_eq!(
                vehicle(&mut scenario, "6")?.direction(),
                vehicle(&mut initial, "6")?.direction()
            );
            let resolution = turns.last_resolution.as_ref().fixture()?;
            assert!(
                resolution
                    .events
                    .iter()
                    .all(|event| event.kind == TurnEventKind::MovementStopped)
            );
            // Projection must preserve the shared schedule, while withholding hidden units.
            let visible = crate::visibility::visible_tiles(&scenario, PlayerNumber::Player1);
            let observed = crate::visibility::observed_resolution(
                &scenario,
                PlayerNumber::Player1,
                &visible,
                resolution,
            );
            assert_eq!(
                observed
                    .frames
                    .iter()
                    .map(|frame| frame.duration_ms)
                    .collect::<Vec<_>>(),
                resolution
                    .frames
                    .iter()
                    .map(|frame| frame.duration_ms)
                    .collect::<Vec<_>>()
            );
            outcomes.push(
                resolution
                    .frames
                    .iter()
                    .map(|frame| {
                        frame
                            .units
                            .iter()
                            .map(|unit| (unit.unit_id(), unit.board_position(), unit.direction()))
                            .collect::<Vec<_>>()
                    })
                    .collect::<Vec<_>>(),
            );
        }
        assert_eq!(outcomes[0], outcomes[1]);

        Ok(())
    }

    #[test]
    fn truck_blocked_by_stationary_forest_enemy_reveals_it_for_one_turn() -> TestResult<()> {
        let mut scenario = MapDefinition::parse(
            r#"{
                "width": 4, "height": 2, "theme": "GreenForest", "depots": [],
                "features": [
                    {"position": {"x": 2, "y": 0}, "terrain": "Forest"},
                    {"position": {"x": 3, "y": 0}, "terrain": "Forest"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 2, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"},
                    {"id": 3, "position": {"x": 3, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"},
                    {"id": 4, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let origin = Coordinate::new(0, 0);
        let last_free = Coordinate::new(1, 0);
        let blocked = Coordinate::new(2, 0);
        let hidden = Coordinate::new(3, 0);
        let enemy_id = UnitId::parse("2").fixture()?;
        let mut p1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut p1, "1", &[(0, 0), (1, 0), (2, 0)])?;
        let p2 = holds(&scenario, PlayerNumber::Player2)?;
        let mut turns = Turns::default();
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, p1)
            .fixture()?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, p2)
            .fixture()?;
        let truck = vehicle(&mut scenario, "1")?;
        assert_eq!(truck.board_position(), Some(last_free));
        assert_eq!(truck.fuel().fixture()?.current, 248);
        let player = PlayerNumber::Player1;
        let visible = visibility::visible_tiles(&scenario, player);
        assert!(visible.contains(&blocked));
        assert!(!visible.contains(&hidden));
        let snapshot = visibility::observed_scenario(&scenario, player, &visible);
        let revealed = snapshot
            .units
            .iter()
            .find(|unit| unit.unit_id() == enemy_id)
            .fixture()?;
        assert_eq!(revealed.board_position(), Some(blocked));
        assert!(revealed.resources().is_none());
        let observed = visibility::observed_resolution(
            &scenario,
            player,
            &visible,
            turns.last_resolution.as_ref().fixture()?,
        );
        let sees_enemy =
            |frame: &TurnFrame| frame.units.iter().any(|unit| unit.unit_id() == enemy_id);
        assert!(!sees_enemy(observed.frames.first().fixture()?));
        let approach = observed.frames.get(1).fixture()?;
        assert!(!sees_enemy(approach));
        assert!(!approach.visible_tiles.contains(&blocked));
        let contact = observed.frames.get(2).fixture()?;
        assert!(sees_enemy(contact));
        assert!(contact.visible_tiles.contains(&blocked));
        assert!(observed.frames.iter().all(|frame| frame.shots.is_empty()));
        let event = observed
            .events
            .iter()
            .find(|event| event.kind == TurnEventKind::MovementStopped)
            .fixture()?;
        assert_eq!(event.path, vec![origin, last_free]);

        resolve_holds(&mut scenario, &mut turns)?;
        let visible = visibility::visible_tiles(&scenario, player);
        assert!(!visible.contains(&blocked));
        let observed = visibility::observed_resolution(
            &scenario,
            player,
            &visible,
            turns.last_resolution.as_ref().fixture()?,
        );
        assert!(sees_enemy(observed.frames.first().fixture()?));
        assert!(!sees_enemy(observed.frames.last().fixture()?));

        Ok(())
    }

    #[test]
    fn road_orders_validate_and_resolve_with_exact_fuel() -> TestResult<()> {
        for (kind, facing, end, required) in [
            ("Tank", Some("East"), Coordinate::new(2, 0), 30),
            ("Tank", Some("East"), Coordinate::new(1, 1), 36),
            ("Truck", None, Coordinate::new(2, 0), 8),
        ] {
            let json = serde_json::json!({
                "width": 5, "height": 2, "theme": "GreenForest", "depots": [],
                "features": [
                    {"position": {"x": 1, "y": 0}, "terrain": "RoadEastWest"},
                    {"position": {"x": 2, "y": 0}, "terrain": "RoadEastWest"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": kind, "direction": facing},
                    {"id": 2, "position": {"x": 4, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            });
            let mut scenario = MapDefinition::parse(&json.to_string())
                .fixture()?
                .scenario()
                .fixture()?;
            let mut turns = Turns::default();
            let path = [(0, 0), (1, 0), (end.x(), end.y())];
            vehicle(&mut scenario, "1")?.set_fuel_for_test(required - 1);
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "1", &path)?;
            assert_eq!(
                turns.submit(&mut scenario, PlayerNumber::Player1, 1, orders),
                Err("movement exceeds the unit's available fuel.")
            );
            assert!(turns.plans[0].is_none());
            vehicle(&mut scenario, "1")?.set_fuel_for_test(required);
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "1", &path)?;
            resolve_orders(&mut scenario, &mut turns, orders)?;
            let unit = vehicle(&mut scenario, "1")?;
            assert_eq!(unit.board_position(), Some(end));
            assert_eq!(unit.fuel().fixture()?.current, 0);
        }
        Ok(())
    }

    #[test]
    fn truck_fuel_counts_passengers_and_both_freight_kinds_at_departure() -> TestResult<()> {
        for passengers in 0..=2 {
            for freight in 0..=(2 - passengers) {
                for kind in [ResourceKind::Supply, ResourceKind::Fuel] {
                    let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                    scenario.buildings.clear();
                    let carrier = UnitId::parse("4").fixture()?;
                    for id in ["1", "2"].into_iter().take(passengers) {
                        vehicle(&mut scenario, id)?.board(carrier);
                    }
                    vehicle(&mut scenario, "4")?.supply_cargo =
                        vec![supplies::CargoStock::new(kind, 256); freight];
                    let per_tile = 8 + 2 * (passengers + freight) as i32;
                    vehicle(&mut scenario, "4")?.set_fuel_for_test(per_tile * 2 - 1);
                    let mut orders = holds(&scenario, PlayerNumber::Player1)?;
                    set_path(&mut orders, "4", &[(2, 7), (2, 6), (3, 6)])?;
                    let mut turns = Turns::default();
                    assert_eq!(
                        turns.submit(&mut scenario, PlayerNumber::Player1, 1, orders),
                        Err("movement exceeds the unit's available fuel.")
                    );
                    assert!(turns.plans[0].is_none());
                    vehicle(&mut scenario, "4")?.set_fuel_for_test(per_tile * 2);
                    let mut orders = holds(&scenario, PlayerNumber::Player1)?;
                    set_path(&mut orders, "4", &[(2, 7), (2, 6), (3, 6)])?;
                    resolve_orders(&mut scenario, &mut turns, orders)?;
                    // Carried fuel drums can refill at settlement; movement frames
                    // retain the exact pre-replenishment expenditure.
                    let resolution = turns.last_resolution.as_ref().fixture()?;
                    let arrival = resolution
                        .frames
                        .iter()
                        .find(|frame| {
                            frame.units.iter().any(|unit| {
                                unit.unit_id() == carrier
                                    && unit.board_position() == Some(Coordinate::new(3, 6))
                            })
                        })
                        .fixture()?;
                    let truck = arrival
                        .units
                        .iter()
                        .find(|unit| unit.unit_id() == carrier)
                        .fixture()?;
                    assert_eq!(truck.fuel().fixture()?.current, 0);
                }
            }
        }
        Ok(())
    }

    #[test]
    fn fuel_is_vehicle_only_and_successful_tiles_consume_it_once() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        assert!(vehicle(&mut scenario, "1")?.fuel().is_none());
        assert!(vehicle(&mut scenario, "12")?.fuel().is_none());
        assert_eq!(vehicle(&mut scenario, "11")?.fuel().fixture()?.current, 512);
        let mut turns = Turns::default();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(2, 7), (2, 6), (3, 6)])?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 256);
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, vec![])
            .fixture()?;
        let player2 = holds(&scenario, PlayerNumber::Player2)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 240);
        assert_eq!(vehicle(&mut scenario, "11")?.fuel().fixture()?.current, 512);
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 240);

        Ok(())
    }

    #[test]
    fn fuel_rejection_is_atomic_and_empty_vehicles_can_hold() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario
            .buildings
            .retain(|depot| depot.kind == BuildingKind::Supply);
        for _ in 0..16 {
            vehicle(&mut scenario, "4")?.follow_path(
                &[
                    Coordinate::new(2, 7),
                    Coordinate::new(2, 6),
                    Coordinate::new(2, 7),
                ],
                0,
            );
        }
        let mut turns = Turns::default();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(2, 7), (2, 6)])?;
        assert_eq!(
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, player1),
            Err("movement exceeds the unit's available fuel.")
        );
        assert!(turns.plans[0].is_none());
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 0);
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 0);
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(2, 8));
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 0);

        Ok(())
    }

    #[test]
    fn tank_paths_must_fit_remaining_fuel_even_with_movement_points_left() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        for _ in 0..11 {
            vehicle(&mut scenario, "11")?.follow_path(
                &[
                    Coordinate::new(4, 8),
                    Coordinate::new(5, 8),
                    Coordinate::new(4, 8),
                ],
                0,
            );
        }
        assert_eq!(vehicle(&mut scenario, "11")?.fuel().fixture()?.current, 50);
        // Keep fuel as the limiting resource after the fixture's earlier travel.
        vehicle(&mut scenario, "11")?.set_supplies_for_test(128);
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "11", &[(4, 8), (5, 8), (6, 8), (7, 8)])?;
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, player1)
                .err()
                .fixture()?,
            "movement exceeds the unit's available fuel."
        );
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "11", &[(4, 8), (5, 8), (6, 8)])?;
        let mut turns = Turns::default();
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        let player2 = holds(&scenario, PlayerNumber::Player2)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        assert_eq!(vehicle(&mut scenario, "11")?.fuel().fixture()?.current, 8);
        assert_eq!(
            scenario
                .physical_position(
                    scenario
                        .units
                        .iter()
                        .find(|unit| unit.id() == "11")
                        .fixture()?
                )
                .fixture()?,
            Coordinate::new(6, 8)
        );

        Ok(())
    }

    #[test]
    fn arriving_and_holding_near_fuel_depots_refills_after_movement() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut fuel_depot = scenario.buildings.first().fixture()?.clone();
        fuel_depot.kind = BuildingKind::Fuel;
        fuel_depot.stock = supplies::ResourceStock::depot(ResourceKind::Fuel);
        fuel_depot.position = Coordinate::new(1, 8);
        scenario.buildings.push(fuel_depot);
        let mut turns = Turns::default();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(2, 7), (2, 8)])?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        let player2 = holds(&scenario, PlayerNumber::Player2)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 256);
        assert_eq!(
            scenario
                .buildings
                .iter()
                .find(|depot| depot.kind == BuildingKind::Fuel
                    && depot.position == Coordinate::new(1, 8))
                .fixture()?
                .stock
                .current,
            4088
        );
        vehicle(&mut scenario, "4")?.set_fuel_for_test(0);
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 256);
        assert_eq!(
            scenario
                .buildings
                .iter()
                .find(|depot| depot.kind == BuildingKind::Fuel
                    && depot.position == Coordinate::new(1, 8))
                .fixture()?
                .stock
                .current,
            3832
        );
        Ok(())
    }

    #[test]
    fn refineries_refuel_after_arrival_and_holding_with_same_turn_production() -> TestResult<()> {
        let mut scenario = MapDefinition::parse(
            r#"{
                "width": 5, "height": 3, "theme": "GreenForest", "features": [],
                "depots": [
                    {"position": {"x": 1, "y": 1}, "kind": "Refinery", "owner": "Player1"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 4, "y": 2}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"},
                    {"id": 3, "position": {"x": 0, "y": 2}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let player = PlayerNumber::Player1;
        let refinery = Coordinate::new(1, 1);
        scenario.buildings.first_mut().fixture()?.stock.current = 0;
        vehicle(&mut scenario, "1")?.set_fuel_for_test(20);
        let mut orders = holds(&scenario, player)?;
        set_path(&mut orders, "1", &[(0, 0), (1, 0)])?;
        let mut turns = Turns::default();

        resolve_orders(&mut scenario, &mut turns, orders)?;

        let truck = vehicle(&mut scenario, "1")?;
        assert_eq!(truck.board_position(), Some(Coordinate::new(1, 0)));
        assert_eq!(truck.fuel().fixture()?.current, 76);
        assert_eq!(
            supplies::refinery_fuel_at(&scenario, refinery, player),
            Some(0)
        );
        let truck = turns
            .last_resolution
            .as_ref()
            .fixture()?
            .frames
            .last()
            .fixture()?
            .units
            .iter()
            .find(|unit| unit.id() == "1")
            .fixture()?;
        assert_eq!(truck.fuel().fixture()?.current, 76);

        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(vehicle(&mut scenario, "1")?.fuel().fixture()?.current, 140);
        assert_eq!(
            supplies::refinery_fuel_at(&scenario, refinery, player),
            Some(0)
        );
        Ok(())
    }

    #[test]
    fn supply_depots_do_not_replenish_fuel_after_arrival_or_holding() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario
            .buildings
            .retain(|depot| depot.kind == BuildingKind::Supply);
        let mut turns = Turns::default();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "4", &[(2, 7), (2, 8)])?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        let player2 = holds(&scenario, PlayerNumber::Player2)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 248);
        vehicle(&mut scenario, "4")?
            .follow_path(&[Coordinate::new(2, 8), Coordinate::new(2, 8)], 0);
        vehicle(&mut scenario, "5")?
            .follow_path(&[Coordinate::new(2, 9), Coordinate::new(8, 8)], 0);
        vehicle(&mut scenario, "9")?
            .follow_path(&[Coordinate::new(14, 7), Coordinate::new(2, 8)], 0);
        // Holding on the center or either starting depot preserves spent fuel.
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(14, 8));
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 240);
        assert_eq!(vehicle(&mut scenario, "5")?.fuel().fixture()?.current, 248);
        assert_eq!(vehicle(&mut scenario, "9")?.fuel().fixture()?.current, 248);
        vehicle(&mut scenario, "9")?
            .follow_path(&[Coordinate::new(2, 8), Coordinate::new(8, 8)], 0);
        vehicle(&mut scenario, "4")?
            .follow_path(&[Coordinate::new(14, 8), Coordinate::new(2, 8)], 0);
        vehicle(&mut scenario, "5")?
            .follow_path(&[Coordinate::new(8, 8), Coordinate::new(8, 7)], 0);
        resolve_holds(&mut scenario, &mut turns)?;
        assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 232);
        assert_eq!(vehicle(&mut scenario, "9")?.fuel().fixture()?.current, 240);
        assert_eq!(vehicle(&mut scenario, "5")?.fuel().fixture()?.current, 240);

        Ok(())
    }

    #[test]
    fn vehicle_encounters_charge_only_successful_tiles() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        vehicle(&mut scenario, "9")?.move_to(Coordinate::new(4, 6));
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        let mut player2 = holds(&scenario, PlayerNumber::Player2)?;
        set_path(&mut player1, "4", &[(2, 7), (2, 6), (3, 6)])?;
        set_path(&mut player2, "9", &[(4, 6), (3, 6)])?;
        let mut turns = Turns::default();
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        for (id, position) in [("4", Coordinate::new(2, 6)), ("9", Coordinate::new(3, 6))] {
            let unit = vehicle(&mut scenario, id)?;
            assert_eq!(unit.board_position(), Some(position));
            assert_eq!(unit.fuel().fixture()?.current, 248);
            assert_eq!(unit.supplies().current(), 92);
        }

        Ok(())
    }

    #[test]
    fn only_surviving_cities_pay_once_per_completed_turn() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let red = PlayerNumber::Player1;
        let blue = PlayerNumber::Player2;
        assert!(scenario.cash_income(red).is_none());
        scenario.buildings = vec![
            Building::new(BuildingKind::City, Coordinate::new(1, 1), Some(red)),
            Building::new(BuildingKind::Factory, Coordinate::new(2, 1), Some(red)),
            Building::new(BuildingKind::City, Coordinate::new(9, 1), Some(blue)),
            Building::new(BuildingKind::City, Coordinate::new(3, 1), Some(red)),
            Building::new(BuildingKind::Refinery, Coordinate::new(8, 1), Some(blue)),
            Building::new(BuildingKind::Supply, Coordinate::new(5, 1), None),
        ];
        let forecast = |scenario: &Scenario| {
            PlayerNumber::ALL
                .map(|player| scenario.cash_income(player).map(|income| income.dollars()))
        };
        let earnings = |turns: &Turns| -> TestResult<Vec<_>> {
            Ok(turns
                .last_resolution
                .as_ref()
                .fixture()?
                .reports
                .iter()
                .map(|report| (report.player_number, report.income_earned))
                .collect())
        };
        let mut turns = Turns::default();
        assert_eq!(forecast(&scenario), [Some(1_024), Some(512)]);
        assert_eq!(scenario.purse(red).dollars(), 0);
        assert_eq!(scenario.purse(blue).dollars(), 0);

        let first = holds(&scenario, red)?;
        turns.submit(&mut scenario, red, 1, first.clone())?;
        turns.submit(&mut scenario, red, 1, first)?;
        assert_eq!(scenario.purse(red).dollars(), 0);
        assert_eq!(scenario.purse(blue).dollars(), 0);

        let second = holds(&scenario, blue)?;
        turns.submit(&mut scenario, blue, 1, second)?;
        assert_eq!(scenario.purse(red).dollars(), 1_024);
        assert_eq!(scenario.purse(blue).dollars(), 512);
        assert_eq!(
            earnings(&turns)?,
            vec![(red, Some(1_024)), (blue, Some(512))]
        );

        let first = holds(&scenario, red)?;
        let mut second = holds(&scenario, blue)?;
        second.first_mut().fixture()?.sabotage = Some(true);
        turns.submit(&mut scenario, red, 2, first)?;
        turns.submit(&mut scenario, blue, 2, second)?;
        assert_eq!(scenario.purse(red).dollars(), 2_048);
        assert_eq!(scenario.purse(blue).dollars(), 512);
        assert!(scenario.buildings.get(2).fixture()?.is_destroyed());
        assert_eq!(forecast(&scenario), [Some(1_024), Some(0)]);
        assert_eq!(earnings(&turns)?, vec![(red, Some(1_024)), (blue, Some(0))]);

        let archived: Scenario = serde_json::from_value(serde_json::to_value(&scenario)?)?;
        assert_eq!(archived.purse(red).dollars(), 2_048);
        assert_eq!(archived.purse(blue).dollars(), 512);
        Ok(())
    }

    #[test]
    fn locks_orders_resolves_once_and_rejects_stale_turns() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut turns = Turns::default();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut player1, "1", &[(3, 7), (3, 6)])?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        assert_eq!(turns.number, 1);
        assert_eq!(
            scenario.units[0].board_position().fixture()?,
            Coordinate::new(3, 7)
        );
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, vec![])
            .fixture()?;
        assert!(turns.plans[1].is_none());
        let player2 = holds(&scenario, PlayerNumber::Player2)?;
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        assert_eq!(turns.number, 2);
        assert_eq!(
            scenario.units[0].board_position().fixture()?,
            Coordinate::new(3, 6)
        );
        assert_eq!(scenario.units[0].direction(), Some(Direction::North));
        assert_eq!(scenario.units[1].direction(), Some(Direction::East));
        assert!(turns.plans.iter().all(Option::is_none));
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert_eq!(resolution.events.len(), 16);
        assert_eq!(resolution.events[0].kind, TurnEventKind::Move);
        assert_eq!(
            resolution.events[0].initial_direction,
            Some(Direction::East)
        );
        assert_eq!(resolution.turn_number, 1);
        assert!(
            turns
                .submit(&mut scenario, PlayerNumber::Player2, 1, vec![])
                .is_err()
        );

        Ok(())
    }

    #[test]
    fn rejects_missing_duplicate_foreign_illegal_and_over_budget_orders_atomically()
    -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        for path in [
            vec![],
            vec![(0, 0)],
            vec![(3, 7), (-1, 7)],
            vec![(3, 7), (17, 7)],
            vec![(3, 7), (5, 7)],
            vec![(3, 7), (4, 7)],
            vec![(3, 7), (3, 6), (3, 5), (3, 4)],
            vec![(3, 7), (3, 6), (3, 7)],
        ] {
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "1", &path)?;
            let mut turns = Turns::default();
            assert!(
                turns
                    .submit(&mut scenario, PlayerNumber::Player1, 1, orders)
                    .is_err()
            );
            assert!(turns.plans[0].is_none());
        }
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders.pop();
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders[1].unit_id = "1".into();
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders[0].unit_id = "6".into();
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());

        Ok(())
    }

    fn departure_fixture() -> TestResult<Scenario> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.map = Map::from_ascii(".....\n.....\n.....").fixture()?;
        scenario
            .units
            .retain(|unit| ["1", "2", "3", "4"].contains(&unit.id().as_str()));
        for (id, x) in [("1", 1), ("2", 2), ("3", 3), ("4", 4)] {
            vehicle(&mut scenario, id)?.move_to(Coordinate::new(x, 1));
        }
        Ok(scenario)
    }

    #[test]
    fn moving_truck_boards_two_arriving_units_independent_of_order() -> TestResult<()> {
        for reverse in [false, true] {
            let mut scenario = departure_fixture()?;
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "4", &[(4, 1), (4, 0), (3, 0), (2, 0)])?;
            set_path(&mut orders, "1", &[(1, 1), (1, 0), (2, 0)])?;
            set_path(&mut orders, "2", &[(2, 1), (2, 0)])?;
            if reverse {
                orders.reverse();
            }
            let mut turns = Turns::default();
            resolve_orders(&mut scenario, &mut turns, orders)?;
            let truck = UnitId::parse("4").fixture()?;
            for id in ["1", "2"] {
                assert_eq!(vehicle(&mut scenario, id)?.carrier_id(), Some(truck));
            }
            assert_eq!(
                vehicle(&mut scenario, "4")?.board_position(),
                Some(Coordinate::new(2, 0))
            );
            assert_eq!(vehicle(&mut scenario, "4")?.fuel().fixture()?.current, 232);
            assert_eq!(vehicle(&mut scenario, "1")?.supplies().current(), 162);
            assert_eq!(vehicle(&mut scenario, "2")?.supplies().current(), 175);
            assert_eq!(
                turns
                    .last_resolution
                    .as_ref()
                    .fixture()?
                    .events
                    .iter()
                    .filter(|event| event.kind == TurnEventKind::Load)
                    .count(),
                2
            );
        }
        Ok(())
    }

    #[test]
    fn moving_truck_picks_up_waiting_and_arriving_passengers() -> TestResult<()> {
        let mut scenario = departure_fixture()?;
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "4", &[(4, 1), (4, 0), (3, 0), (2, 0), (2, 1)])?;
        set_path(&mut orders, "1", &[(1, 1), (2, 1)])?;
        let mut turns = Turns::default();
        resolve_orders(&mut scenario, &mut turns, orders)?;
        for id in ["1", "2"] {
            assert_eq!(vehicle(&mut scenario, id)?.carrier_id(), UnitId::parse("4"));
        }
        Ok(())
    }

    #[test]
    fn rendezvous_reserves_existing_cargo_and_rejects_attack_moves() -> TestResult<()> {
        #[derive(Debug)]
        enum Conflict {
            ExistingPassenger,
            ExistingFreight,
            UnloadingFreight,
            AttackMove,
            ThirdPassenger,
        }
        for conflict in [
            Conflict::ExistingPassenger,
            Conflict::ExistingFreight,
            Conflict::UnloadingFreight,
            Conflict::AttackMove,
            Conflict::ThirdPassenger,
        ] {
            let mut scenario = departure_fixture()?;
            match conflict {
                Conflict::ExistingPassenger => {
                    vehicle(&mut scenario, "3")?.board(UnitId::parse("4").fixture()?);
                }
                Conflict::ExistingFreight | Conflict::UnloadingFreight => {
                    vehicle(&mut scenario, "4")?
                        .supply_cargo
                        .push(supplies::CargoStock::new(ResourceKind::Supply, 64));
                }
                Conflict::AttackMove | Conflict::ThirdPassenger => {}
            }
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "4", &[(4, 1), (4, 0), (3, 0), (2, 0)])?;
            set_path(&mut orders, "1", &[(1, 1), (1, 0), (2, 0)])?;
            set_path(&mut orders, "2", &[(2, 1), (2, 0)])?;
            match conflict {
                Conflict::UnloadingFreight => {
                    orders
                        .iter_mut()
                        .find(|order| order.unit_id == "4")
                        .fixture()?
                        .crate_unloads = Some(vec![CrateUnloadInput {
                        cargo_index: 0,
                        destination: CoordinateInput { x: 2, y: 1 },
                    }]);
                }
                Conflict::AttackMove => {
                    orders
                        .iter_mut()
                        .find(|order| order.unit_id == "1")
                        .fixture()?
                        .attack_move = Some(true);
                }
                Conflict::ThirdPassenger => {
                    set_path(&mut orders, "3", &[(3, 1), (3, 0), (2, 0)])?;
                }
                Conflict::ExistingPassenger | Conflict::ExistingFreight => {}
            }
            assert!(
                validate(&scenario, PlayerNumber::Player1, orders).is_err(),
                "{conflict:?} must prevent boarding"
            );
        }
        Ok(())
    }

    #[test]
    fn blocked_rendezvous_keeps_passengers_separate_and_does_not_load() -> TestResult<()> {
        for truck_blocked in [false, true] {
            let mut scenario = departure_fixture()?;
            let mut enemy = Scenario::combined_arms_fixture()
                .fixture()?
                .units
                .into_iter()
                .find(|unit| unit.player_number() == PlayerNumber::Player2)
                .fixture()?;
            enemy.move_to(if truck_blocked {
                Coordinate::new(4, 0)
            } else {
                Coordinate::new(1, 0)
            });
            scenario.units.push(enemy);
            let mut orders = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut orders, "4", &[(4, 1), (4, 0), (3, 0), (2, 0)])?;
            set_path(&mut orders, "1", &[(1, 1), (1, 0), (2, 0)])?;
            set_path(&mut orders, "2", &[(2, 1), (2, 0)])?;
            let mut turns = Turns::default();
            resolve_orders(&mut scenario, &mut turns, orders)?;
            let mut occupied = BTreeSet::new();
            for unit in scenario.units.iter().filter(|unit| unit.is_alive()) {
                if let Some(position) = unit.board_position() {
                    assert!(occupied.insert(position));
                }
                let expected_carrier = if !truck_blocked && unit.id() == "2" {
                    UnitId::parse("4")
                } else {
                    None
                };
                assert_eq!(unit.carrier_id(), expected_carrier);
            }
            let expected_position = if truck_blocked {
                Coordinate::new(4, 1)
            } else {
                Coordinate::new(2, 0)
            };
            assert_eq!(
                vehicle(&mut scenario, "4")?.board_position(),
                Some(expected_position)
            );
            let loads = turns
                .last_resolution
                .as_ref()
                .fixture()?
                .events
                .iter()
                .filter(|event| event.kind == TurnEventKind::Load)
                .count();
            assert_eq!(loads, if truck_blocked { 0 } else { 1 });
        }
        Ok(())
    }

    #[test]
    fn allied_departures_allow_chains_and_swaps_in_either_order() -> TestResult<()> {
        for reverse in [false, true] {
            for swap in [false, true] {
                let mut scenario = departure_fixture()?;
                let mut turns = Turns::default();
                let mut orders = holds(&scenario, PlayerNumber::Player1)?;
                set_path(&mut orders, "1", &[(1, 1), (2, 1)])?;
                if swap {
                    set_path(&mut orders, "2", &[(2, 1), (1, 1)])?;
                } else {
                    set_path(&mut orders, "2", &[(2, 1), (3, 1)])?;
                    set_path(&mut orders, "3", &[(3, 1), (3, 0)])?;
                }
                if reverse {
                    orders.reverse();
                }
                resolve_orders(&mut scenario, &mut turns, orders)?;
                assert_eq!(
                    vehicle(&mut scenario, "1")?.board_position(),
                    Some(Coordinate::new(2, 1))
                );
                let second = if swap {
                    Coordinate::new(1, 1)
                } else {
                    Coordinate::new(3, 1)
                };
                assert_eq!(vehicle(&mut scenario, "2")?.board_position(), Some(second));
                let occupied: BTreeSet<_> = scenario
                    .units
                    .iter()
                    .filter_map(Unit::board_position)
                    .collect();
                assert_eq!(occupied.len(), scenario.units.len());
            }
        }
        Ok(())
    }

    #[test]
    fn entering_a_departing_trucks_square_does_not_load_or_share_destinations() -> TestResult<()> {
        let mut scenario = departure_fixture()?;
        let mut turns = Turns::default();
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "3", &[(3, 1), (4, 1)])?;
        set_path(&mut orders, "4", &[(4, 1), (4, 0)])?;
        resolve_orders(&mut scenario, &mut turns, orders)?;
        assert_eq!(
            vehicle(&mut scenario, "3")?.board_position(),
            Some(Coordinate::new(4, 1))
        );
        assert_eq!(vehicle(&mut scenario, "3")?.carrier_id(), None);
        assert!(
            !turns
                .last_resolution
                .as_ref()
                .fixture()?
                .events
                .iter()
                .any(|event| event.kind == TurnEventKind::Load)
        );

        let mut scenario = departure_fixture()?;
        let mut turns = Turns::default();
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "3", &[(3, 1), (3, 0)])?;
        set_path(&mut orders, "4", &[(4, 1), (3, 1)])?;
        resolve_orders(&mut scenario, &mut turns, orders)?;
        assert_eq!(
            vehicle(&mut scenario, "3")?.board_position(),
            Some(Coordinate::new(3, 0))
        );
        assert_eq!(
            vehicle(&mut scenario, "4")?.board_position(),
            Some(Coordinate::new(3, 1))
        );
        assert!(
            !turns
                .last_resolution
                .as_ref()
                .fixture()?
                .events
                .iter()
                .any(|event| event.kind == TurnEventKind::Load)
        );

        let scenario = departure_fixture()?;
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "2", &[(2, 1), (3, 1), (4, 1)])?;
        set_path(&mut orders, "3", &[(3, 1), (4, 1)])?;
        set_path(&mut orders, "4", &[(4, 1), (4, 0)])?;
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, orders)
                .err()
                .fixture()?,
            "units must have different destinations."
        );
        Ok(())
    }

    #[test]
    fn blocked_allied_departure_keeps_the_follower_on_a_free_square() -> TestResult<()> {
        let mut scenario = departure_fixture()?;
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.id() == "6")
            .fixture()?;
        enemy.move_to(Coordinate::new(2, 0));
        scenario.units.push(enemy);
        let mut turns = Turns::default();
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "1", &[(1, 1), (2, 1)])?;
        set_path(&mut orders, "2", &[(2, 1), (2, 0), (3, 0)])?;
        resolve_orders(&mut scenario, &mut turns, orders)?;
        assert_eq!(
            vehicle(&mut scenario, "1")?.board_position(),
            Some(Coordinate::new(1, 1))
        );
        assert_eq!(
            vehicle(&mut scenario, "2")?.board_position(),
            Some(Coordinate::new(2, 1))
        );
        let occupied: BTreeSet<_> = scenario
            .units
            .iter()
            .filter_map(Unit::board_position)
            .collect();
        assert_eq!(occupied.len(), scenario.units.len());
        Ok(())
    }

    #[test]
    fn allies_allow_passage_but_cannot_share_a_destination() -> TestResult<()> {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "2", &[(3, 8), (3, 7), (3, 6)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_ok());
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut orders, "1", &[(3, 7), (3, 6)])?;
        set_path(&mut orders, "2", &[(3, 8), (3, 7), (3, 6)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_err());

        Ok(())
    }

    #[test]
    fn normal_moves_into_visible_enemy_starts_resolve_by_arrival() -> TestResult<()> {
        let origin = Coordinate::new(0, 1);
        let destination = Coordinate::new(1, 1);
        let enemy_exit = Coordinate::new(2, 1);
        for enemy_departs in [false, true] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii("...\n...\n...").fixture()?;
            scenario.buildings.clear();
            scenario
                .units
                .retain(|unit| ["1", "6"].contains(&unit.id().as_str()));
            vehicle(&mut scenario, "1")?.move_to(origin);
            vehicle(&mut scenario, "6")?.move_to(destination);
            let visible = visibility::visible_tiles(&scenario, PlayerNumber::Player1);
            let observed =
                visibility::observed_scenario(&scenario, PlayerNumber::Player1, &visible);
            assert!(observed.units.iter().any(|unit| unit.id() == "6"));

            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            let mut second = holds(&scenario, PlayerNumber::Player2)?;
            set_path(&mut first, "1", &[(0, 1), (1, 1)])?;
            if enemy_departs {
                set_path(&mut second, "6", &[(1, 1), (2, 1)])?;
            }
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
            let (first_end, second_end) = if enemy_departs {
                (destination, enemy_exit)
            } else {
                (origin, destination)
            };
            assert_eq!(
                vehicle(&mut scenario, "1")?.board_position(),
                Some(first_end)
            );
            assert_eq!(
                vehicle(&mut scenario, "6")?.board_position(),
                Some(second_end)
            );
        }

        Ok(())
    }

    #[test]
    fn direct_unloads_participate_in_timed_encounters() -> TestResult<()> {
        for both_aboard in [true, false] {
            for unloading_player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
                for first_player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
                    let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                    scenario.map =
                        map::Map::new(17, 17, map::Terrain::Plain, BTreeMap::new()).fixture()?;
                    scenario
                        .units
                        .retain(|unit| ["1", "4", "6", "9"].contains(&unit.id().as_str()));
                    vehicle(&mut scenario, "4")?.move_to(Coordinate::new(5, 5));
                    vehicle(&mut scenario, "9")?.move_to(Coordinate::new(7, 5));
                    for (passenger, truck, origin, player_number) in [
                        ("1", "4", Coordinate::new(5, 6), PlayerNumber::Player1),
                        ("6", "9", Coordinate::new(7, 6), PlayerNumber::Player2),
                    ] {
                        let unit = vehicle(&mut scenario, passenger)?;
                        if both_aboard || player_number == unloading_player_number {
                            unit.board(UnitId::parse(truck).fixture()?);
                        } else {
                            unit.move_to(origin);
                        }
                    }
                    let initial = scenario.clone();
                    let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
                    let mut player2 = holds(&scenario, PlayerNumber::Player2)?;
                    set_path(&mut player1, "1", &[(5, 5), (6, 5)])?;
                    set_path(&mut player2, "6", &[(7, 5), (6, 5)])?;
                    if !both_aboard {
                        if unloading_player_number == PlayerNumber::Player1 {
                            set_path(&mut player2, "6", &[(7, 6), (6, 6), (6, 5)])?;
                        } else {
                            set_path(&mut player1, "1", &[(5, 6), (6, 6), (6, 5)])?;
                        }
                    }
                    let submissions = if first_player_number == PlayerNumber::Player1 {
                        [
                            (PlayerNumber::Player1, player1),
                            (PlayerNumber::Player2, player2),
                        ]
                    } else {
                        [
                            (PlayerNumber::Player2, player2),
                            (PlayerNumber::Player1, player1),
                        ]
                    };
                    // Seed 2 gives Player 1 the tie when both units dismount.
                    let mut turns = Turns::new(1, 2);
                    for (player_number, orders) in submissions {
                        turns
                            .submit(&mut scenario, player_number, 1, orders)
                            .fixture()?;
                    }
                    assert_eq!(turns.number, 2);
                    let events = &turns.last_resolution.as_ref().fixture()?.events;
                    assert_eq!(events.len(), 4);
                    let winner = if both_aboard {
                        PlayerNumber::Player1
                    } else {
                        unloading_player_number
                    };
                    for (unit, original) in scenario.units.iter().zip(&initial.units) {
                        let event = events
                            .iter()
                            .find(|event| event.unit_id == unit.unit_id())
                            .fixture()?;
                        assert_eq!(event.initial_carrier, original.carrier_id());
                        assert_eq!(unit.fuel(), original.fuel());
                        let traveled = event.path.len() - 1;
                        assert_eq!(
                            unit.supplies().current(),
                            original.supplies().current()
                                - 4
                                - traveled as i32 * unit.supplies().movement_per_tile()
                        );
                        if ["1", "6"].contains(&unit.id().as_str()) {
                            assert_eq!(event.kind, TurnEventKind::MovementStopped);
                            if unit.player_number() == winner {
                                assert_eq!(unit.board_position(), Some(Coordinate::new(6, 5)));
                            } else if original.carrier_id().is_some() {
                                assert_eq!(unit.carrier_id(), original.carrier_id());
                            } else {
                                assert_eq!(unit.board_position(), Some(Coordinate::new(6, 6)));
                            }
                        } else {
                            assert_eq!(unit.board_position(), original.board_position());
                            assert_eq!(event.kind, TurnEventKind::Hold);
                        }
                    }
                    let occupied: BTreeSet<_> = scenario
                        .units
                        .iter()
                        .filter_map(|unit| unit.board_position())
                        .collect();
                    assert_eq!(
                        occupied.len(),
                        scenario
                            .units
                            .iter()
                            .filter(|unit| unit.board_position().is_some())
                            .count()
                    );
                    assert!(occupied.contains(&Coordinate::new(6, 5)));
                }
            }
        }

        Ok(())
    }

    #[test]
    fn earlier_arrival_blocks_later_opposing_arrival() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "6")
            .fixture()?
            .move_to(Coordinate::new(5, 6));
        let initial = scenario.clone();
        let mut player1 = holds(&scenario, PlayerNumber::Player1)?;
        let mut player2 = holds(&scenario, PlayerNumber::Player2)?;
        set_path(&mut player1, "1", &[(3, 7), (3, 6), (4, 6)])?;
        set_path(&mut player2, "6", &[(5, 6), (4, 6)])?;
        let mut turns = Turns::default();
        turns
            .submit(&mut scenario, PlayerNumber::Player2, 1, player2)
            .fixture()?;
        turns
            .submit(&mut scenario, PlayerNumber::Player1, 1, player1)
            .fixture()?;
        assert_eq!(
            turns
                .last_resolution
                .fixture()?
                .events
                .iter()
                .filter(|event| event.kind == TurnEventKind::MovementStopped)
                .count(),
            2
        );
        for (unit, original) in scenario.units.iter().zip(&initial.units) {
            let (position, supplies) = match unit.id().as_str() {
                "1" => (Coordinate::new(3, 6), 175),
                "6" => (Coordinate::new(4, 6), 175),
                _ => (
                    original.board_position().fixture()?,
                    original.supplies().current() - 4,
                ),
            };
            assert_eq!(unit.board_position(), Some(position));
            assert_eq!(unit.fuel(), original.fuel());
            assert_eq!(unit.supplies().current(), supplies);
        }

        Ok(())
    }
    #[test]
    fn failed_resolution_preserves_board_and_pending_submission() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut turns = Turns::default();
        let first = holds(&scenario, PlayerNumber::Player1)?;
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        // Simulate inconsistent stored orders to exercise a resolution error,
        // rather than a draft validation failure.
        let first_orders = &mut turns.plans[0].as_mut().fixture()?.unit_orders;
        first_orders.first_mut().fixture()?.unit_id = UnitId::parse("65535").fixture()?;
        let pending_ids: Vec<_> = first_orders.iter().map(|order| order.unit_id).collect();
        let before = scenario.clone();
        let second = holds(&scenario, PlayerNumber::Player2)?;
        assert_eq!(
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second),
            Err("movement references a missing unit.")
        );
        assert_eq!(scenario, before);
        assert_eq!(turns.number, 1);
        assert!(turns.last_resolution.is_none());
        assert!(turns.plans[1].is_none());
        let retained = &turns.plans[0].as_ref().fixture()?.unit_orders;
        assert_eq!(
            retained
                .iter()
                .map(|order| order.unit_id)
                .collect::<Vec<_>>(),
            pending_ids
        );
        assert_eq!(
            retained.first().fixture()?.unit_id,
            UnitId::parse("65535").fixture()?
        );
        Ok(())
    }
    #[test]
    fn truck_explicitly_loads_moves_and_unloads_a_finite_supply_crate() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.units.retain(|unit| {
            unit.id() == "4" || unit.id() == "2" || unit.player_number() == PlayerNumber::Player2
        });
        let mut turns = Turns::default();
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(2, 8));
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .load_crates = Some(1);
        let second = holds(&scenario, PlayerNumber::Player2)?;
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        assert_eq!(vehicle(&mut scenario, "4")?.supply_cargo.len(), 1);
        assert_eq!(
            vehicle(&mut scenario, "4")?
                .supply_cargo
                .first()
                .fixture()?
                .current,
            256
        );
        assert_eq!(scenario.buildings.first().fixture()?.stock.current, 512);
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        set_path(&mut first, "4", &[(2, 8), (3, 8)])?;
        first
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .crate_unloads = Some(vec![CrateUnloadInput {
            cargo_index: 0,
            destination: CoordinateInput { x: 4, y: 8 },
        }]);
        let second = holds(&scenario, PlayerNumber::Player2)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 2, second)?;
        turns.submit(&mut scenario, PlayerNumber::Player1, 2, first)?;
        assert!(vehicle(&mut scenario, "4")?.supply_cargo.is_empty());
        let supply_crate = scenario.supply_crates.first().fixture()?;
        assert_eq!(supply_crate.position, Coordinate::new(4, 8));
        assert_eq!(supply_crate.stock.current, 256);
        let frames = &turns.last_resolution.as_ref().fixture()?.frames;
        assert!(frames.first().fixture()?.supply_crates.is_empty());
        assert_eq!(
            frames.last().fixture()?.supply_crates,
            scenario.supply_crates
        );
        Ok(())
    }

    #[test]
    fn truck_unloads_fuel_drums_then_loads_supplies_at_its_destination() -> TestResult<()> {
        for blocked_exit in [false, true] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii(".....\n..#..\n.....").fixture()?;
            scenario
                .units
                .retain(|unit| unit.id() == "4" || unit.id() == "9");
            let depot_position = Coordinate::new(2, 0);
            scenario.buildings.first_mut().fixture()?.position = depot_position;
            let truck = vehicle(&mut scenario, "4")?;
            truck.move_to(Coordinate::new(1, 0));
            truck.supply_cargo = vec![supplies::CargoStock::new(ResourceKind::Fuel, 512); 2];
            let enemy_position = if blocked_exit {
                Coordinate::new(2, 1)
            } else {
                Coordinate::new(4, 2)
            };
            vehicle(&mut scenario, "9")?.move_to(enemy_position);

            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            set_path(&mut first, "4", &[(1, 0), (2, 0)])?;
            let truck_order = first.first_mut().fixture()?;
            truck_order.crate_unloads = Some(vec![
                CrateUnloadInput {
                    cargo_index: 0,
                    destination: CoordinateInput { x: 3, y: 0 },
                },
                CrateUnloadInput {
                    cargo_index: 1,
                    destination: CoordinateInput { x: 2, y: 1 },
                },
            ]);
            truck_order.load_crates = Some(2);
            let second = holds(&scenario, PlayerNumber::Player2)?;
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;

            let truck = vehicle(&mut scenario, "4")?;
            assert_eq!(truck.board_position(), Some(depot_position));
            assert_eq!(truck.supply_cargo.len(), 2);
            let loaded = if blocked_exit { 1 } else { 2 };
            assert_eq!(
                truck
                    .supply_cargo
                    .iter()
                    .filter(|cargo| cargo.kind == ResourceKind::Supply)
                    .count(),
                loaded
            );
            assert_eq!(scenario.supply_crates.len(), loaded);
            assert!(scenario.supply_crates.iter().any(|cargo| {
                cargo.position == Coordinate::new(3, 0) && cargo.stock.kind == ResourceKind::Fuel
            }));
        }
        Ok(())
    }

    #[test]
    fn crate_unloads_share_allied_stationary_arriving_and_passenger_destinations() -> TestResult<()>
    {
        for passenger in [false, true] {
            for arriving in [false, true] {
                for reverse in [false, true] {
                    let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                    scenario
                        .units
                        .retain(|unit| unit.id() == "1" || unit.id() == "4");
                    vehicle(&mut scenario, "4")?.move_to(Coordinate::new(1, 1));
                    vehicle(&mut scenario, "4")?
                        .supply_cargo
                        .push(supplies::CargoStock::new(ResourceKind::Supply, 64));
                    if passenger {
                        vehicle(&mut scenario, "1")?.board(UnitId::parse("4").fixture()?);
                    } else {
                        vehicle(&mut scenario, "1")?
                            .move_to(Coordinate::new(if arriving { 3 } else { 2 }, 1));
                    }
                    let mut own = holds(&scenario, PlayerNumber::Player1)?;
                    if arriving && !passenger {
                        set_path(&mut own, "1", &[(3, 1), (2, 1)])?;
                    }
                    let truck = own
                        .iter_mut()
                        .find(|order| order.unit_id == "4")
                        .fixture()?;
                    truck.crate_unloads = Some(vec![CrateUnloadInput {
                        cargo_index: 0,
                        destination: CoordinateInput { x: 2, y: 1 },
                    }]);
                    if passenger {
                        truck.unloads = Some(vec![UnloadOrderInput {
                            unit_id: "1".into(),
                            destination: CoordinateInput { x: 2, y: 1 },
                        }]);
                    }
                    if reverse {
                        own.reverse();
                    }
                    let mut turns = Turns::default();
                    turns.submit(&mut scenario, PlayerNumber::Player1, 1, own)?;
                    turns.submit(&mut scenario, PlayerNumber::Player2, 1, Vec::new())?;
                    assert!(vehicle(&mut scenario, "4")?.supply_cargo.is_empty());
                    assert_eq!(
                        vehicle(&mut scenario, "1")?.board_position(),
                        Some(Coordinate::new(2, 1))
                    );
                    assert_eq!(
                        scenario.supply_crates.first().fixture()?.position,
                        Coordinate::new(2, 1)
                    );
                }
            }
        }
        Ok(())
    }

    #[test]
    fn two_crates_cannot_unload_onto_the_same_square() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.units.retain(|unit| unit.id() == "4");
        let truck = vehicle(&mut scenario, "4")?;
        truck.move_to(Coordinate::new(1, 1));
        truck.supply_cargo = vec![supplies::CargoStock::new(ResourceKind::Supply, 64); 2];
        let mut own = holds(&scenario, PlayerNumber::Player1)?;
        own.first_mut().fixture()?.crate_unloads = Some(vec![
            CrateUnloadInput {
                cargo_index: 0,
                destination: CoordinateInput { x: 2, y: 1 },
            },
            CrateUnloadInput {
                cargo_index: 1,
                destination: CoordinateInput { x: 2, y: 1 },
            },
        ]);
        assert!(validate(&scenario, PlayerNumber::Player1, own).is_err());
        Ok(())
    }

    #[test]
    fn truck_collects_ground_freight_only_when_requested() -> TestResult<()> {
        for kind in [ResourceKind::Supply, ResourceKind::Fuel] {
            for pickup in [None, Some(kind)] {
                let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                scenario.units.retain(|unit| {
                    unit.id() == "4" || unit.player_number() == PlayerNumber::Player2
                });
                vehicle(&mut scenario, "4")?.move_to(Coordinate::new(3, 8));
                let expected_stock = match kind {
                    ResourceKind::Supply => 23,
                    ResourceKind::Fuel => {
                        23 - vehicle(&mut scenario, "4")?.fuel_movement_per_tile(0)
                    }
                };
                scenario.supply_crates.push(GroundSupplyCrate {
                    position: Coordinate::new(4, 8),
                    stock: supplies::CargoStock::new(kind, 23),
                });
                let mut first = holds(&scenario, PlayerNumber::Player1)?;
                set_path(&mut first, "4", &[(3, 8), (4, 8)])?;
                first
                    .iter_mut()
                    .find(|order| order.unit_id == "4")
                    .fixture()?
                    .pickup_ground_freight = pickup;
                let second = holds(&scenario, PlayerNumber::Player2)?;
                let mut turns = Turns::default();
                turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
                turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
                let truck = vehicle(&mut scenario, "4")?;
                assert_eq!(truck.board_position(), Some(Coordinate::new(4, 8)));
                if pickup.is_some() {
                    assert_eq!(
                        truck.supply_cargo.first().fixture()?.current,
                        expected_stock
                    );
                    assert_eq!(truck.supply_cargo.first().fixture()?.kind, kind);
                    assert!(scenario.supply_crates.is_empty());
                } else {
                    assert!(truck.supply_cargo.is_empty());
                    assert_eq!(scenario.supply_crates.len(), 1);
                }
            }
        }
        Ok(())
    }

    #[test]
    fn ground_pickup_validates_resource_capacity_and_excludes_unloading() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.units.retain(|unit| {
            unit.id() == "1" || unit.id() == "4" || unit.player_number() == PlayerNumber::Player2
        });
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(3, 8));
        scenario.supply_crates.push(GroundSupplyCrate {
            position: Coordinate::new(3, 8),
            stock: supplies::CargoStock::new(ResourceKind::Supply, 23),
        });
        let mut own = holds(&scenario, PlayerNumber::Player1)?;
        let truck_order = own
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?;
        truck_order.pickup_ground_freight = Some(ResourceKind::Fuel);
        assert!(validate(&scenario, PlayerNumber::Player1, own.clone()).is_err());
        own.iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .pickup_ground_freight = Some(ResourceKind::Supply);
        validate(&scenario, PlayerNumber::Player1, own.clone()).fixture()?;
        own.iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .load_crates = Some(1);
        assert!(validate(&scenario, PlayerNumber::Player1, own.clone()).is_err());
        own.iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .load_crates = None;
        vehicle(&mut scenario, "4")?.supply_cargo =
            vec![supplies::CargoStock::new(ResourceKind::Supply, 20)];
        let truck_order = own
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?;
        truck_order.crate_unloads = Some(vec![CrateUnloadInput {
            cargo_index: 0,
            destination: CoordinateInput { x: 2, y: 8 },
        }]);
        assert!(validate(&scenario, PlayerNumber::Player1, own.clone()).is_err());
        own.iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .crate_unloads = None;
        set_path(&mut own, "1", &[(3, 7), (3, 8)])?;
        assert!(validate(&scenario, PlayerNumber::Player1, own.clone()).is_err());
        vehicle(&mut scenario, "4")?.supply_cargo.clear();
        validate(&scenario, PlayerNumber::Player1, own.clone()).fixture()?;
        // A boarding passenger and a ground pickup already use both berths.
        scenario.buildings = vec![Building::new(
            BuildingKind::Supply,
            Coordinate::new(3, 8),
            None,
        )];
        let mut mixed = own.clone();
        mixed
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .load_crates = Some(1);
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, mixed).err(),
            Some("the truck has no room for another unit.")
        );
        vehicle(&mut scenario, "4")?.supply_cargo =
            vec![supplies::CargoStock::new(ResourceKind::Supply, 20); 2];
        assert!(validate(&scenario, PlayerNumber::Player1, own).is_err());
        Ok(())
    }

    #[test]
    fn mixed_pickup_reserves_both_berths_and_collects_independent_stock() -> TestResult {
        let definition = MapDefinition::parse(
            r#"{
            "width": 4, "height": 2, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 0, "y": 0}, "kind": "Refinery", "owner": "Player1"},
                {"position": {"x": 1, "y": 0}, "kind": "Supply"},
                {"position": {"x": 2, "y": 0}, "kind": "Fuel"}
            ],
            "units": [
                {"id": 1, "position": {"x": 1, "y": 0}, "playerNumber": "Player1", "kind": "Truck"}
            ]
        }"#,
        )
        .fixture()?;
        let red = PlayerNumber::Player1;
        let ground = supplies::CargoStock::new(ResourceKind::Supply, 23);
        for (x, stock) in [
            (0, supplies::CargoStock::new(ResourceKind::Fuel, 256)),
            (1, supplies::CargoStock::new(ResourceKind::Supply, 256)),
            (2, supplies::CargoStock::new(ResourceKind::Fuel, 1024)),
        ] {
            let mut board = definition.scenario().fixture()?;
            let truck = board.units.first_mut().fixture()?;
            let id = truck.unit_id();
            let position = Coordinate::new(x, 0);
            truck.move_to(position);
            board.supply_crates.push(GroundSupplyCrate {
                position,
                stock: ground.clone(),
            });
            let mut orders = holds(&board, red)?;
            let order = orders.first_mut().fixture()?;
            order.pickup_ground_freight = Some(ground.kind);
            order.load_crates = Some(2);
            assert_eq!(
                validate(&board, red, orders.clone()).err(),
                Some("the truck has no room for these crates.")
            );
            orders.first_mut().fixture()?.load_crates = Some(1);
            let accepted = validate(&board, red, orders.clone())?;
            let supply = accepted.first().fixture()?.supply().fixture()?;
            assert_eq!(supply.occupied_berths_after(0), 2);
            let loads = [(id, supply.clone())];

            let mut no_crate = board.clone();
            no_crate.supply_crates.clear();
            assert!(validate(&no_crate, red, orders.clone()).is_err());
            supplies::resolve_without_issues(&mut no_crate, &loads, 1);
            assert_eq!(
                no_crate.units.first().fixture()?.supply_cargo,
                vec![stock.clone()]
            );

            let mut no_building = board.clone();
            no_building.buildings.clear();
            assert!(validate(&no_building, red, orders).is_err());
            supplies::resolve_without_issues(&mut no_building, &loads, 1);
            assert_eq!(
                no_building.units.first().fixture()?.supply_cargo,
                vec![ground.clone()]
            );

            let changes = supplies::resolve_without_issues(&mut board, &loads, 1);
            assert_eq!(
                changes[red.index()],
                vec![GroundFreightChange::PickedUp(position)]
            );
            assert!(board.supply_crates.is_empty());
            assert_eq!(
                board.units.first().fixture()?.supply_cargo,
                vec![ground.clone(), stock]
            );
            if x == 0 {
                assert_eq!(supplies::refinery_fuel_at(&board, position, red), Some(0));
            }
        }
        Ok(())
    }

    #[test]
    fn fuel_depots_allow_fuel_drum_loading() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut fuel_depot = scenario.buildings.first().fixture()?.clone();
        fuel_depot.kind = BuildingKind::Fuel;
        fuel_depot.stock = supplies::ResourceStock::depot(ResourceKind::Fuel);
        fuel_depot.position = Coordinate::new(1, 8);
        scenario.buildings.push(fuel_depot);
        let position = scenario
            .buildings
            .iter()
            .find(|depot| depot.kind == BuildingKind::Fuel)
            .fixture()?
            .position;
        vehicle(&mut scenario, "4")?.move_to(position);
        let mut orders = holds(&scenario, PlayerNumber::Player1)?;
        orders
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .load_crates = Some(1);
        assert!(validate(&scenario, PlayerNumber::Player1, orders).is_ok());
        Ok(())
    }

    #[test]
    fn refinery_loading_validates_the_owner_and_reserves_a_specific_destination() -> TestResult<()>
    {
        let definition = MapDefinition::parse(
            r#"{
                "width": 5, "height": 2, "theme": "GreenForest", "features": [],
                "depots": [
                    {"position": {"x": 1, "y": 0}, "kind": "Refinery", "owner": "Player1"},
                    {"position": {"x": 3, "y": 0}, "kind": "Refinery", "owner": "Player2"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 2, "y": 0}, "playerNumber": "Player1", "kind": "Truck"}
                ]
            }"#,
        )
        .fixture()?;
        let mut scenario = definition.scenario().fixture()?;
        let red = PlayerNumber::Player1;
        let mut orders = holds(&scenario, red)?;
        orders.first_mut().fixture()?.load_crates = Some(1);
        set_path(&mut orders, "1", &[(2, 0), (3, 0)])?;
        assert!(validate(&scenario, red, orders.clone()).is_err());

        set_path(&mut orders, "1", &[(2, 0), (1, 0)])?;
        let accepted = validate(&scenario, red, orders.clone()).fixture()?;
        assert!(match accepted.first().fixture()?.supply() {
            Some(SupplyOrder::LoadBuilding {
                position,
                source: BuildingLoad::Refinery { fuel },
            }) => {
                *position == Coordinate::new(1, 0) && *fuel == 256
            }
            _ => false,
        });
        let position = Coordinate::new(1, 0);
        assert_eq!(
            supplies::refinery_fuel_at(&scenario, position, red),
            Some(256)
        );

        scenario.buildings.first_mut().fixture()?.sabotage();
        assert!(validate(&scenario, red, orders).is_err());
        assert_eq!(supplies::refinery_fuel_at(&scenario, position, red), None);
        Ok(())
    }

    #[test]
    fn refinery_orders_keep_exact_amounts_across_multiple_trucks() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 8, "height": 4, "theme": "GreenForest", "features": [],
                "depots": [
                    {"position": {"x": 0, "y": 0}, "kind": "Refinery", "owner": "Player1"},
                    {"position": {"x": 1, "y": 0}, "kind": "Refinery", "owner": "Player1"},
                    {"position": {"x": 0, "y": 1}, "kind": "Fuel"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 1, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 3, "position": {"x": 7, "y": 3}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let red = PlayerNumber::Player1;
        let first = Coordinate::new(0, 0);
        let second = Coordinate::new(1, 0);
        board.buildings.first_mut().fixture()?.stock.current = 1536;
        board.buildings.get_mut(1).fixture()?.stock.current = 512;
        let mut orders = holds(&board, red)?;
        for (count, fuel) in [(0, 1), (1, -1), (1, 0), (1, 1025), (2, 1024)] {
            let mut invalid = orders.clone();
            let truck = invalid.first_mut().fixture()?;
            truck.load_crates = Some(count);
            truck.refinery_fuel = Some(fuel);
            assert!(validate(&board, red, invalid).is_err());
        }
        let mut two_drums = orders.clone();
        let loader = two_drums.first_mut().fixture()?;
        loader.load_crates = Some(2);
        loader.refinery_fuel = Some(1536);
        let mut one_truck = board.clone();
        resolve_orders(&mut one_truck, &mut Turns::default(), two_drums)?;
        assert_eq!(
            vehicle(&mut one_truck, "1")?.supply_cargo,
            vec![
                supplies::CargoStock::new(ResourceKind::Fuel, 1024),
                supplies::CargoStock::new(ResourceKind::Fuel, 512),
            ]
        );

        assert_eq!(supplies::refinery_fuel_at(&one_truck, first, red), Some(64));
        assert_eq!(
            supplies::refinery_fuel_at(&one_truck, second, red),
            Some(576)
        );

        // The combined stock would cover both orders, but the second
        // refinery cannot borrow any of the first one's surplus.
        for truck in &mut orders {
            truck.load_crates = Some(1);
            truck.refinery_fuel = Some(1024);
        }
        assert_eq!(
            validate(&board, red, orders.clone()).err(),
            Some("this refinery does not have enough fuel for these drums.")
        );
        orders.get_mut(1).fixture()?.refinery_fuel = Some(512);
        let mut depot = orders.clone();
        set_path(&mut depot, "1", &[(0, 0), (0, 1)])?;
        assert_eq!(
            validate(&board, red, depot).err(),
            Some("reserving fuel requires loading drums at a friendly refinery.")
        );
        orders.reverse();
        resolve_orders(&mut board, &mut Turns::default(), orders)?;
        for (id, fuel) in [("1", 1024), ("2", 512)] {
            assert_eq!(
                vehicle(&mut board, id)?.supply_cargo,
                vec![supplies::CargoStock::new(ResourceKind::Fuel, fuel)]
            );
        }
        assert_eq!(supplies::refinery_fuel_at(&board, first, red), Some(576));
        assert_eq!(supplies::refinery_fuel_at(&board, second, red), Some(64));
        Ok(())
    }

    #[test]
    fn freight_loading_limits_use_each_resources_capacity() -> TestResult<()> {
        for (kind, capacity) in [(BuildingKind::Supply, 256), (BuildingKind::Fuel, 1024)] {
            for stock in [0, capacity, capacity + 1] {
                for count in [1, 2] {
                    let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                    let position = Coordinate::new(1, 8);
                    let mut depot = Building::new(kind, position, None);
                    depot.stock.current = stock;
                    scenario.buildings = vec![depot];
                    vehicle(&mut scenario, "4")?.move_to(position);
                    let mut orders = holds(&scenario, PlayerNumber::Player1)?;
                    orders
                        .iter_mut()
                        .find(|order| order.unit_id == "4")
                        .fixture()?
                        .load_crates = Some(count);
                    assert_eq!(
                        validate(&scenario, PlayerNumber::Player1, orders).is_ok(),
                        stock > (count - 1) * capacity,
                        "{kind:?}, stock {stock}, loads {count}"
                    );
                }
            }
        }
        Ok(())
    }

    #[test]
    fn adjacent_depot_loading_is_rejected() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(2, 7));
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .load_crates = Some(1);
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, first).err(),
            Some("loading cargo requires a stocked depot at the destination.")
        );
        Ok(())
    }

    #[test]
    fn supply_orders_reject_invalid_counts_slots_and_shared_berth_overflow() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(2, 8));
        for count in [-1, 3] {
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            first
                .iter_mut()
                .find(|order| order.unit_id == "4")
                .fixture()?
                .load_crates = Some(count);
            assert!(validate(&scenario, PlayerNumber::Player1, first).is_err());
        }
        let truck_id = UnitId::parse("4").fixture()?;
        vehicle(&mut scenario, "1")?.board(truck_id);
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .load_crates = Some(2);
        assert!(validate(&scenario, PlayerNumber::Player1, first).is_err());
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?
            .crate_unloads = Some(vec![CrateUnloadInput {
            cargo_index: 0,
            destination: CoordinateInput { x: 2, y: 9 },
        }]);
        assert!(validate(&scenario, PlayerNumber::Player1, first).is_err());
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first
            .iter_mut()
            .find(|order| order.unit_id == "2")
            .fixture()?
            .load_crates = Some(1);
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, first).err(),
            Some("only on-map trucks can handle freight.")
        );
        Ok(())
    }

    #[test]
    fn concealed_enemy_can_block_crate_unload_without_rejecting_submission() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        scenario.map = Map::from_ascii(".....\n..#..\n.....").fixture()?;
        scenario
            .units
            .retain(|unit| unit.id() == "4" || unit.id() == "9");
        vehicle(&mut scenario, "4")?.move_to(Coordinate::new(2, 0));
        vehicle(&mut scenario, "4")?
            .supply_cargo
            .push(supplies::CargoStock::new(ResourceKind::Supply, 64));
        vehicle(&mut scenario, "9")?.move_to(Coordinate::new(2, 1));
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.crate_unloads = Some(vec![CrateUnloadInput {
            cargo_index: 0,
            destination: CoordinateInput { x: 2, y: 1 },
        }]);
        let second = holds(&scenario, PlayerNumber::Player2)?;
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        assert!(scenario.supply_crates.is_empty());
        assert!(
            turns
                .ground_freight_changes(1, PlayerNumber::Player1)
                .is_empty()
        );
        assert_eq!(
            vehicle(&mut scenario, "4")?
                .supply_cargo
                .first()
                .fixture()?
                .current,
            64
        );
        Ok(())
    }

    fn bombardment_fixture() -> TestResult<Scenario> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let gun = scenario
            .units
            .iter()
            .find(|unit| {
                unit.player_number() == PlayerNumber::Player1 && unit.kind() == UnitKind::FieldGun
            })
            .cloned()
            .fixture()?;
        let target = scenario
            .units
            .iter()
            .find(|unit| {
                unit.player_number() == PlayerNumber::Player2 && unit.kind() == UnitKind::Infantry
            })
            .cloned()
            .fixture()?;
        scenario.units = vec![gun, target];
        scenario.map = Map::new(20, 3, Terrain::Plain, BTreeMap::new()).fixture()?;
        scenario.buildings.clear();
        scenario.supply_crates.clear();
        scenario
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(1, 1));
        scenario
            .units
            .last_mut()
            .fixture()?
            .move_to(Coordinate::new(9, 1));
        Ok(scenario)
    }

    #[test]
    fn shell_hits_destroy_buildings_at_the_kind_threshold_and_leave_freight() -> TestResult<()> {
        for (kind, hits) in [
            (BuildingKind::Fuel, 1),
            (BuildingKind::Supply, 3),
            (BuildingKind::Fortress, 8),
            (BuildingKind::City, 3),
            (BuildingKind::Factory, 3),
            (BuildingKind::Refinery, 2),
        ] {
            for freight_kind in [ResourceKind::Fuel, ResourceKind::Supply] {
                let mut scenario = bombardment_fixture()?;
                let position = Coordinate::new(9, 1);
                scenario
                    .units
                    .last_mut()
                    .fixture()?
                    .move_to(Coordinate::new(19, 1));
                let defender = PlayerNumber::Player2;
                let owner = kind.requires_owner().then_some(defender);
                let depot = Building::new(kind, position, owner);
                assert_eq!(depot.hit_points().current, hits);
                let starting_stock = depot.stock.current;
                scenario.buildings.push(depot);
                let freight = GroundSupplyCrate {
                    position,
                    stock: supplies::CargoStock::new(freight_kind, 128),
                };
                scenario.supply_crates.push(freight.clone());
                let mut turns = Turns::default();
                for hit in 1..=hits {
                    let gun = scenario.units.first_mut().fixture()?;
                    gun.set_supplies_for_test(gun.supplies().maximum());
                    let mut first = holds(&scenario, PlayerNumber::Player1)?;
                    first.first_mut().fixture()?.indirect_fire =
                        Some(CoordinateInput { x: 9, y: 1 });
                    let second = holds(&scenario, PlayerNumber::Player2)?;
                    let number = turns.number;
                    turns.submit(&mut scenario, PlayerNumber::Player1, number, first)?;
                    turns.submit(&mut scenario, PlayerNumber::Player2, number, second)?;
                    let depot = scenario.buildings.first().fixture()?;
                    let destroyed = hit == hits;
                    let remaining_hp = hits - hit;
                    assert_eq!(depot.hit_points().current, remaining_hp);
                    assert_eq!(depot.is_destroyed(), destroyed);
                    assert_eq!(
                        scenario.units.first().fixture()?.position_revealed(),
                        owner == Some(defender)
                    );
                    let expected_purse = match kind {
                        BuildingKind::City => hit.min(hits - 1) * 512,
                        BuildingKind::Supply
                        | BuildingKind::Fuel
                        | BuildingKind::Fortress
                        | BuildingKind::Factory
                        | BuildingKind::Refinery => 0,
                    };
                    assert_eq!(scenario.purse(defender).dollars(), expected_purse);
                    let expected_stock = if destroyed {
                        0
                    } else if kind == BuildingKind::Refinery {
                        starting_stock + FUEL_PER_REFINERY_PER_TURN
                    } else {
                        starting_stock
                    };
                    assert_eq!(depot.stock.current, expected_stock);
                    assert_eq!(scenario.supply_crates, vec![freight.clone()]);
                    let impact = turns
                        .last_resolution
                        .as_ref()
                        .fixture()?
                        .frames
                        .iter()
                        .flat_map(|frame| &frame.indirect_impacts)
                        .next()
                        .fixture()?;
                    assert_eq!(
                        impact.building.as_ref().fixture()?.after.current,
                        remaining_hp
                    );
                    assert!(impact.target.is_none());
                    let visible = visibility::visible_tiles(&scenario, PlayerNumber::Player1);
                    let projected = visibility::observed_resolution(
                        &scenario,
                        PlayerNumber::Player1,
                        &visible,
                        turns.last_resolution.as_ref().fixture()?,
                    );
                    assert!(
                        projected
                            .frames
                            .iter()
                            .flat_map(|frame| &frame.indirect_impacts)
                            .all(|impact| impact.building.is_none())
                    );
                }
            }
        }
        Ok(())
    }

    #[test]
    fn damaging_a_factory_reveals_the_gun_to_its_owner_at_impact() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let owner = PlayerNumber::Player2;
        let origin = Coordinate::new(1, 1);
        let destination = Coordinate::new(9, 1);
        let gun_id = scenario.units.first().fixture()?.unit_id();
        scenario
            .units
            .last_mut()
            .fixture()?
            .move_to(Coordinate::new(19, 1));
        scenario.buildings.push(Building::new(
            BuildingKind::Factory,
            destination,
            Some(owner),
        ));
        let mut observation = visibility::PlayerObservation::new(&scenario, owner);
        let mut orders = holds(&scenario, owner.opponent())?;
        orders.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
        let mut turns = Turns::default();
        resolve_orders(&mut scenario, &mut turns, orders)?;

        observation.resolve(&scenario, owner, turns.last_resolution.as_ref().fixture()?);
        let projected = observation.last_resolution.as_ref().fixture()?;
        let (index, volley) = projected
            .frames
            .iter()
            .enumerate()
            .find(|(_, frame)| !frame.indirect_impacts.is_empty())
            .fixture()?;
        let impact = volley.indirect_impacts.first().fixture()?;
        assert_eq!(impact.building.as_ref().fixture()?.after.current, 2);
        assert_eq!(impact.attacker.as_ref().fixture()?.unit.unit_id(), gun_id);
        assert!(volley.shots.is_empty());
        for (i, frame) in projected.frames.iter().enumerate() {
            assert!(frame.visible_tiles.contains(&destination));
            let gun = frame.units.iter().find(|unit| unit.unit_id() == gun_id);
            assert_eq!(gun.is_some(), i >= index);
            assert_eq!(frame.visible_tiles.contains(&origin), i >= index);
        }
        let visible = visibility::visible_tiles(&scenario, owner);
        let board = visibility::observed_scenario(&scenario, owner, &visible);
        let gun = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == gun_id)
            .fixture()?;
        assert!(gun.resources().is_none());
        assert!(!visible.contains(&Coordinate::new(2, 1)));
        resolve_holds(&mut scenario, &mut turns)?;
        assert!(!visibility::visible_tiles(&scenario, owner).contains(&origin));
        Ok(())
    }

    #[test]
    fn ordinary_direct_fire_at_an_occupant_leaves_its_depot_untouched() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        scenario
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(6, 1));
        scenario.buildings.push(Building::new(
            BuildingKind::Fuel,
            Coordinate::new(9, 1),
            None,
        ));
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.ambush = Some(true);
        first.first_mut().fixture()?.direction = Some(Direction::East);
        let second = holds(&scenario, PlayerNumber::Player2)?;
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        assert!(
            turns
                .last_resolution
                .as_ref()
                .fixture()?
                .frames
                .iter()
                .any(|frame| !frame.shots.is_empty())
        );
        assert_eq!(
            scenario.buildings.first().fixture()?.hit_points().current,
            1
        );
        Ok(())
    }

    #[test]
    fn factory_owner_sees_infantry_before_and_after_sabotage() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let owner = PlayerNumber::Player1;
        let position = Coordinate::new(9, 1);
        let raider = scenario.units.last().fixture()?.unit_id();
        scenario
            .buildings
            .push(Building::new(BuildingKind::Factory, position, Some(owner)));
        let first = holds(&scenario, owner)?;
        let mut second = holds(&scenario, owner.opponent())?;
        second.first_mut().fixture()?.sabotage = Some(true);
        let mut turns = Turns::default();
        turns.submit(&mut scenario, owner, 1, first)?;
        turns.submit(&mut scenario, owner.opponent(), 1, second)?;
        let visible = visibility::visible_tiles(&scenario, owner);
        assert!(visible.contains(&position));
        let projected = visibility::observed_resolution(
            &scenario,
            owner,
            &visible,
            turns.last_resolution.as_ref().fixture()?,
        );
        let index = projected
            .frames
            .iter()
            .position(|frame| frame.sabotages == [position])
            .fixture()?;
        for (i, frame) in projected.frames.iter().enumerate() {
            let infantry = frame
                .units
                .iter()
                .find(|unit| unit.unit_id() == raider)
                .fixture()?;
            assert_eq!(infantry.position_revealed(), i >= index);
            assert!(infantry.resources().is_none());
        }
        resolve_holds(&mut scenario, &mut turns)?;
        assert!(!visibility::visible_tiles(&scenario, owner).contains(&position));
        Ok(())
    }

    #[test]
    fn sabotage_survives_combat_or_fails_with_its_infantry_and_never_blasts_units() -> TestResult<()>
    {
        for entrenched in [false, true] {
            let mut scenario = bombardment_fixture()?;
            let position = Coordinate::new(9, 1);
            scenario
                .buildings
                .push(Building::new(BuildingKind::Supply, position, None));
            let infantry = scenario.units.last_mut().fixture()?;
            let id = infantry.unit_id();
            if entrenched {
                infantry.dig_in();
            }
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
            let mut second = holds(&scenario, PlayerNumber::Player2)?;
            second.first_mut().fixture()?.sabotage = Some(true);
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
            let survivor = scenario.units.iter().find(|unit| unit.unit_id() == id);
            let depot = scenario.buildings.first().fixture()?;
            assert_eq!(depot.is_destroyed(), entrenched);
            if entrenched {
                assert_eq!(survivor.fixture()?.hit_points().current(), 14);
                assert_eq!(depot.stock.current, 0);
            } else {
                assert!(survivor.is_none());
                assert_eq!(depot.hit_points().current, 2);
            }
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let attempts: Vec<_> = resolution
                .events
                .iter()
                .filter(|event| event.kind == TurnEventKind::Sabotage)
                .map(|event| (event.unit_id, event.path.as_slice()))
                .collect();
            assert_eq!(attempts, [(id, [position].as_slice())]);
            // The gun fires from outside sight of the infantry.
            for viewer in PlayerNumber::ALL {
                let visible = visibility::visible_tiles(&scenario, viewer);
                let observed =
                    visibility::observed_resolution(&scenario, viewer, &visible, resolution);
                let sees_attempt = observed
                    .events
                    .iter()
                    .any(|event| event.kind == TurnEventKind::Sabotage);
                assert_eq!(sees_attempt, viewer == PlayerNumber::Player2);
            }
            let sabotages: Vec<_> = resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.sabotages)
                .copied()
                .collect();
            assert_eq!(
                sabotages,
                if entrenched {
                    vec![position]
                } else {
                    Vec::new()
                }
            );
        }
        Ok(())
    }

    #[test]
    fn fortress_loading_is_rejected_and_never_creates_freight() -> TestResult<()> {
        let definition = MapDefinition::parse(r#"{
            "width": 3, "height": 2, "theme": "GreenForest", "features": [],
            "depots": [{"position": {"x": 0, "y": 0}, "kind": "Fortress"}],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck", "direction": null},
                {"id": 2, "position": {"x": 2, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?;
        let mut scenario = definition.scenario().fixture()?;
        let mut inputs = holds(&scenario, PlayerNumber::Player1)?;
        inputs.first_mut().fixture()?.load_crates = Some(1);
        let before = scenario.clone();
        assert_eq!(
            validate(&scenario, PlayerNumber::Player1, inputs).err(),
            Some("loading cargo requires a stocked depot at the destination.")
        );
        assert_eq!(scenario, before);
        // Resolution also rejects a building with no resource identity even if
        // a restored archive were to contain an obsolete nonzero stock.
        scenario.buildings.first_mut().fixture()?.stock =
            supplies::ResourceStock::depot(ResourceKind::Supply);
        let id = scenario.units.first().fixture()?.unit_id();
        let load = SupplyOrder::LoadBuilding {
            position: Coordinate::new(0, 0),
            source: BuildingLoad::Depot(1),
        };
        supplies::resolve_without_issues(&mut scenario, &[(id, load)], 1);
        assert!(scenario.units.first().fixture()?.supply_cargo.is_empty());
        Ok(())
    }

    #[test]
    fn sabotage_refills_only_city_raiders_before_upkeep() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank] {
            check_sabotage_refill(kind)?;
        }
        Ok(())
    }

    fn check_sabotage_refill(raider_kind: UnitKind) -> TestResult<()> {
        let raider = PlayerNumber::Player2;
        let opponent = raider.opponent();
        for (kind, owner) in [
            (BuildingKind::Fuel, None),
            (BuildingKind::Supply, None),
            (BuildingKind::Fortress, None),
            (BuildingKind::City, Some(opponent)),
            (BuildingKind::City, Some(raider)),
            (BuildingKind::Factory, Some(opponent)),
            (BuildingKind::Refinery, Some(opponent)),
        ] {
            let mut scenario = bombardment_fixture()?;
            scenario
                .buildings
                .push(Building::new(kind, Coordinate::new(9, 1), owner));
            let unit = scenario.units.last_mut().fixture()?;
            let id = unit.unit_id();
            *unit = Unit::starting(
                id,
                raider,
                raider_kind,
                Coordinate::new(9, 1),
                Some(Direction::West),
            );
            unit.set_supplies_for_test(unit.supplies().upkeep_per_turn());
            let supplies = unit.supplies();
            let nearby_id = UnitId::parse("99").fixture()?;
            let mut nearby = Unit::starting(
                nearby_id,
                raider,
                UnitKind::Infantry,
                Coordinate::new(8, 1),
                Some(Direction::West),
            );
            nearby.set_supplies_for_test(50);
            let nearby_supplies = nearby.supplies();
            scenario.units.push(nearby);
            let first = holds(&scenario, opponent)?;
            let mut second = holds(&scenario, raider)?;
            second.first_mut().fixture()?.sabotage = Some(true);
            let mut turns = Turns::default();
            turns.submit(&mut scenario, opponent, 1, first)?;
            turns.submit(&mut scenario, raider, 1, second)?;
            assert!(scenario.buildings.first().fixture()?.is_destroyed());
            let raider_unit = scenario
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?;
            assert_eq!(raider_unit.position_revealed(), owner == Some(opponent));
            let supplies_before_upkeep = if kind == BuildingKind::City {
                supplies.maximum()
            } else {
                supplies.current()
            };
            assert_eq!(
                raider_unit.supplies().current(),
                supplies_before_upkeep - supplies.upkeep_per_turn()
            );
            assert_eq!(
                scenario
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == nearby_id)
                    .fixture()?
                    .supplies()
                    .current(),
                nearby_supplies.current() - nearby_supplies.upkeep_per_turn()
            );
            let report = turns
                .last_resolution
                .as_ref()
                .fixture()?
                .reports
                .iter()
                .find(|report| report.player_number == raider)
                .fixture()?;
            assert_eq!(
                report.supplies_consumed,
                supplies.upkeep_per_turn() + nearby_supplies.upkeep_per_turn()
            );
            let mut repeated = holds(&scenario, raider)?;
            repeated.first_mut().fixture()?.sabotage = Some(true);
            assert!(validate(&scenario, raider, repeated).is_err());
        }
        Ok(())
    }

    #[test]
    fn city_destroyed_by_indirect_fire_cannot_be_raided() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let position = Coordinate::new(9, 1);
        let attacker = PlayerNumber::Player1;
        let raider = attacker.opponent();
        let mut city = Building::new(BuildingKind::City, position, Some(attacker));
        city.take_structural_hit();
        city.take_structural_hit();
        scenario.buildings.push(city);
        let infantry = scenario.units.last_mut().fixture()?;
        infantry.dig_in();
        infantry.set_supplies_for_test(20);
        let id = infantry.unit_id();
        let before = infantry.supplies();
        let mut first = holds(&scenario, attacker)?;
        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput {
            x: position.x(),
            y: position.y(),
        });
        let mut second = holds(&scenario, raider)?;
        second.first_mut().fixture()?.sabotage = Some(true);
        let mut turns = Turns::default();
        turns.submit(&mut scenario, attacker, 1, first)?;
        turns.submit(&mut scenario, raider, 1, second)?;
        assert!(scenario.buildings.first().fixture()?.is_destroyed());
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(
            resolution
                .events
                .iter()
                .any(|event| event.unit_id == id && event.kind == TurnEventKind::Sabotage)
        );
        assert!(
            resolution
                .frames
                .iter()
                .all(|frame| frame.sabotages.is_empty())
        );
        // The shell hits enemy infantry, but their sabotage never takes place.
        assert!(scenario.units.first().fixture()?.position_revealed());
        let infantry = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == id)
            .fixture()?;
        assert!(!infantry.position_revealed());
        assert_eq!(
            infantry.supplies().current(),
            before.current() - before.upkeep_per_turn()
        );
        Ok(())
    }

    #[test]
    fn sabotage_rejects_other_actions_and_ineligible_units_without_mutating_the_board()
    -> TestResult<()> {
        for action in 0..13 {
            let mut scenario = bombardment_fixture()?;
            scenario.buildings.push(Building::new(
                BuildingKind::Supply,
                Coordinate::new(9, 1),
                None,
            ));
            let mut inputs = holds(&scenario, PlayerNumber::Player2)?;
            let input = inputs.first_mut().fixture()?;
            input.sabotage = Some(true);
            match action {
                0 => input.dig_in = Some(true),
                1 => input.ambush = Some(true),
                2 => input.stand_ground = Some(true),
                3 => input.attack_move = Some(true),
                4 => input.indirect_fire = Some(CoordinateInput { x: 1, y: 1 }),
                5 => input.direction = Some(Direction::West),
                6 => input.path.push(CoordinateInput { x: 8, y: 1 }),
                7 => input.load_crates = Some(1),
                8 => input.pickup_ground_freight = Some(ResourceKind::Supply),
                9 => scenario.buildings.clear(),
                10 => scenario
                    .units
                    .last_mut()
                    .fixture()?
                    .set_supplies_for_test(0),
                11 => {
                    let unit = scenario.units.last_mut().fixture()?;
                    *unit = Unit::starting(
                        unit.unit_id(),
                        unit.player_number(),
                        UnitKind::FieldGun,
                        Coordinate::new(9, 1),
                        Some(Direction::West),
                    );
                }
                _ => scenario
                    .units
                    .last_mut()
                    .fixture()?
                    .board(UnitId::parse("4").fixture()?),
            }
            let before = scenario.clone();
            assert!(
                validate(&scenario, PlayerNumber::Player2, inputs).is_err(),
                "accepted action {action}"
            );
            assert_eq!(scenario, before);
        }
        Ok(())
    }

    #[test]
    fn covering_ambush_does_not_reveal_a_forest_attacker_whose_target_dies() -> TestResult {
        let definition = MapDefinition::parse(r#"{
            "width": 8, "height": 8, "theme": "GreenForest",
            "features": [{"position": {"x": 2, "y": 3}, "terrain": "Forest"}],
            "depots": [],
            "units": [
                {"id": 1, "position": {"x": 2, "y": 3}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 3, "y": 3}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"},
                {"id": 3, "position": {"x": 4, "y": 3}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 4, "position": {"x": 3, "y": 2}, "playerNumber": "Player1", "kind": "FieldGun", "direction": "East"},
                {"id": 5, "position": {"x": 6, "y": 6}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?;
        let mut scenario = definition.scenario().fixture()?;
        let red = PlayerNumber::Player1;
        let blue = PlayerNumber::Player2;
        let mut red_orders = holds(&scenario, red)?;
        let mut blue_orders = holds(&scenario, blue)?;
        // Both infantry attack east in place. The gun kills #2 before either can fire.
        for attack in [
            red_orders.first_mut().fixture()?,
            blue_orders.first_mut().fixture()?,
        ] {
            attack.attack_move = Some(true);
            attack.direction = Some(Direction::East);
        }
        let gun = red_orders
            .iter_mut()
            .find(|order| order.unit_id == "4")
            .fixture()?;
        gun.ambush = Some(true);
        gun.direction = Some(Direction::South);

        let mut turns = Turns::default();
        turns.submit(&mut scenario, red, 1, red_orders)?;
        turns.submit(&mut scenario, blue, 1, blue_orders)?;
        let resolution = turns.last_resolution.as_ref().fixture()?;
        let mut shots = resolution.frames.iter().flat_map(|frame| &frame.shots);
        let shot = shots.next().fixture()?;
        assert_eq!(shot.kind, CombatKind::Ambush);
        assert_eq!(shot.attacker.id(), "4");
        assert_eq!(shot.target.id(), "2");
        assert_eq!(shot.target_health.after.current(), 0);
        assert!(shots.next().is_none());

        let visible = visibility::visible_tiles(&scenario, blue);
        let playback = visibility::observed_resolution(&scenario, blue, &visible, resolution);
        assert!(playback.frames.iter().any(|frame| !frame.shots.is_empty()));
        for (index, frame) in playback.frames.iter().enumerate() {
            assert!(
                frame.units.iter().all(|unit| unit.id() != "1"),
                "forest infantry visible in frame {index}"
            );
        }
        Ok(())
    }

    #[test]
    fn concealed_ambusher_is_revealed_in_the_lethal_volley_and_remaining_frames() -> TestResult<()>
    {
        let definition = MapDefinition::parse(r#"{
            "width": 4, "height": 3, "theme": "GreenForest",
            "features": [{"position": {"x": 2, "y": 0}, "terrain": "Forest"}],
            "depots": [],
            "units": [
                {"id": 1, "position": {"x": 2, "y": 0}, "playerNumber": "Player1", "kind": "Tank", "direction": "South"},
                {"id": 2, "position": {"x": 1, "y": 1}, "playerNumber": "Player2", "kind": "Tank", "direction": "East"}
            ]
        }"#).fixture()?;
        let mut scenario = definition.scenario().fixture()?;
        let shooter_id = scenario.units.first().fixture()?.unit_id();
        scenario.units.get_mut(1).fixture()?.take_damage(8);
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.ambush = Some(true);
        first.first_mut().fixture()?.direction = Some(Direction::South);
        let mut second = holds(&scenario, PlayerNumber::Player2)?;
        second
            .first_mut()
            .fixture()?
            .path
            .push(CoordinateInput { x: 2, y: 1 });
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        let visible = visibility::visible_tiles(&scenario, PlayerNumber::Player2);
        let projected = visibility::observed_resolution(
            &scenario,
            PlayerNumber::Player2,
            &visible,
            turns.last_resolution.as_ref().fixture()?,
        );
        let firing_index = projected
            .frames
            .iter()
            .position(|frame| !frame.shots.is_empty())
            .fixture()?;
        for frame in projected.frames.iter().take(firing_index) {
            assert!(frame.units.iter().all(|unit| unit.unit_id() != shooter_id));
        }
        let volley = projected.frames.get(firing_index).fixture()?;
        assert_eq!(volley.losses.len(), 1);
        assert_eq!(
            volley
                .shots
                .first()
                .fixture()?
                .target_health
                .after
                .current(),
            0
        );
        for frame in projected.frames.iter().skip(firing_index) {
            let shooter = frame
                .units
                .iter()
                .find(|unit| unit.unit_id() == shooter_id)
                .fixture()?;
            assert!(shooter.resources().is_none());
            assert!(frame.visible_tiles.contains(&Coordinate::new(2, 0)));
            assert!(!frame.visible_tiles.contains(&Coordinate::new(3, 0)));
        }
        Ok(())
    }

    #[test]
    fn nonlethal_indirect_hits_reveal_or_renew_the_gun_but_misses_do_not() -> TestResult<()> {
        for gun_player in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let enemy_player = gun_player.opponent();
            for terrain in [Terrain::Plain, Terrain::Forest] {
                for hit in [false, true] {
                    for previously_revealed in [false, true] {
                        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
                        scenario.map = Map::new(
                            20,
                            3,
                            Terrain::Plain,
                            BTreeMap::from([(Coordinate::new(1, 1), terrain)]),
                        )
                        .fixture()?;
                        scenario.buildings.clear();
                        let mut gun = scenario
                            .units
                            .iter()
                            .find(|unit| {
                                unit.player_number() == gun_player
                                    && unit.kind() == UnitKind::FieldGun
                            })
                            .cloned()
                            .fixture()?;
                        let mut target = scenario
                            .units
                            .iter()
                            .find(|unit| {
                                unit.player_number() == enemy_player
                                    && unit.kind() == UnitKind::Infantry
                            })
                            .cloned()
                            .fixture()?;
                        gun.move_to(Coordinate::new(1, 1));
                        target.move_to(Coordinate::new(9, 1));
                        target.dig_in();
                        if previously_revealed {
                            gun.reveal_position();
                        }
                        let gun_id = gun.unit_id();
                        let target_id = target.unit_id();
                        scenario.units = vec![gun, target];
                        let mut first = holds(&scenario, gun_player)?;
                        let destination = Coordinate::new(if hit { 9 } else { 8 }, 1);
                        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput {
                            x: destination.x(),
                            y: destination.y(),
                        });
                        let second = holds(&scenario, enemy_player)?;
                        let mut turns = Turns::default();
                        turns.submit(&mut scenario, gun_player, 1, first)?;
                        turns.submit(&mut scenario, enemy_player, 1, second)?;
                        let visible = visibility::visible_tiles(&scenario, enemy_player);
                        let origin = Coordinate::new(1, 1);
                        assert_eq!(visible.contains(&origin), hit);
                        let observed =
                            visibility::observed_scenario(&scenario, enemy_player, &visible);
                        let gun = observed.units.iter().find(|unit| unit.unit_id() == gun_id);
                        assert_eq!(gun.is_some(), hit);
                        assert_eq!(scenario.units.first().fixture()?.position_revealed(), hit);
                        let projected = visibility::observed_resolution(
                            &scenario,
                            enemy_player,
                            &visible,
                            turns.last_resolution.as_ref().fixture()?,
                        );
                        let frames = &projected.frames;
                        let sees_gun = |frame: &TurnFrame| {
                            frame.units.iter().any(|unit| unit.unit_id() == gun_id)
                        };
                        assert_eq!(sees_gun(frames.first().fixture()?), previously_revealed);
                        assert_eq!(sees_gun(frames.last().fixture()?), hit);
                        let volley = frames
                            .iter()
                            .find(|frame| !frame.indirect_impacts.is_empty())
                            .fixture()?;
                        let visible_at_impact = hit || previously_revealed;
                        assert_eq!(sees_gun(volley), visible_at_impact);
                        assert_eq!(volley.visible_tiles.contains(&origin), visible_at_impact);
                        assert_eq!(volley.shots.len(), usize::from(hit));
                        assert_eq!(volley.indirect_impacts.len(), 1);
                        let impact = volley.indirect_impacts.first().fixture()?;
                        assert_eq!(impact.destination, destination);
                        assert_eq!(
                            impact.attacker.as_ref().map(|gun| gun.unit.unit_id()),
                            visible_at_impact.then_some(gun_id)
                        );
                        assert_eq!(impact.target.is_some(), hit);
                        if let Some(target) = &impact.target {
                            assert_eq!(target.unit.unit_id(), target_id);
                            assert_eq!(target.health.before.current(), 16);
                            assert!((1..16).contains(&target.health.after.current()));
                            assert!(target.unit.resources().is_none());
                            assert!(gun.fixture()?.resources().is_none());
                        }
                    }
                }
            }
        }
        Ok(())
    }

    #[test]
    fn indirect_fire_resolves_final_occupancy_and_spends_on_misses() -> TestResult<()> {
        for (aim_x, moves, hits) in [
            (9, false, true),
            (8, false, false),
            (9, true, false),
            (8, true, true),
        ] {
            let mut scenario = bombardment_fixture()?;
            let initial = scenario.units.first().fixture()?.supplies();
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: aim_x, y: 1 });
            let mut second = holds(&scenario, PlayerNumber::Player2)?;
            if moves {
                second
                    .first_mut()
                    .fixture()?
                    .path
                    .push(CoordinateInput { x: 8, y: 1 });
            }
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let shots: Vec<_> = resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .collect();
            assert_eq!(shots.len(), usize::from(hits));
            if hits {
                assert_eq!(shots.first().fixture()?.kind, CombatKind::IndirectFire);
            }
            assert_eq!(
                scenario.units.first().fixture()?.supplies().current(),
                initial.current() - 108
            );
        }
        Ok(())
    }

    #[test]
    fn indirect_fire_confirms_hits_on_previously_revealed_units() -> TestResult<()> {
        for terrain in [Terrain::Plain, Terrain::Forest] {
            let mut scenario = bombardment_fixture()?;
            scenario.map = Map::new(20, 3, terrain, BTreeMap::new()).fixture()?;
            scenario.units.get_mut(1).fixture()?.reveal_position();
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
            let second = holds(&scenario, PlayerNumber::Player2)?;
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
            let visible = visibility::visible_tiles(&scenario, PlayerNumber::Player1);
            let projected = visibility::observed_resolution(
                &scenario,
                PlayerNumber::Player1,
                &visible,
                turns.last_resolution.as_ref().fixture()?,
            );
            let shots: Vec<_> = projected
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .collect();
            assert_eq!(shots.len(), 1);
            let hit = shots.first().fixture()?;
            assert_eq!(hit.kind, CombatKind::IndirectFire);
            assert!(hit.target.resources().is_none());
            assert!(projected.reports.first().fixture()?.damage_inflicted > 0);
        }
        Ok(())
    }

    #[test]
    fn indirect_fire_hidden_hits_stay_unconfirmed_for_shooter() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
        let second = holds(&scenario, PlayerNumber::Player2)?;
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        let player = PlayerNumber::Player1;
        let projected = visibility::observed_resolution(
            &scenario,
            player,
            &visibility::visible_tiles(&scenario, player),
            turns.last_resolution.as_ref().fixture()?,
        );
        for frame in &projected.frames {
            assert!(
                frame
                    .units
                    .iter()
                    .all(|unit| unit.player_number() == player)
            );
            assert!(frame.shots.is_empty());
            assert!(frame.losses.is_empty());
            assert!(
                frame
                    .indirect_impacts
                    .iter()
                    .all(|impact| impact.target.is_none())
            );
        }
        let report = projected.reports.first().fixture()?;
        assert_eq!(report.damage_inflicted, 0);
        assert_eq!(report.enemy_units_destroyed, 0);
        Ok(())
    }

    #[test]
    fn lethal_indirect_fire_reveals_the_gun_from_impact_through_the_following_turn()
    -> TestResult<()> {
        let definition = MapDefinition::parse(
            r#"{
                "width": 16, "height": 3, "theme": "GreenForest",
                "features": [{"position":{"x":1,"y":1},"terrain":"Forest"}], "depots": [],
                "units": [
                    {"id":1,"position":{"x":1,"y":1},"playerNumber":"Player1","kind":"FieldGun","direction":"East"},
                    {"id":2,"position":{"x":9,"y":1},"playerNumber":"Player2","kind":"Infantry","direction":"West"},
                    {"id":3,"position":{"x":15,"y":1},"playerNumber":"Player2","kind":"Infantry","direction":"West"}
                ]
            }"#,
        )
        .fixture()?;
        let mut scenario = definition.scenario().fixture()?;
        let gun = scenario.units.first().fixture()?;
        let gun_id = gun.unit_id();
        let origin = gun.board_position().fixture()?;
        let target_id = scenario.units.get(1).fixture()?.unit_id();
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
        let defender = PlayerNumber::Player2;
        let second = holds(&scenario, defender)?;
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, defender, 1, second)?;
        let visible = visibility::visible_tiles(&scenario, defender);
        assert!(visible.contains(&origin));
        assert!(!visible.contains(&Coordinate::new(2, 1)));
        let observed = visibility::observed_scenario(&scenario, defender, &visible);
        assert!(observed.units.iter().any(|unit| unit.unit_id() == gun_id));

        let projected = visibility::observed_resolution(
            &scenario,
            defender,
            &visible,
            turns.last_resolution.as_ref().fixture()?,
        );
        let (firing_index, volley) = projected
            .frames
            .iter()
            .enumerate()
            .find(|(_, frame)| !frame.indirect_impacts.is_empty())
            .fixture()?;
        let gun_visible = |frame: &TurnFrame| {
            frame.visible_tiles.contains(&origin)
                && frame.units.iter().any(|unit| unit.unit_id() == gun_id)
        };
        assert!(projected.frames.iter().take(firing_index).all(|frame| {
            !frame.visible_tiles.contains(&origin)
                && frame.units.iter().all(|unit| unit.unit_id() != gun_id)
        }));
        assert!(projected.frames.iter().skip(firing_index).all(gun_visible));
        let shot = volley.shots.first().fixture()?;
        assert_eq!(shot.origin, origin);
        assert!(shot.target_health.is_lethal());
        let impact = volley.indirect_impacts.first().fixture()?;
        let attacker = impact.attacker.as_ref().fixture()?;
        assert_eq!(attacker.unit.unit_id(), gun_id);
        assert!(attacker.unit.resources().is_none());
        let target = impact.target.as_ref().fixture()?;
        assert_eq!(target.unit.unit_id(), target_id);
        assert_eq!(target.health.before.current(), 16);
        assert_eq!(target.health.after.current(), 0);
        assert!(target.unit.resources().is_none());
        let UnitLoss::Combat(loss) = volley.losses.first().fixture()? else {
            return Err("artillery loss did not identify the revealed gun".into());
        };
        assert_eq!(loss.kind, CombatKind::IndirectFire);
        assert_eq!(loss.unit.unit_id(), target_id);
        assert_eq!(loss.attacker.unit_id(), gun_id);

        resolve_holds(&mut scenario, &mut turns)?;
        let visible = visibility::visible_tiles(&scenario, defender);
        assert!(!visible.contains(&origin));
        let following = visibility::observed_resolution(
            &scenario,
            defender,
            &visible,
            turns.last_resolution.as_ref().fixture()?,
        );
        assert!(gun_visible(following.frames.first().fixture()?));
        assert!(!gun_visible(following.frames.last().fixture()?));
        Ok(())
    }

    #[test]
    fn indirect_fire_validation_checks_kind_bounds_range_and_exclusive_action() -> TestResult<()> {
        let scenario = bombardment_fixture()?;
        for target in [
            CoordinateInput { x: -1, y: 1 },
            CoordinateInput { x: 20, y: 1 },
            CoordinateInput { x: 11, y: 1 },
        ] {
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            first.first_mut().fixture()?.indirect_fire = Some(target);
            assert!(validate(&scenario, PlayerNumber::Player1, first).is_err());
        }
        let mut second = holds(&scenario, PlayerNumber::Player2)?;
        second.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 1, y: 1 });
        assert!(validate(&scenario, PlayerNumber::Player2, second).is_err());
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 10, y: 1 });
        assert!(validate(&scenario, PlayerNumber::Player1, first).is_ok());
        for action in 0..4 {
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            let order = first.first_mut().fixture()?;
            order.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
            match action {
                0 => order.path.push(CoordinateInput { x: 2, y: 1 }),
                1 => order.stand_ground = Some(true),
                2 => order.direction = Some(Direction::East),
                _ => order.load_crates = Some(1),
            }
            assert!(validate(&scenario, PlayerNumber::Player1, first).is_err());
        }
        for (supplies, valid) in [(107, false), (108, true)] {
            let mut depleted = scenario.clone();
            depleted
                .units
                .first_mut()
                .fixture()?
                .set_supplies_for_test(supplies);
            let mut first = holds(&depleted, PlayerNumber::Player1)?;
            first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
            assert_eq!(
                validate(&depleted, PlayerNumber::Player1, first).is_ok(),
                valid
            );
        }
        Ok(())
    }

    #[test]
    fn indirect_fire_can_hit_friendly_units() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let mut friendly = scenario.units.first().cloned().fixture()?;
        // Target the firing gun itself: an allied occupied tile is still legal.
        friendly.rotate(Direction::West);
        *scenario.units.first_mut().fixture()? = friendly;
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 1, y: 1 });
        let second = holds(&scenario, PlayerNumber::Player2)?;
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        let shot = turns
            .last_resolution
            .as_ref()
            .fixture()?
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .next()
            .fixture()?;
        assert_eq!(shot.attacker.unit_id(), shot.target.unit_id());
        assert!(shot.damage > 0);
        Ok(())
    }

    #[test]
    fn city_strike_stays_visible_on_both_blind_hits_and_misses() -> TestResult<()> {
        let player = PlayerNumber::Player1;
        let enemy = player.opponent();
        let city_position = Coordinate::new(5, 1);
        let blind_target = Coordinate::new(9, 1);
        let enemy_gun = Coordinate::new(12, 1);
        for hit in [false, true] {
            let mut scenario = bombardment_fixture()?;
            let mut city = Building::new(BuildingKind::City, city_position, Some(player));
            city.take_structural_hit();
            city.take_structural_hit();
            scenario.buildings.push(city);
            if !hit {
                scenario
                    .units
                    .last_mut()
                    .fixture()?
                    .move_to(Coordinate::new(10, 1));
            }
            scenario.units.push(Unit::starting(
                UnitId::parse("99").fixture()?,
                enemy,
                UnitKind::FieldGun,
                enemy_gun,
                Some(Direction::West),
            ));
            let mut first = holds(&scenario, player)?;
            first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput {
                x: blind_target.x(),
                y: blind_target.y(),
            });
            let mut second = holds(&scenario, enemy)?;
            second.last_mut().fixture()?.indirect_fire = Some(CoordinateInput {
                x: city_position.x(),
                y: city_position.y(),
            });
            let mut turns = Turns::default();
            turns.submit(&mut scenario, player, 1, first)?;
            turns.submit(&mut scenario, enemy, 1, second)?;
            let resolution = turns.last_resolution.as_ref().fixture()?;
            let landing = resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.indirect_impacts)
                .find(|impact| impact.destination == blind_target)
                .fixture()?;
            assert_eq!(landing.target.is_some(), hit);

            let visible = visibility::visible_tiles(&scenario, player);
            let projected =
                visibility::observed_resolution(&scenario, player, &visible, resolution);
            let mut frames = projected.frames.iter();
            let opening = frames.next().fixture()?;
            let volley = frames
                .find(|frame| !frame.indirect_impacts.is_empty())
                .fixture()?;
            assert!(opening.visible_tiles.contains(&city_position));
            assert!(!opening.visible_tiles.contains(&blind_target));
            let mut volley_sight = opening.visible_tiles.clone();
            volley_sight.push(enemy_gun);
            volley_sight.sort();
            assert_eq!(volley.visible_tiles, volley_sight);
            let pause = frames.next().fixture()?;
            let settlement = frames.next().fixture()?;
            assert_eq!(pause.visible_tiles, volley_sight);
            assert!(!settlement.visible_tiles.contains(&city_position));
            assert!(settlement.visible_tiles.contains(&enemy_gun));
            assert_eq!(volley.indirect_impacts.len(), 2);
            let strike = volley
                .indirect_impacts
                .iter()
                .find(|impact| impact.destination == city_position)
                .fixture()?;
            let attacker = &strike.attacker.as_ref().fixture()?.unit;
            assert_eq!(attacker.board_position(), Some(enemy_gun));
            assert!(attacker.resources().is_none());
            let damage = strike.building.as_ref().fixture()?;
            assert_eq!(damage.before.current, 1);
            assert_eq!(damage.after.current, 0);
            assert!(
                volley
                    .indirect_impacts
                    .iter()
                    .all(|impact| impact.target.is_none())
            );
            assert!(volley.shots.is_empty());
            assert!(volley.losses.is_empty());
            let report = projected.reports.first().fixture()?;
            assert_eq!(report.damage_inflicted, 0);
            assert_eq!(report.enemy_units_destroyed, 0);
        }
        Ok(())
    }

    #[test]
    fn observer_killed_in_an_earlier_volley_cannot_see_a_later_landing() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        let observer = scenario.units.last_mut().fixture()?;
        observer.move_to(Coordinate::new(3, 1));
        let viewer = observer.player_number();
        let attacker = viewer.opponent();
        scenario.units.push(Unit::starting(
            UnitId::parse("99").fixture()?,
            attacker,
            UnitKind::FieldGun,
            Coordinate::new(10, 1),
            Some(Direction::West),
        ));
        let mut orders = holds(&scenario, attacker)?;
        let ambush = orders.first_mut().fixture()?;
        ambush.ambush = Some(true);
        ambush.direction = Some(Direction::East);
        orders.last_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 5, y: 1 });
        let mut turns = Turns::default();
        resolve_orders(&mut scenario, &mut turns, orders)?;
        let resolution = turns.last_resolution.as_ref().fixture()?;
        let landing = resolution
            .frames
            .iter()
            .flat_map(|frame| &frame.indirect_impacts)
            .next()
            .fixture()?;
        let visible = visibility::visible_tiles(&scenario, viewer);
        let projected = visibility::observed_resolution(&scenario, viewer, &visible, resolution);
        let mut frames = projected.frames.iter();
        let volley = frames.find(|frame| !frame.shots.is_empty()).fixture()?;
        assert_eq!(volley.losses.len(), 1);
        let pause = frames.next().fixture()?;
        assert!(pause.visible_tiles.contains(&landing.destination));
        assert!(!frames.as_slice().is_empty());
        for frame in frames {
            assert!(!frame.visible_tiles.contains(&landing.destination));
            assert!(frame.indirect_impacts.is_empty());
        }
        Ok(())
    }

    #[test]
    fn indirect_fire_hidden_hit_and_miss_have_identical_projected_timing() -> TestResult<()> {
        let mut timelines = Vec::new();
        for x in [8, 9] {
            let mut scenario = bombardment_fixture()?;
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x, y: 1 });
            let second = holds(&scenario, PlayerNumber::Player2)?;
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
            let visible = visibility::visible_tiles(&scenario, PlayerNumber::Player1);
            let projected = visibility::observed_resolution(
                &scenario,
                PlayerNumber::Player1,
                &visible,
                turns.last_resolution.as_ref().fixture()?,
            );
            assert_eq!(
                projected
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.indirect_impacts)
                    .count(),
                1
            );
            assert!(projected.frames.iter().all(|frame| frame.shots.is_empty()));
            let impact = projected
                .frames
                .iter()
                .flat_map(|frame| &frame.indirect_impacts)
                .next()
                .fixture()?;
            let attacker = impact.attacker.as_ref().fixture()?;
            assert_eq!(attacker.unit.player_number(), PlayerNumber::Player1);
            assert!(attacker.unit.resources().is_none());
            assert_eq!(attacker.health.current(), 16);
            // A blind hit reveals the gun to the defender without confirming the hit to the shooter.
            let defender = visibility::observed_resolution(
                &scenario,
                PlayerNumber::Player2,
                &visibility::visible_tiles(&scenario, PlayerNumber::Player2),
                turns.last_resolution.as_ref().fixture()?,
            );
            let impact = defender
                .frames
                .iter()
                .flat_map(|frame| &frame.indirect_impacts)
                .next()
                .fixture()?;
            assert_eq!(impact.attacker.is_some(), x == 9);
            timelines.push(
                projected
                    .frames
                    .iter()
                    .map(|frame| frame.duration_ms)
                    .collect::<Vec<_>>(),
            );
        }
        assert_eq!(timelines.first().fixture()?, timelines.last().fixture()?);
        Ok(())
    }

    #[test]
    fn visible_opposing_indirect_attacker_keeps_portrait_without_resources() -> TestResult<()> {
        let mut scenario = bombardment_fixture()?;
        scenario
            .units
            .last_mut()
            .fixture()?
            .move_to(Coordinate::new(3, 1));
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 4, y: 1 });
        let second = holds(&scenario, PlayerNumber::Player2)?;
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        let projected = visibility::observed_resolution(
            &scenario,
            PlayerNumber::Player2,
            &visibility::visible_tiles(&scenario, PlayerNumber::Player2),
            turns.last_resolution.as_ref().fixture()?,
        );
        let attacker = projected
            .frames
            .iter()
            .flat_map(|frame| &frame.indirect_impacts)
            .next()
            .fixture()?
            .attacker
            .as_ref()
            .fixture()?;
        assert_eq!(attacker.unit.player_number(), PlayerNumber::Player1);
        assert!(attacker.unit.resources().is_none());
        assert_eq!(attacker.health.current(), 16);
        Ok(())
    }

    #[test]
    fn indirect_fire_ignores_obstructions_and_gun_facing() -> TestResult<()> {
        let mut damages = Vec::new();
        for direction in [Direction::East, Direction::West] {
            let mut scenario = bombardment_fixture()?;
            scenario.map =
                Map::from_ascii("....................\n....###.............\n....................")
                    .fixture()?;
            scenario.units.first_mut().fixture()?.rotate(direction);
            let mut first = holds(&scenario, PlayerNumber::Player1)?;
            first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
            let second = holds(&scenario, PlayerNumber::Player2)?;
            let mut turns = Turns::default();
            turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
            turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
            let shot = turns
                .last_resolution
                .as_ref()
                .fixture()?
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .next()
                .fixture()?;
            damages.push(shot.damage);
        }
        assert_eq!(damages.first().fixture()?, damages.last().fixture()?);
        Ok(())
    }

    #[test]
    fn indirect_fire_surviving_guns_fire_simultaneously() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut selected = Vec::new();
        for player in [PlayerNumber::Player1, PlayerNumber::Player2] {
            selected.push(
                scenario
                    .units
                    .iter()
                    .find(|unit| {
                        unit.kind() == UnitKind::FieldGun && unit.player_number() == player
                    })
                    .cloned()
                    .fixture()?,
            );
        }
        scenario.units = selected;
        scenario.map = Map::new(20, 3, Terrain::Plain, BTreeMap::new()).fixture()?;
        scenario.buildings.clear();
        scenario
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(1, 1));
        scenario
            .units
            .last_mut()
            .fixture()?
            .move_to(Coordinate::new(9, 1));
        let mut first = holds(&scenario, PlayerNumber::Player1)?;
        first.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 9, y: 1 });
        let mut second = holds(&scenario, PlayerNumber::Player2)?;
        second.first_mut().fixture()?.indirect_fire = Some(CoordinateInput { x: 1, y: 1 });
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, first)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, second)?;
        let shots: Vec<_> = turns
            .last_resolution
            .as_ref()
            .fixture()?
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .collect();
        assert_eq!(shots.len(), 2);
        assert!(
            shots
                .iter()
                .all(|shot| shot.attacker_health.before.current() == 16
                    && shot.target_health.after.current() == 0)
        );
        assert!(scenario.units.is_empty());
        Ok(())
    }
}
