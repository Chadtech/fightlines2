//! Try a few infantry rendezvous with a truck's planned drop.
use super::{RouteSearch, coordinate_input, distance, hold, logistics, neighbors};
use crate::{
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{ResourceKind, Scenario, Unit, UnitKind},
    supplies,
    turns::{self, CrateUnloadInput, UnitOrderInput},
};
use std::collections::BTreeSet;

const MAX_RENDEZVOUS_PAIRS: usize = 2;
const MAX_PLANS_PER_PAIR: usize = 2;
// Two infantry steps and the two tiles that a truck's drop can cover.
const RENDEZVOUS_RANGE: i32 = 4;

struct TruckDrop<'a> {
    truck: &'a Unit,
    order: &'a UnitOrderInput,
    destination: Coordinate,
    supply_slot: usize,
}

struct Rendezvous<'a> {
    infantry: &'a Unit,
    truck: &'a TruckDrop<'a>,
    distance: i32,
}

struct Approach {
    path: Vec<Coordinate>,
    drop: Coordinate,
    supplies_cost: i32,
}

pub(super) fn prefer_resupply(
    scenario: &Scenario,
    player: PlayerNumber,
    baseline: Vec<UnitOrderInput>,
    evaluate: impl Fn(&[UnitOrderInput]) -> Result<i64, &'static str>,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    let mut trucks = Vec::new();
    for truck in scenario.units.iter().filter(|unit| {
        unit.player_number() == player && unit.kind() == UnitKind::Truck && unit.is_alive()
    }) {
        let Some(supply_slot) = truck
            .supply_cargo
            .iter()
            .enumerate()
            .filter(|(_, cargo)| cargo.kind == ResourceKind::Supply && cargo.current > 0)
            .max_by_key(|(_, cargo)| cargo.current)
            .map(|(slot, _)| slot)
        else {
            continue;
        };
        let order = baseline
            .iter()
            .find(|order| order.unit_id == truck.id())
            .ok_or("the AI truck has no order.")?;
        if order.load_crates.unwrap_or_default() > 0
            || order.pickup_ground_freight.is_some()
            || order.crate_unloads.is_some()
        {
            continue;
        }
        trucks.push(TruckDrop {
            truck,
            order,
            destination: logistics::planned_destination(&baseline, truck)?,
            supply_slot,
        });
    }
    if trucks.is_empty() {
        return Ok(baseline);
    }

    let truck_destinations = scenario
        .units
        .iter()
        .filter(|unit| unit.player_number() == player && unit.kind() == UnitKind::Truck)
        .map(|truck| logistics::planned_destination(&baseline, truck))
        .collect::<Result<BTreeSet<_>, _>>()?;
    let mut pairs = Vec::new();
    for infantry in scenario.units.iter().filter(|unit| {
        let supplies = unit.supplies();
        unit.player_number() == player
            && unit.kind() == UnitKind::Infantry
            && unit.is_alive()
            && supplies.current() * 2 < supplies.maximum()
    }) {
        let Some(origin) = infantry.board_position() else {
            continue;
        };
        let destination = logistics::planned_destination(&baseline, infantry)?;
        // Keep infantry boarding orders and their carrier dependencies together.
        if truck_destinations.contains(&destination) {
            continue;
        }
        for truck in &trucks {
            let distance = distance(origin, truck.destination);
            if distance <= RENDEZVOUS_RANGE {
                pairs.push(Rendezvous {
                    infantry,
                    truck,
                    distance,
                });
            }
        }
    }
    pairs.sort_by_key(|pair| {
        (
            pair.infantry.supplies().current(),
            pair.distance,
            pair.infantry.unit_id(),
            pair.truck.truck.unit_id(),
        )
    });

    let reserved_drops = baseline
        .iter()
        .filter_map(|order| order.crate_unloads.as_ref())
        .flatten()
        .map(|drop| Coordinate::new(drop.destination.x as u16, drop.destination.y as u16))
        .collect();
    let mut alternatives = Vec::new();
    for pair in pairs.into_iter().take(MAX_RENDEZVOUS_PAIRS) {
        let origin = pair
            .infantry
            .board_position()
            .ok_or("the AI infantry is not on the map.")?;
        for approach in approaches(scenario, &baseline, &pair, &reserved_drops)?
            .into_iter()
            .take(MAX_PLANS_PER_PAIR)
        {
            let mut orders = baseline.clone();
            let mut infantry_order = hold(pair.infantry, origin);
            infantry_order.path = approach.path.into_iter().map(coordinate_input).collect();
            let mut truck_order = pair.truck.order.clone();
            truck_order.crate_unloads = Some(vec![CrateUnloadInput::new(
                pair.truck.supply_slot as i32,
                approach.drop,
            )]);
            logistics::replace_order(&mut orders, pair.infantry, infantry_order)?;
            logistics::replace_order(&mut orders, pair.truck.truck, truck_order)?;
            // A proposed rendezvous may conflict with another completed order.
            if turns::validate(scenario, player, orders.clone()).is_err() {
                continue;
            }
            alternatives.push(orders);
        }
    }
    if alternatives.is_empty() {
        return Ok(baseline);
    }
    let mut best_score = evaluate(&baseline)?;
    let mut best = baseline;
    for orders in alternatives {
        let score = evaluate(&orders)?;
        if score > best_score {
            best = orders;
            best_score = score;
        }
    }
    Ok(best)
}

fn approaches(
    scenario: &Scenario,
    orders: &[UnitOrderInput],
    pair: &Rendezvous<'_>,
    reserved_drops: &BTreeSet<Coordinate>,
) -> Result<Vec<Approach>, &'static str> {
    let infantry = pair.infantry;
    let truck = pair.truck;
    let destination = logistics::planned_destination(orders, infantry)?;
    let reserved = logistics::blocked_tiles(scenario, infantry, orders)?;
    let routes = RouteSearch::for_resupply(scenario, infantry, &reserved)?;
    let mut plans = Vec::new();
    for drop in neighbors(truck.destination) {
        if reserved_drops.contains(&drop)
            || !supplies::legal_crate_exit(
                scenario,
                infantry.player_number(),
                truck.destination,
                drop,
            )
        {
            continue;
        }
        for end in neighbors(drop).chain([drop]) {
            // Search for a new infantry position that benefits from the drop.
            if end == destination || supplies::adjacent(truck.destination, end) {
                continue;
            }
            if let Some(path) = routes.path_ending_at(end)? {
                plans.push(Approach {
                    supplies_cost: infantry.supplies().movement_cost(&scenario.map, &path),
                    path,
                    drop,
                });
            }
        }
    }
    plans.sort_by_key(|plan| (plan.supplies_cost, plan.path.len(), plan.drop));
    Ok(plans)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        ai::{
            self, EnemyMemory, ForecastTurn, artillery_spotters,
            industry::{Memory, Profile},
        },
        map_definition::MapDefinition,
        supplies::CargoStock,
        test_support::{FixtureValue, TestResult},
        turns::Turns,
        visibility::PlayerObservation,
    };

    #[test]
    fn infantry_rendezvous_with_a_truck_that_cannot_move() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 20, "height": 3, "theme": "GreenForest", "features": [],
                "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 4, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 3, "position": {"x": 18, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let truck = board.units.first_mut().fixture()?;
        truck.set_fuel_for_test(0);
        truck
            .supply_cargo
            .push(CargoStock::new(ResourceKind::Supply, 256));
        board.units.get_mut(1).fixture()?.set_supplies_for_test(20);

        let player = PlayerNumber::Player1;
        let turn = ForecastTurn {
            number: 1,
            collision_seed: 0,
        };
        let plan = |board: &Scenario| {
            artillery_spotters::plan_with_forecast_score(
                board,
                player,
                &EnemyMemory::default(),
                turn.number,
                turn.collision_seed,
                Profile::for_game(player, turn.collision_seed),
                |_, _, _| 0,
            )
        };
        let coordinated = plan(&board)?;
        let truck_order = coordinated.first().fixture()?;
        let drop = truck_order
            .crate_unloads
            .as_ref()
            .fixture()?
            .first()
            .fixture()?;
        assert_eq!((drop.destination.x, drop.destination.y), (2, 1));
        assert_eq!(truck_order.path.len(), 1);
        let infantry_order = coordinated.get(1).fixture()?;
        let endpoint = infantry_order.path.last().fixture()?;
        assert_eq!((endpoint.x, endpoint.y), (3, 1));

        let enemy = board.units.last().fixture()?;
        let enemy_orders = [hold(enemy, enemy.board_position().fixture()?)];
        let resolved = turn.simulate(&board, player, &coordinated, &enemy_orders)?;
        let infantry = resolved.units.get(1).fixture()?;
        assert_eq!(
            infantry.supplies().current(),
            infantry.supplies().maximum() - infantry.supplies().upkeep_per_turn()
        );

        let mut hidden_enemy_changed = board.clone();
        let hidden = hidden_enemy_changed.units.last_mut().fixture()?;
        hidden.move_to(Coordinate::new(16, 1));
        hidden.set_supplies_for_test(1);
        let other_orders = plan(&hidden_enemy_changed)?;
        assert_eq!(
            serde_json::to_value(&coordinated)?,
            serde_json::to_value(&other_orders)?
        );
        // The full search may rank another plan above the rendezvous.
        // Its final orders must also be independent of the unseen enemy.
        let choose = |scenario: &Scenario| {
            ai::plan(
                scenario,
                player,
                &EnemyMemory::default(),
                &Turns::new(turn.number, turn.collision_seed),
                &PlayerObservation::new(scenario, player),
                &mut Memory::default(),
            )
        };
        let selected = choose(&board)?;
        assert_eq!(
            serde_json::to_value(&selected)?,
            serde_json::to_value(choose(&hidden_enemy_changed)?)?
        );
        turns::AcceptedTurnPlan::validate(&board, player, selected.0, selected.1)?;
        Ok(())
    }

    #[test]
    fn conflicting_rendezvous_keeps_the_legal_plan() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 20, "height": 1, "theme": "GreenForest", "features": [],
                "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 1, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 3, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 3, "position": {"x": 2, "y": 0}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 4, "position": {"x": 18, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        board
            .units
            .first_mut()
            .fixture()?
            .supply_cargo
            .push(CargoStock::new(ResourceKind::Supply, 256));
        board.units.get_mut(1).fixture()?.set_supplies_for_test(20);

        let truck = board.units.first().fixture()?;
        let infantry = board.units.get(1).fixture()?;
        let tank = board.units.get(2).fixture()?;
        let truck_order = hold(truck, truck.board_position().fixture()?);
        let mut infantry_order = hold(infantry, infantry.board_position().fixture()?);
        infantry_order
            .path
            .push(coordinate_input(Coordinate::new(4, 0)));
        let mut tank_order = hold(tank, tank.board_position().fixture()?);
        tank_order
            .path
            .push(coordinate_input(Coordinate::new(3, 0)));
        let baseline = vec![truck_order, infantry_order, tank_order];
        let player = PlayerNumber::Player1;
        turns::validate(&board, player, baseline.clone())?;

        // The only rendezvous calls for the infantry to hold on the tank's
        // destination. The invalid proposal never reaches the scorer.
        let outcome = prefer_resupply(&board, player, baseline.clone(), |_| {
            Err("an invalid rendezvous reached the scorer")
        })?;
        assert_eq!(
            serde_json::to_value(&baseline)?,
            serde_json::to_value(&outcome)?
        );
        Ok(())
    }
}
