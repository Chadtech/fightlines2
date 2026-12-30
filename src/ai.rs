//! Deterministic, fog-limited opponent. Produces ordinary orders; Turns remains
//! responsible for validation, combat, resource costs and victory.
use crate::{
    combat,
    map::Coordinate,
    movement,
    player_number::PlayerNumber,
    scenario::{Direction, ResourceKind, Scenario, Unit, UnitKind},
    supplies::ResourceStock,
    turns::{CoordinateInput, Turns, UnitOrderInput},
    visibility,
};
use std::collections::{BTreeMap, BTreeSet};

mod artillery_spotters;
mod board;
pub(crate) mod industry;
mod learned;
mod search;
mod spatial;
pub(crate) use search::plan;
mod logistics;
mod memory;
pub(crate) use memory::EnemyMemory;
use memory::GunReveals;
mod tactics;
mod transport;

#[derive(Clone, Copy)]
struct ForecastTurn {
    number: i32,
    collision_seed: u64,
}

impl ForecastTurn {
    /// Both the search and the simulated opponent must start with the
    /// same information available to the player before submitting orders.
    fn planning_board(
        self,
        scenario: &Scenario,
        player: PlayerNumber,
        visible: &BTreeSet<Coordinate>,
        gun_reveals: &GunReveals,
    ) -> Scenario {
        let mut observed = visibility::observed_scenario(scenario, player, visible);
        // Projection hides gauges in GraphQL but retains their underlying values.
        for unit in &mut observed.units {
            if unit.player_number() != player {
                unit.assume_full_resources();
            } else if gun_reveals.active(unit, &observed.map, self.number) {
                unit.reveal_position();
            }
        }
        for depot in &mut observed.buildings {
            if !depot.stock_visible
                && let Some(kind) = depot.kind.resource_kind()
            {
                depot.stock = ResourceStock::depot(kind);
            }
        }
        observed
    }

    fn simulate(
        self,
        scenario: &Scenario,
        player: PlayerNumber,
        own_orders: &[UnitOrderInput],
        enemy_orders: &[UnitOrderInput],
    ) -> Result<Scenario, &'static str> {
        let mut board = scenario.clone();
        let mut turns = Turns::new(self.number, self.collision_seed);
        turns.submit(&mut board, player, self.number, own_orders.to_vec())?;
        turns.submit(
            &mut board,
            player.opponent(),
            self.number,
            enemy_orders.to_vec(),
        )?;
        Ok(board)
    }
}

fn defensive_orders(
    scenario: &Scenario,
    player: PlayerNumber,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    scenario
        .units
        .iter()
        .filter(|unit| unit.player_number() != player)
        .map(|unit| {
            let origin = scenario
                .physical_position(unit)
                .ok_or("the observed enemy has no position.")?;
            let mut order = hold(unit, origin);
            if unit.kind() != UnitKind::Truck && unit.carrier_id().is_none() {
                order.ambush = Some(true);
                let target = scenario
                    .units
                    .iter()
                    .filter(|other| other.player_number() == player)
                    .filter_map(Unit::board_position)
                    .min_by_key(|position| (distance(origin, *position), *position));
                order.direction = target.map(|position| facing(origin, position));
                if order.direction.is_none() {
                    order.direction = unit.direction();
                }
            }
            Ok(order)
        })
        .collect()
}

// A simple advancing response for the tactical search to evaluate against.
fn advancing_orders(
    scenario: &Scenario,
    player: PlayerNumber,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    let visible = visibility::visible_tiles(scenario, player);
    let observed = visibility::observed_scenario(scenario, player, &visible);
    let mut reserved = BTreeSet::new();
    let mut orders = Vec::new();
    for unit in observed
        .units
        .iter()
        .filter(|unit| unit.player_number() == player)
    {
        let origin = observed
            .physical_position(unit)
            .ok_or("the AI unit has no position.")?;
        let mut order = hold(unit, origin);
        if unit.carrier_id().is_none() {
            let enemy = observed
                .units
                .iter()
                .filter(|enemy| enemy.player_number() != player && enemy.board_position().is_some())
                .filter_map(|enemy| enemy.board_position())
                .min_by_key(|position| (distance(origin, *position), *position));
            let rules = combat::rules(unit.kind());
            let ready = unit.supplies().current()
                >= unit.supplies().upkeep_per_turn() + rules.readiness_cost + rules.shot_cost;
            let resupply = resource_target(&observed, unit, origin);
            if let Some(target) = enemy.filter(|target| {
                combat::can_afford_indirect_fire(unit)
                    && combat::within_indirect_range(origin, *target, rules.indirect_range)
            }) {
                order.indirect_fire = Some(coordinate_input(target));
            } else {
                let target = resupply
                    .or(enemy.filter(|_| unit.kind() != UnitKind::Truck))
                    .unwrap_or_else(|| objective(&observed, origin));
                let attack = resupply.is_none()
                    && ready
                    && match unit.kind() {
                        UnitKind::Infantry | UnitKind::Tank => true,
                        UnitKind::FieldGun | UnitKind::Truck => false,
                    };
                let path = route(&observed, unit, target, &reserved, attack)?;
                if path.len() > 1 {
                    if attack {
                        order.attack_move = Some(true);
                        order.direction = path
                            .windows(2)
                            .last()
                            .and_then(|step| Direction::between(step[0], step[1]));
                    }
                    order.path = path.into_iter().map(coordinate_input).collect();
                } else if ready && unit.kind() != UnitKind::Truck {
                    order.ambush = Some(true);
                    order.direction = Some(facing(origin, target));
                }
            }
        }
        if let Some(destination) = order.path.last() {
            reserved.insert(Coordinate::new(destination.x as u16, destination.y as u16));
        }
        orders.push(order);
    }
    logistics::support(&observed, player, &mut orders)?;
    Ok(orders)
}

fn can_sabotage(board: &Scenario, unit: &Unit, origin: Coordinate) -> bool {
    let stock = unit.supplies();
    unit.kind().can_sabotage()
        && stock.current() >= stock.upkeep_per_turn()
        && board.buildings.iter().any(|b| {
            b.position == origin
                && b.owner == Some(unit.player_number().opponent())
                && !b.is_destroyed()
        })
}

fn hold(unit: &Unit, origin: Coordinate) -> UnitOrderInput {
    UnitOrderInput {
        unit_id: unit.id(),
        path: vec![coordinate_input(origin)],
        direction: None,
        ambush: None,
        stand_ground: None,
        dig_in: None,
        sabotage: None,
        indirect_fire: None,
        attack_move: None,
        unloads: None,
        load_crates: None,
        refinery_fuel: None,
        pickup_ground_freight: None,
        factory_cargo: None,
        crate_unloads: None,
    }
}

fn coordinate_input(position: Coordinate) -> CoordinateInput {
    CoordinateInput {
        x: position.x(),
        y: position.y(),
    }
}

fn distance(a: Coordinate, b: Coordinate) -> i32 {
    (a.x() - b.x()).abs() + (a.y() - b.y()).abs()
}

fn facing(origin: Coordinate, target: Coordinate) -> Direction {
    let dx = target.x() - origin.x();
    let dy = target.y() - origin.y();
    if dx.abs() >= dy.abs() {
        if dx < 0 {
            Direction::West
        } else {
            Direction::East
        }
    } else if dy < 0 {
        Direction::North
    } else {
        Direction::South
    }
}

fn neighbors(position: Coordinate) -> impl Iterator<Item = Coordinate> {
    [
        (position.x() - 1, position.y()),
        (position.x() + 1, position.y()),
        (position.x(), position.y() - 1),
        (position.x(), position.y() + 1),
    ]
    .into_iter()
    .filter(|(x, y)| *x >= 0 && *y >= 0)
    .map(|(x, y)| Coordinate::new(x as u16, y as u16))
}

fn resource_target(scenario: &Scenario, unit: &Unit, origin: Coordinate) -> Option<Coordinate> {
    let kind = if unit.supplies().current() < unit.supplies().maximum() / 2 {
        ResourceKind::Supply
    } else if unit
        .fuel()
        .is_some_and(|fuel| fuel.current < fuel.maximum / 2)
    {
        ResourceKind::Fuel
    } else {
        return None;
    };
    scenario
        .buildings
        .iter()
        // Unknown stock is not knowledge of an empty or full source.
        .filter(|depot| {
            !depot.is_destroyed()
                && depot.kind.resource_kind() == Some(kind)
                && (!depot.stock_visible || depot.stock.current > 0)
        })
        .map(|depot| depot.position)
        .min_by_key(|position| (distance(origin, *position), *position))
}

fn objective(scenario: &Scenario, origin: Coordinate) -> Coordinate {
    let center = Coordinate::new(
        (scenario.map.width() / 2) as u16,
        (scenario.map.height() / 2) as u16,
    );
    scenario
        .buildings
        .iter()
        .filter(|depot| {
            !depot.is_destroyed() && depot.kind.resource_kind() == Some(ResourceKind::Supply)
        })
        .map(|depot| depot.position)
        .min_by_key(|position| {
            (
                distance(center, *position),
                distance(origin, *position),
                *position,
            )
        })
        .unwrap_or(center)
}

fn non_supply_target(scenario: &Scenario, unit: &Unit, origin: Coordinate) -> Coordinate {
    if unit.kind() != UnitKind::Truck
        && let Some(target) = scenario
            .units
            .iter()
            .filter(|other| other.player_number() != unit.player_number())
            .filter_map(Unit::board_position)
            .min_by_key(|position| (distance(origin, *position), *position))
    {
        return target;
    }
    let center = objective(scenario, origin);
    // Keep one infantry guarding the central supply point; other combat units
    // scout the opposing half instead of all camping there. Goals depend on the
    // public map geometry and assigned side, never hidden starting positions.
    let guard = scenario.units.iter().find(|other| {
        other.player_number() == unit.player_number() && other.kind() == UnitKind::Infantry
    });
    if guard.is_none_or(|guard| guard.unit_id() != unit.unit_id()) && unit.kind() != UnitKind::Truck
    {
        Coordinate::new(
            match unit.player_number() {
                PlayerNumber::Player1 => (scenario.map.width() * 3 / 4) as u16,
                PlayerNumber::Player2 => (scenario.map.width() / 4) as u16,
            },
            (scenario.map.height() / 2) as u16,
        )
    } else {
        center
    }
}

/// Remaining terrain movement cost in half-points. Occupancy is handled by
/// route generation and the resolver, so a temporary ally cannot erase a goal.
struct StrategicGoal {
    target: Coordinate,
    costs: BTreeMap<Coordinate, i32>,
}

impl StrategicGoal {
    fn new(
        scenario: &Scenario,
        unit: &Unit,
        target: Coordinate,
        desired_distance: i32,
    ) -> Result<Self, &'static str> {
        let origin = unit
            .board_position()
            .ok_or("the AI mover is not on the map.")?;
        let rule = movement::rules()
            .into_iter()
            .find(|rule| rule.kind == unit.kind())
            .ok_or("the AI unit has no movement rule.")?;
        let entry_cost = |position| {
            scenario.map.tile_at(position).and_then(|terrain| {
                rule.terrain_costs
                    .iter()
                    .find(|entry| entry.terrain == terrain && entry.cost > 0)
                    .map(|entry| entry.cost)
            })
        };
        let mut reachable = BTreeSet::from([origin]);
        let mut pending = vec![origin];
        while let Some(position) = pending.pop() {
            for next in neighbors(position) {
                if entry_cost(next).is_some() && reachable.insert(next) {
                    pending.push(next);
                }
            }
        }
        // Authored scout coordinates (or enemies) can lie on impassable terrain
        // or another island. Aim for the closest tiles in our terrain component.
        let closest = reachable
            .iter()
            .map(|position| distance(*position, target))
            .min()
            .ok_or("the AI goal has no reachable terrain.")?;
        // Depot adjacency and artillery standoff are geometric ranges. Search
        // to that region, rather than subtracting a range from terrain costs.
        let arrival_distance = desired_distance.max(closest);
        let mut costs: BTreeMap<_, _> = reachable
            .iter()
            .filter(|position| distance(**position, target) <= arrival_distance)
            .map(|position| (*position, 0))
            .collect();
        let mut pending: BTreeSet<_> = costs.keys().map(|position| (0, *position)).collect();
        while let Some((cost, position)) = pending.pop_first() {
            if costs.get(&position) != Some(&cost) {
                continue;
            }
            // Reverse search pays entry into the current tile, not the tile
            // preceding it. This matters at forest and mountain boundaries.
            let step = entry_cost(position).ok_or("the AI goal is on impassable terrain.")?;
            for previous in neighbors(position) {
                if !reachable.contains(&previous) {
                    continue;
                }
                let total = cost + step;
                if costs.get(&previous).is_none_or(|known| total < *known) {
                    costs.insert(previous, total);
                    pending.insert((total, previous));
                }
            }
        }
        Ok(Self { target, costs })
    }

    fn cost(&self, position: Coordinate) -> Result<i32, &'static str> {
        self.costs
            .get(&position)
            .copied()
            .ok_or("the AI position is outside its goal's terrain component.")
    }
}

/// Search beyond this turn's budget so routes can go around forests, mountains
/// and friendly formations. Take only an affordable prefix of the chosen route.
fn route(
    scenario: &Scenario,
    unit: &Unit,
    target: Coordinate,
    reserved: &BTreeSet<Coordinate>,
    attack: bool,
) -> Result<Vec<Coordinate>, &'static str> {
    RouteSearch::new(scenario, unit, reserved, attack)?.path_to(target)
}

/// All targets for one movement mode and set of reservations use the same tree.
struct RouteSearch<'a> {
    scenario: &'a Scenario,
    unit: &'a Unit,
    attack: bool,
    origin: Coordinate,
    costs: BTreeMap<Coordinate, RouteCost>,
    parents: BTreeMap<Coordinate, Coordinate>,
}

#[derive(Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord)]
struct RouteCost {
    movement: i32,
    supplies: i32,
}

impl<'a> RouteSearch<'a> {
    fn new(
        scenario: &'a Scenario,
        unit: &'a Unit,
        reserved: &BTreeSet<Coordinate>,
        attack: bool,
    ) -> Result<Self, &'static str> {
        Self::search(scenario, unit, reserved, attack, |_, _| 0)
    }

    fn for_resupply(
        scenario: &'a Scenario,
        unit: &'a Unit,
        reserved: &BTreeSet<Coordinate>,
    ) -> Result<Self, &'static str> {
        Self::search(scenario, unit, reserved, false, |from, to| {
            unit.supplies().movement_cost(&scenario.map, &[from, to])
        })
    }

    fn search(
        scenario: &'a Scenario,
        unit: &'a Unit,
        reserved: &BTreeSet<Coordinate>,
        attack: bool,
        supply_cost: impl Fn(Coordinate, Coordinate) -> i32,
    ) -> Result<Self, &'static str> {
        let origin = unit
            .board_position()
            .ok_or("the AI mover is not on the map.")?;
        let rule = movement::rules()
            .into_iter()
            .find(|rule| rule.kind == unit.kind())
            .ok_or("the AI unit has no movement rule.")?;
        let occupied: BTreeSet<_> = scenario
            .units
            .iter()
            .filter(|other| other.unit_id() != unit.unit_id())
            .filter(|other| other.player_number() == unit.player_number() || !attack)
            .filter_map(Unit::board_position)
            .collect();
        let mut costs = BTreeMap::from([(origin, RouteCost::default())]);
        let mut parents = BTreeMap::new();
        let mut pending = BTreeSet::from([(RouteCost::default(), origin)]);
        while let Some((cost, position)) = pending.pop_first() {
            if costs.get(&position) != Some(&cost) {
                continue;
            }
            for (x, y) in [
                (position.x() - 1, position.y()),
                (position.x() + 1, position.y()),
                (position.x(), position.y() - 1),
                (position.x(), position.y() + 1),
            ] {
                if x < 0 || y < 0 {
                    continue;
                }
                let next = Coordinate::new(x as u16, y as u16);
                if occupied.contains(&next) || reserved.contains(&next) {
                    continue;
                }
                let Some(terrain) = scenario.map.tile_at(next) else {
                    continue;
                };
                let Some(entry) = rule
                    .terrain_costs
                    .iter()
                    .find(|entry| entry.terrain == terrain && entry.cost > 0)
                else {
                    continue;
                };
                let total = RouteCost {
                    movement: cost.movement + entry.cost,
                    supplies: cost.supplies + supply_cost(position, next),
                };
                if costs.get(&next).is_none_or(|previous| total < *previous) {
                    costs.insert(next, total);
                    parents.insert(next, position);
                    pending.insert((total, next));
                }
            }
        }
        Ok(Self {
            scenario,
            unit,
            attack,
            origin,
            costs,
            parents,
        })
    }

    fn path_to(&self, target: Coordinate) -> Result<Vec<Coordinate>, &'static str> {
        let destination = self
            .costs
            .iter()
            .min_by_key(|(position, cost)| (distance(**position, target), **cost, **position))
            .map(|(position, _)| *position)
            .ok_or("the AI route has no origin.")?;
        self.affordable_route(destination)
    }

    fn path_ending_at(
        &self,
        destination: Coordinate,
    ) -> Result<Option<Vec<Coordinate>>, &'static str> {
        if !self.costs.contains_key(&destination) {
            return Ok(None);
        }
        let path = self.affordable_route(destination)?;
        Ok((path.last() == Some(&destination)).then_some(path))
    }

    fn affordable_route(&self, destination: Coordinate) -> Result<Vec<Coordinate>, &'static str> {
        let mut path = vec![destination];
        let mut cursor = destination;
        while cursor != self.origin {
            cursor = *self
                .parents
                .get(&cursor)
                .ok_or("the AI route is incomplete.")?;
            path.push(cursor);
        }
        path.reverse();
        affordable_path(self.scenario, self.unit, &path, self.attack)
    }
}

fn affordable_path(
    scenario: &Scenario,
    unit: &Unit,
    path: &[Coordinate],
    attack: bool,
) -> Result<Vec<Coordinate>, &'static str> {
    let origin = unit
        .board_position()
        .ok_or("the AI mover is not on the map.")?;
    let rule = movement::rules()
        .into_iter()
        .find(|rule| rule.kind == unit.kind())
        .ok_or("the AI unit has no movement rule.")?;
    let mut affordable = vec![origin];
    let mut terrain_cost = 0;
    let combat = combat::rules(unit.kind());
    let firing_cost = if attack {
        combat.readiness_cost + combat.shot_cost
    } else {
        0
    };
    for next in path.iter().copied().skip(1) {
        let terrain = scenario
            .map
            .tile_at(next)
            .ok_or("the AI route leaves the map.")?;
        let entry = rule
            .terrain_costs
            .iter()
            .find(|entry| entry.terrain == terrain && entry.cost > 0)
            .ok_or("the AI route crosses impassable terrain.")?;
        terrain_cost += entry.cost;
        affordable.push(next);
        let movement_cost = unit.supplies().movement_cost(&scenario.map, &affordable);
        let fuel_cost = unit.fuel_movement_cost(
            &scenario.map,
            &affordable,
            scenario.passenger_count(unit.unit_id()),
        );
        let over_budget = terrain_cost > rule.budget;
        let over_supplies = movement_cost + firing_cost
            > (unit.supplies().current() - unit.supplies().upkeep_per_turn()).max(0);
        let over_fuel = unit.fuel().is_some_and(|fuel| fuel_cost > fuel.current);
        if over_budget || over_supplies || over_fuel {
            affordable.pop();
            break;
        }
    }
    Ok(affordable)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        factory::FactoryOrdersInput,
        map::{Map, RoadShape, Terrain},
        map_definition::MapDefinition,
        map_id,
        scenario::{Building, BuildingKind},
        test_support::{FixtureValue, TestResult},
        turns::{self, AcceptedTurnPlan},
        visibility::PlayerObservation,
    };

    fn opening_plan(
        scenario: &Scenario,
        player: PlayerNumber,
    ) -> TestResult<(Vec<UnitOrderInput>, FactoryOrdersInput)> {
        plan(
            scenario,
            player,
            &EnemyMemory::default(),
            &Turns::default(),
            &PlayerObservation::new(scenario, player),
            &mut industry::Memory::default(),
        )
        .fixture()
    }

    fn assert_same_plan(
        original: &Scenario,
        changed: &Scenario,
        player: PlayerNumber,
    ) -> TestResult {
        let checked = |board: &Scenario| -> TestResult<_> {
            let (orders, factories) = opening_plan(board, player)?;
            let visible_plan = serde_json::to_value((&orders, &factories))?;
            AcceptedTurnPlan::validate(board, player, orders, factories)?;
            Ok(visible_plan)
        };
        assert_eq!(checked(original)?, checked(changed)?);
        Ok(())
    }

    #[test]
    fn forecast_uses_live_turn_and_collision_seed() -> TestResult {
        let scenario = MapDefinition::parse(
            r#"{
                "width": 3, "height": 2, "theme": "GreenForest",
                "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1",
                        "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 2, "y": 0}, "playerNumber": "Player2",
                        "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let contested = Coordinate::new(1, 0);
        let order = |player| -> TestResult<UnitOrderInput> {
            let unit = scenario
                .units
                .iter()
                .find(|unit| unit.player_number() == player)
                .fixture()?;
            let mut order = hold(unit, unit.board_position().fixture()?);
            order.path.push(coordinate_input(contested));
            Ok(order)
        };
        let player = PlayerNumber::Player1;
        let own = [order(player)?];
        let enemy = [order(player.opponent())?];
        // With this arrival, changing either the turn or the seed changes the winner.
        for (number, collision_seed, winner) in [
            (2, 0, PlayerNumber::Player2),
            (1, 6, PlayerNumber::Player2),
            (2, 6, PlayerNumber::Player1),
        ] {
            let forecast_turn = ForecastTurn {
                number,
                collision_seed,
            };
            let forecast = forecast_turn.simulate(&scenario, player, &own, &enemy)?;
            assert_eq!(
                forecast
                    .units
                    .iter()
                    .find(|unit| unit.board_position() == Some(contested))
                    .map(Unit::player_number),
                Some(winner),
            );
        }
        Ok(())
    }

    #[test]
    fn resupply_route_breaks_movement_cost_ties_by_supplies() -> TestResult {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut infantry = scenario
            .units
            .iter()
            .find(|unit| unit.kind() == UnitKind::Infantry)
            .fixture()?
            .clone();
        let origin = Coordinate::new(1, 1);
        let destination = Coordinate::new(2, 2);
        infantry.move_to(origin);
        infantry.set_supplies_for_test(30);
        scenario.map = Map::from_ascii("....\n....\n.#..\n.~..").fixture()?;
        scenario.buildings.clear();
        scenario.units = vec![infantry];

        let infantry = scenario.units.first().fixture()?;
        let routes = RouteSearch::for_resupply(&scenario, infantry, &BTreeSet::new())?;
        // The forest approach takes the same movement points but costs more supplies.
        assert_eq!(
            routes.path_ending_at(destination)?,
            Some(vec![origin, Coordinate::new(2, 1), destination]),
        );
        Ok(())
    }

    #[test]
    fn keeps_every_unit_on_its_water_island() -> TestResult {
        for kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::Truck,
            UnitKind::FieldGun,
        ] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii(".~.").fixture()?;
            scenario.buildings.clear();
            scenario.units.retain(|unit| unit.kind() == kind);
            for player in [PlayerNumber::Player1, PlayerNumber::Player2] {
                let mut retained = false;
                scenario.units.retain(|unit| {
                    if unit.player_number() != player {
                        return true;
                    }
                    if retained {
                        return false;
                    }
                    retained = true;
                    true
                });
            }
            for unit in &mut scenario.units {
                let x = if unit.player_number() == PlayerNumber::Player1 {
                    0
                } else {
                    2
                };
                unit.move_to(Coordinate::new(x, 0));
            }
            let inputs = opening_plan(&scenario, PlayerNumber::Player1)?.0;
            let orders = turns::validate(&scenario, PlayerNumber::Player1, inputs).fixture()?;
            assert!(
                orders
                    .iter()
                    .all(|order| order.path() == [Coordinate::new(0, 0)]),
                "{kind:?} crossed water"
            );
        }
        Ok(())
    }

    #[test]
    fn concealed_enemy_changes_do_not_change_orders() -> TestResult {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut changed = scenario.clone();
        let hidden = visibility::visible_tiles(&scenario, PlayerNumber::Player2);
        changed.units.retain(|unit| {
            unit.player_number() == PlayerNumber::Player2
                || unit
                    .board_position()
                    .is_some_and(|position| hidden.contains(&position))
        });
        // Initial enemy forces are concealed; removing them must not affect planning.
        assert!(changed.units.len() < scenario.units.len());
        assert_same_plan(&scenario, &changed, PlayerNumber::Player2)
    }

    #[test]
    fn advancing_model_attacks_visible_enemies() -> TestResult {
        for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            let attacker = scenario
                .units
                .iter()
                .find(|unit| unit.player_number() == PlayerNumber::Player2 && unit.kind() == kind)
                .fixture()?
                .unit_id();
            let defender = scenario
                .units
                .iter()
                .find(|unit| {
                    unit.player_number() == PlayerNumber::Player1
                        && unit.kind() == UnitKind::Infantry
                })
                .fixture()?
                .unit_id();
            scenario
                .units
                .retain(|unit| unit.unit_id() == attacker || unit.unit_id() == defender);
            scenario.map =
                crate::map::Map::from_ascii("........\n........\n........\n........").fixture()?;
            scenario.buildings.clear();
            for unit in &mut scenario.units {
                let position = if unit.unit_id() == attacker {
                    Coordinate::new(2, 2)
                } else {
                    Coordinate::new(3, 2)
                };
                unit.move_to(position);
            }
            let mut turns = Turns::default();
            let ai_orders = advancing_orders(&scenario, PlayerNumber::Player2).fixture()?;
            turns
                .submit(&mut scenario, PlayerNumber::Player2, 1, ai_orders)
                .fixture()?;
            let human = scenario
                .units
                .iter()
                .find(|unit| unit.unit_id() == defender)
                .fixture()?;
            let human_order = hold(human, human.board_position().fixture()?);
            turns
                .submit(&mut scenario, PlayerNumber::Player1, 1, vec![human_order])
                .fixture()?;
            let resolution = turns.last_resolution.as_ref().fixture()?;
            assert!(
                resolution
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .any(|shot| shot.damage > 0),
                "{kind:?} did not attack"
            );
        }
        Ok(())
    }

    #[test]
    fn exhausted_units_can_hold_and_do_not_overspend() -> TestResult {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        for unit in &mut scenario.units {
            unit.set_supplies_for_test(1);
            unit.set_fuel_for_test(0);
        }
        let orders = turns::validate(
            &scenario,
            PlayerNumber::Player2,
            opening_plan(&scenario, PlayerNumber::Player2)?.0,
        )
        .fixture()?;
        assert!(orders.iter().all(|order| order.path().len() == 1));
        Ok(())
    }

    #[test]
    fn strategic_costs_pay_for_entered_terrain_and_stop_at_depot_adjacency() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 5, "height": 3, "theme": "GreenForest", "features": [],
            "depots": [{"position": {"x": 4, "y": 1}, "kind": "Supply"}],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 0, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        scenario.map = Map::from_ascii("^^^^^\n.#...\n^^^^^").fixture()?;
        let unit = scenario.units.first_mut().fixture()?;
        unit.set_supplies_for_test(unit.supplies().maximum() / 2 - 1);
        let goal =
            artillery_spotters::strategic_goal(&scenario, scenario.units.first().fixture()?)?;
        assert_eq!(goal.cost(Coordinate::new(0, 1)).fixture()?, 10);
        assert_eq!(goal.cost(Coordinate::new(1, 1)).fixture()?, 4);
        assert_eq!(goal.cost(Coordinate::new(3, 1)).fixture()?, 0);
        Ok(())
    }

    #[test]
    fn resupply_detour_can_start_by_moving_away_from_the_depot() -> TestResult {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.map = Map::from_ascii(".....\n.....\n^^^..\n.....\n.....").fixture()?;
        let origin = Coordinate::new(2, 3);
        let depot = Coordinate::new(2, 1);
        for kind in [UnitKind::Tank, UnitKind::Truck, UnitKind::FieldGun] {
            let mut unit = scenario
                .units
                .iter()
                .find(|unit| unit.kind() == kind)
                .fixture()?
                .clone();
            unit.move_to(origin);
            unit.set_supplies_for_test(unit.supplies().maximum() / 2 - 1);
            let mut board = scenario.clone();
            board.buildings = vec![Building::new(BuildingKind::Supply, depot, None)];
            board.units = vec![unit];
            let unit = board.units.first().fixture()?;
            let goal = artillery_spotters::strategic_goal(&board, unit)?;
            assert_eq!(goal.target, depot);
            let routes = RouteSearch::for_resupply(&board, unit, &BTreeSet::new())?;
            let path = routes.path_to(goal.target)?;
            assert_eq!(path.get(1), Some(&Coordinate::new(3, 3)), "{kind:?}");
        }
        Ok(())
    }

    #[test]
    fn private_enemy_resources_do_not_change_plans() -> TestResult {
        let scenario = MapDefinition::parse(r#"{
            "width": 8, "height": 4, "theme": "GreenForest",
            "features": [], "depots": [],
            "units": [
                {"id": 1, "position": {"x": 2, "y": 2}, "playerNumber": "Player1", "kind": "FieldGun", "direction": "East"},
                {"id": 2, "position": {"x": 4, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 3, "position": {"x": 5, "y": 2}, "playerNumber": "Player2", "kind": "Tank", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let player = PlayerNumber::Player1;
        let mut changed = scenario.clone();
        let enemy = changed.units.last_mut().fixture()?;
        assert!(
            visibility::visible_tiles(&scenario, player)
                .contains(&enemy.board_position().fixture()?)
        );
        enemy.take_damage(12);
        enemy.set_supplies_for_test(1);
        enemy.set_fuel_for_test(0);
        assert_same_plan(&scenario, &changed, player)
    }

    #[test]
    fn unknown_depot_stock_does_not_change_plans() -> TestResult {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let player = PlayerNumber::Player1;
        let visible = visibility::visible_tiles(&scenario, player);
        let mut changed = scenario.clone();
        let mut hidden_count = 0;
        for depot in &mut changed.buildings {
            if !visible.contains(&depot.position) {
                depot.stock.current = 0;
                hidden_count += 1;
            }
        }
        assert!(hidden_count > 0);
        assert_same_plan(&scenario, &changed, player)
    }

    #[test]
    fn plans_never_dig_on_roads_or_buildings() -> TestResult {
        let initial = MapDefinition::parse(r#"{
            "width": 5, "height": 3, "theme": "GreenForest", "features": [], "depots": [],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 4, "y": 2}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let player = PlayerNumber::Player1;
        let check = |scenario: &Scenario| -> TestResult {
            let unit = scenario.units.first().fixture()?;
            let goal = artillery_spotters::strategic_goal(scenario, unit)?;
            let choices = artillery_spotters::candidates(
                scenario,
                unit,
                &BTreeSet::new(),
                &goal,
                None,
                &BTreeSet::new(),
            )?;
            assert!(choices.iter().all(|order| order.dig_in != Some(true)));
            let (orders, factories) = opening_plan(scenario, player)?;
            assert!(orders.iter().all(|order| order.dig_in != Some(true)));
            AcceptedTurnPlan::validate(scenario, player, orders, factories)?;
            Ok(())
        };
        for shape in RoadShape::ALL {
            let mut scenario = initial.clone();
            scenario.map = Map::new(5, 3, Terrain::Road(shape), BTreeMap::new()).fixture()?;
            check(&scenario)?;
        }
        for kind in [
            BuildingKind::Supply,
            BuildingKind::Fuel,
            BuildingKind::Fortress,
        ] {
            for destroyed in [false, true] {
                let mut scenario = initial.clone();
                let mut depot = Building::new(kind, Coordinate::new(0, 0), None);
                if destroyed {
                    depot.sabotage();
                }
                scenario.buildings.push(depot);
                check(&scenario)?;
            }
        }
        Ok(())
    }

    #[test]
    #[ignore = "slow AI simulation; run with make check-all"]
    fn plays_valid_turns_on_sample_maps_and_both_sides() -> TestResult {
        let crossroads = include_str!("../tests/fixtures/maps/crossroads.json");
        let definition = MapDefinition::parse(crossroads).fixture()?;
        play_valid_turns("crossroads fixture", definition.scenario().fixture()?)?;

        // Keep this bounded AI regression sample independent of catalog growth.
        let maps = map_id::options().fixture()?;
        assert!(!maps.is_empty(), "the released map sample is empty");
        for map in maps.into_iter().take(10) {
            play_valid_turns(map.as_str(), map.scenario().fixture()?)?;
        }
        Ok(())
    }

    fn play_valid_turns(map_name: &str, mut scenario: Scenario) -> TestResult {
        let mut turns = Turns::default();
        let mut observers = PlayerNumber::ALL.map(|player| {
            (
                player,
                PlayerObservation::new(&scenario, player),
                EnemyMemory::default(),
                industry::Memory::default(),
            )
        });
        for _ in 0..4 {
            if turns.outcome.is_some() {
                break;
            }
            let number = turns.number;
            // Both players plan before either side submits.
            let mut plans = Vec::new();
            for (player, observation, memory, industry) in &mut observers {
                let (orders, factories) =
                    plan(&scenario, *player, memory, &turns, observation, industry).map_err(
                        |error| format!("{map_name}, turn {number}, {player:?}: {error}"),
                    )?;
                plans.push((*player, orders, factories));
            }
            for (player, orders, factories) in plans {
                turns
                    .submit_with_factories(&mut scenario, player, number, orders, factories)
                    .map_err(|error| format!("{map_name}, turn {number}, {player:?}: {error}"))?;
            }
            let resolution = turns.last_resolution.as_ref().fixture()?;
            for (player, observation, memory, _) in &mut observers {
                observation.resolve(&scenario, *player, resolution);
                memory.observe_resolved_turn(
                    *player,
                    &turns,
                    observation.last_resolution.as_ref().fixture()?,
                );
            }
        }
        Ok(())
    }
}
