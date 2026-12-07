//! Factory orders are accepted with the turn and settled on the authoritative board.
use crate::{
    map::Coordinate,
    movement,
    player_number::PlayerNumber,
    scenario::{
        Building, BuildingKind, Direction, FactoryIdSeat, Scenario, Unit, UnitId, UnitKind,
    },
    turns::{CoordinateInput, UnitOrderInput},
    unit_order::{Journey, OrderAction, UnitOrder},
};
use juniper::{GraphQLInputObject, GraphQLObject, graphql_object};
use serde::{Deserialize, Serialize};
use std::collections::BTreeSet;

const BUILD_TURNS: i32 = 2;

#[derive(Clone, GraphQLObject)]
struct FactoryPrice {
    kind: UnitKind,
    cost: i32,
}

fn cost(kind: UnitKind) -> i32 {
    match kind {
        UnitKind::Infantry => 1_000,
        UnitKind::Truck => 1_500,
        UnitKind::FieldGun => 2_500,
        UnitKind::Tank => 4_000,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub(crate) struct FactoryUnit {
    id: UnitId,
    factory: Coordinate,
    kind: UnitKind,
    turns_left: i32,
}

impl FactoryUnit {
    pub(crate) fn belongs_to(self, buildings: &[Building], player: PlayerNumber) -> bool {
        factory_owner(buildings, self.factory) == Some(player)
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
}

impl FactoryOrdersInput {
    pub(crate) fn is_empty(&self) -> bool {
        self.purchases.is_empty() && self.deployments.is_empty()
    }
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct FactoryPurchaseInput {
    pub(crate) factory: CoordinateInput,
    pub(crate) kind: UnitKind,
}

#[derive(Clone, GraphQLInputObject, Serialize, Deserialize)]
pub struct FactoryDeploymentInput {
    pub(crate) unit_id: String,
    pub(crate) destination: CoordinateInput,
    /// A movement route starting at the chosen deployment square.
    pub(crate) path: Option<Vec<CoordinateInput>>,
    pub(crate) attack_direction: Option<Direction>,
}

#[derive(Clone, Copy, Debug, GraphQLObject)]
struct FactoryPurchase {
    factory: Coordinate,
    kind: UnitKind,
}

#[derive(Clone, Debug)]
struct FactoryDeployment {
    unit_id: UnitId,
    destination: Coordinate,
    order: Option<UnitOrder>,
}

#[graphql_object]
impl FactoryDeployment {
    fn unit_id(&self) -> String {
        self.unit_id.to_string()
    }

    fn destination(&self) -> Coordinate {
        self.destination
    }

    fn path(&self) -> Vec<Coordinate> {
        self.order
            .as_ref()
            .map_or_else(Vec::new, |order| order.path().to_vec())
    }

    fn attack_direction(&self) -> Option<Direction> {
        self.order.as_ref().and_then(UnitOrder::arrival_direction)
    }
}

#[derive(Clone, Debug, Default, GraphQLObject)]
pub(crate) struct FactoryOrders {
    purchases: Vec<FactoryPurchase>,
    deployments: Vec<FactoryDeployment>,
}

#[derive(GraphQLObject)]
pub(crate) struct FactorySnapshot {
    build_turns: i32,
    catalog: Vec<FactoryPrice>,
    units: Vec<FactoryUnit>,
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
            catalog: [
                UnitKind::Infantry,
                UnitKind::Truck,
                UnitKind::FieldGun,
                UnitKind::Tank,
            ]
            .into_iter()
            .map(|kind| FactoryPrice {
                kind,
                cost: cost(kind),
            })
            .collect(),
            units,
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

    let can_afford_infantry = scenario.purse(player).dollars() >= cost(UnitKind::Infantry);
    let has_income = scenario
        .city_income(player)
        .is_some_and(|income| income.dollars() > 0);
    (can_afford_infantry || has_income)
        && scenario.buildings.iter().any(|building| {
            building.kind == BuildingKind::Factory
                && building.owner == Some(player)
                && !building.is_destroyed()
                && has_deployment_square(scenario, building.position, UnitKind::Infantry)
        })
        && scenario
            .available_factory_unit_ids(factory_id_seat(player))
            .is_ok_and(|mut ids| ids.next().is_some())
}

fn factory_id_seat(player: PlayerNumber) -> FactoryIdSeat {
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

fn passable(scenario: &Scenario, kind: UnitKind, destination: Coordinate) -> bool {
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

pub(crate) struct FactoryPlanDraft {
    purchases: Vec<FactoryPurchase>,
    pub(crate) deployments: Vec<DeploymentDraft>,
}

pub(crate) struct DeploymentDraft {
    pub(crate) unit: Unit,
    pub(crate) destination: Coordinate,
    pub(crate) legacy_origin: Option<Coordinate>,
    pub(crate) input: UnitOrderInput,
    has_route: bool,
}

impl DeploymentDraft {
    fn new(
        player: PlayerNumber,
        queued: FactoryUnit,
        destination: Coordinate,
        input: FactoryDeploymentInput,
    ) -> Result<Self, &'static str> {
        let has_route = input.path.is_some();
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
            unit: Unit::starting(
                queued.id,
                player,
                queued.kind,
                destination,
                Some(deployment_facing(player, queued.factory, destination)),
            ),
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
                unloads: None,
                load_crates: None,
                pickup_ground_freight: None,
                crate_unloads: None,
            },
            has_route,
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
        input: FactoryOrdersInput,
    ) -> Result<Self, &'static str> {
        let mut purchases = Vec::new();
        let mut balance = scenario.purse(player);
        for purchase in input.purchases {
            let factory = coordinate(&purchase.factory)?;
            if factory_owner(&scenario.buildings, factory) != Some(player) {
                return Err("you can only purchase units at your own intact factories.");
            }
            balance.debit(cost(purchase.kind))?;
            purchases.push(FactoryPurchase {
                factory,
                kind: purchase.kind,
            });
        }
        if let Some(last_purchase) = purchases.len().checked_sub(1)
            && scenario
                .available_factory_unit_ids(factory_id_seat(player))?
                .nth(last_purchase)
                .is_none()
        {
            return Err("no more unit ids are available.");
        }
        if input.deployments.is_empty() {
            return Ok(Self {
                purchases,
                deployments: Vec::new(),
            });
        }
        let occupied: BTreeSet<_> = observed
            .units
            .iter()
            .filter_map(Unit::board_position)
            .collect();
        let mut exits = BTreeSet::new();
        let mut deploying = BTreeSet::new();
        let mut deployments = Vec::new();
        for deployment in input.deployments {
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
            if occupied.contains(&destination)
                || !deploying.insert(unit_id)
                || !exits.insert(destination)
            {
                return Err("each factory deployment needs its own available exit.");
            }
            deployments.push(DeploymentDraft::new(
                player,
                *unit,
                destination,
                deployment,
            )?);
        }
        Ok(Self {
            purchases,
            deployments,
        })
    }

    pub(crate) fn accept(self, orders: Vec<UnitOrder>) -> Result<FactoryOrders, &'static str> {
        if orders.len() != self.deployments.len() {
            return Err("a factory deployment needs an order.");
        }
        let deployments = self
            .deployments
            .into_iter()
            .zip(orders)
            .map(|(deployment, order)| FactoryDeployment {
                unit_id: deployment.unit.unit_id(),
                destination: deployment.destination,
                order: deployment.has_route.then_some(order),
            })
            .collect();
        Ok(FactoryOrders {
            purchases: self.purchases,
            deployments,
        })
    }
}

impl FactoryOrders {
    pub(crate) fn apply_purchases(
        &self,
        scenario: &mut Scenario,
        player: PlayerNumber,
    ) -> Result<(), &'static str> {
        let seat = factory_id_seat(player);
        for purchase in &self.purchases {
            scenario.debit_purse(player, cost(purchase.kind))?;
            let id = scenario.allocate_factory_unit_id(seat)?;
            scenario.factory_units.push(FactoryUnit {
                id,
                factory: purchase.factory,
                kind: purchase.kind,
                turns_left: BUILD_TURNS,
            });
        }
        Ok(())
    }
}

pub(crate) fn deploy(scenario: &mut Scenario, orders: &[FactoryOrders]) -> Vec<UnitOrder> {
    let occupied: BTreeSet<_> = scenario
        .units
        .iter()
        .filter_map(Unit::board_position)
        .collect();
    let mut exits = std::collections::BTreeMap::new();
    for deployment in orders.iter().flat_map(|orders| &orders.deployments) {
        if occupied.contains(&deployment.destination) {
            continue;
        }
        let Some(unit) = scenario.factory_units.iter().find(|unit| {
            unit.id == deployment.unit_id
                && factory_owner(&scenario.buildings, unit.factory).is_some()
        }) else {
            continue;
        };
        exits
            .entry(deployment.destination)
            .and_modify(|claim| *claim = None)
            .or_insert(Some((*unit, deployment.order.as_ref())));
    }

    let mut deployed = BTreeSet::new();
    let mut movement_orders = Vec::new();
    for (destination, claim) in exits {
        if let Some((unit, order)) = claim
            && let Some(player) = factory_owner(&scenario.buildings, unit.factory)
        {
            deployed.insert(unit.id);
            scenario.units.push(Unit::starting(
                unit.id,
                player,
                unit.kind,
                destination,
                Some(deployment_facing(player, unit.factory, destination)),
            ));
            let movement = order
                .cloned()
                .unwrap_or_else(|| UnitOrder::hold(unit.id, destination));
            movement_orders.push(movement);
        }
    }
    scenario
        .factory_units
        .retain(|unit| !deployed.contains(&unit.id));
    movement_orders
}

pub(crate) fn finish_production(scenario: &mut Scenario) {
    scenario
        .factory_units
        .retain(|unit| factory_owner(&scenario.buildings, unit.factory).is_some());
    for unit in &mut scenario.factory_units {
        unit.turns_left = (unit.turns_left - 1).max(0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map::{Map, Terrain},
        map_definition::{MapDefinition, TerrainPlacement},
        test_support::{FixtureValue, TestResult},
        turns::{AcceptedTurnPlan, GameOutcome, Turns, UnitOrderInput},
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

    fn buy(factory: Coordinate, kind: UnitKind) -> FactoryPurchaseInput {
        FactoryPurchaseInput {
            factory: input(factory),
            kind,
        }
    }

    fn deploy(unit: FactoryUnit, destination: Coordinate) -> FactoryDeploymentInput {
        FactoryDeploymentInput {
            unit_id: unit.id.to_string(),
            destination: input(destination),
            path: None,
            attack_direction: None,
        }
    }

    fn holds(board: &Scenario, player: PlayerNumber) -> TestResult<Vec<UnitOrderInput>> {
        board
            .units
            .iter()
            .filter(|unit| unit.player_number() == player)
            .map(|unit| -> TestResult<UnitOrderInput> {
                let position = unit.board_position().fixture()?;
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
        turns
            .submit_with_factories(
                board,
                player,
                turns.number,
                holds(board, player)?,
                factories,
            )
            .fixture()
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
    fn factory_only_sides_can_fund_build_and_deploy_their_first_infantry() -> TestResult {
        let mut definition = definition()?;
        definition.units.clear();
        let mut board = definition.playable_scenario().fixture()?;
        let mut turns = Turns::default();

        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(turns.outcome, None);
        assert_eq!(board.purse(BLUE).dollars(), cost(UnitKind::Infantry));

        board
            .buildings
            .iter_mut()
            .find(|building| building.kind == BuildingKind::City && building.owner == Some(BLUE))
            .fixture()?
            .sabotage();
        assert!(board.can_field_combat_units(BLUE));

        let purchase = FactoryOrdersInput {
            purchases: vec![buy(EAST, UnitKind::Infantry)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, purchase)?;
        assert_eq!(turns.outcome, None);
        assert_eq!(board.purse(BLUE).dollars(), 0);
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
        let mut board = definition.playable_scenario().fixture()?;
        for building in &mut board.buildings {
            if building.kind == BuildingKind::City && building.owner == Some(RED) {
                building.sabotage();
            }
        }
        board.factory_units.push(FactoryUnit {
            id: UnitId::parse("3").fixture()?,
            factory: WEST,
            kind: UnitKind::Tank,
            turns_left: 0,
        });
        assert!(!board.can_field_combat_units(RED));
        board.factory_units.first_mut().fixture()?.kind = UnitKind::Infantry;
        assert!(board.can_field_combat_units(RED));
        Ok(())
    }

    #[test]
    fn purchases_exceeding_unit_id_capacity_do_not_lock_the_turn() -> TestResult {
        let mut board = board()?;
        board.collect_city_income();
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
                buy(WEST, UnitKind::Infantry),
                buy(CENTER, UnitKind::Infantry),
            ],
            ..Default::default()
        };
        let orders = holds(&board, RED)?;
        let result = turns.submit_with_factories(&mut board, RED, 1, orders, over_capacity);
        assert_eq!(result, Err("no more unit ids are available."));
        assert!(turns.accepted_plan(RED).is_none());
        assert_eq!(board.purse(RED).dollars(), 3_000);
        assert!(board.factory_units.is_empty());

        let purchase = FactoryOrdersInput {
            purchases: vec![buy(WEST, UnitKind::Infantry)],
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
        Ok(())
    }

    #[test]
    fn a_factory_with_only_trucks_and_no_funds_or_income_does_not_prevent_defeat() -> TestResult {
        let mut board = board()?;
        board.units.retain(|unit| unit.player_number() == BLUE);
        board.collect_city_income();
        for building in &mut board.buildings {
            if building.kind == BuildingKind::City && building.owner == Some(RED) {
                building.sabotage();
            }
        }
        let purchase = FactoryOrdersInput {
            purchases: vec![buy(WEST, UnitKind::Truck), buy(CENTER, UnitKind::Truck)],
            ..Default::default()
        };
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, purchase)?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        assert_eq!(turns.outcome, Some(GameOutcome::Victory(BLUE)));
        Ok(())
    }

    #[test]
    fn queues_progress_independently_and_reinforcements_act_on_arrival() -> TestResult {
        let mut board = board()?;
        let mut turns = Turns::default();
        submit(&mut turns, &mut board, RED, FactoryOrdersInput::default())?;
        submit(&mut turns, &mut board, BLUE, FactoryOrdersInput::default())?;
        let over_budget = FactoryOrdersInput {
            purchases: vec![buy(WEST, UnitKind::Truck), buy(CENTER, UnitKind::FieldGun)],
            ..Default::default()
        };
        assert!(submit(&mut turns, &mut board, RED, over_budget).is_err());
        assert!(turns.accepted_plan(RED).is_none());
        assert!(board.factory_units.is_empty());

        let red_purchases = FactoryOrdersInput {
            purchases: vec![buy(WEST, UnitKind::Infantry), buy(CENTER, UnitKind::Truck)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, RED, red_purchases)?;
        assert_eq!(board.purse(RED).dollars(), 3_000);
        let blue_purchase = FactoryOrdersInput {
            purchases: vec![buy(EAST, UnitKind::Infantry)],
            ..Default::default()
        };
        submit(&mut turns, &mut board, BLUE, blue_purchase)?;
        assert_eq!(board.purse(RED).dollars(), 3_500);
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
    fn a_reinforcement_can_end_at_an_enemy_starting_square() -> TestResult {
        let exit = Coordinate::new(1, 2);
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
                factory: WEST,
                kind: UnitKind::Tank,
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

            let route = (1..=5).map(|x| input(Coordinate::new(x, 2))).collect();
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
        board.collect_city_income();
        let red_order = FactoryOrdersInput {
            purchases: vec![
                buy(WEST, UnitKind::Infantry),
                buy(CENTER, UnitKind::Infantry),
            ],
            ..Default::default()
        };
        let blue_order = FactoryOrdersInput {
            purchases: vec![buy(EAST, UnitKind::Infantry)],
            ..Default::default()
        };
        let red = accept_factories(&board, RED, red_order)?;
        let blue = accept_factories(&board, BLUE, blue_order)?;
        red.apply_purchases(&mut board, RED).fixture()?;
        blue.apply_purchases(&mut board, BLUE).fixture()?;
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
        assert!(super::deploy(&mut board, &[red.clone(), blue]).is_empty());
        assert_eq!(board.factory_units.len(), 3);
        board.units.first_mut().fixture()?.move_to(destination);
        assert!(super::deploy(&mut board, &[red, FactoryOrders::default()]).is_empty());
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
