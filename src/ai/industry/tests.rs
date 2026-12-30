use super::*;
use crate::{
    factory::{FactoryCrateStock, FactoryProduct, FactoryUnit},
    map::Map,
    map_definition::MapDefinition,
    scenario::FUEL_PER_REFINERY_PER_TURN,
    test_support::{FixtureValue, TestResult},
    turns::Turns,
};

const PROFILE: Profile = Profile { seed: 5 };
const RED: PlayerNumber = PlayerNumber::Player1;
const BLUE: PlayerNumber = PlayerNumber::Player2;
const HOME: Coordinate = Coordinate::new(1, 1);
const AWAY: Coordinate = Coordinate::new(11, 1);

fn board() -> TestResult<Scenario> {
    MapDefinition::parse(
        r#"{
        "width": 13, "height": 5, "theme": "GreenForest", "features": [],
        "depots": [
            {"position": {"x": 1, "y": 1}, "kind": "Factory", "owner": "Player1"},
            {"position": {"x": 11, "y": 1}, "kind": "Factory", "owner": "Player2"},
            {"position": {"x": 0, "y": 0}, "kind": "Refinery", "owner": "Player1"},
            {"position": {"x": 1, "y": 0}, "kind": "City", "owner": "Player1"},
            {"position": {"x": 2, "y": 0}, "kind": "City", "owner": "Player1"},
            {"position": {"x": 3, "y": 0}, "kind": "City", "owner": "Player1"},
            {"position": {"x": 0, "y": 3}, "kind": "City", "owner": "Player1"},
            {"position": {"x": 1, "y": 3}, "kind": "City", "owner": "Player1"},
            {"position": {"x": 12, "y": 0}, "kind": "City", "owner": "Player2"}
        ],
        "units": []
    }"#,
    )
    .fixture()?
    .scenario()
    .fixture()
}

fn decide(
    board: &Scenario,
    turn: i32,
    orders: &mut [UnitOrderInput],
    memory: &mut Memory,
) -> TestResult<FactoryOrdersInput> {
    plan(
        board,
        RED,
        turn,
        orders,
        PROFILE,
        &PlayerObservation::new(board, RED),
        memory,
    )
    .fixture()
}

#[test]
fn empty_army_buys_and_deploys_reinforcements() -> TestResult {
    let mut board = board()?;
    let mut turns = Turns::default();
    let mut memory = Memory::default();
    for turn in 1..=3 {
        let orders = decide(&board, turn, &mut [], &mut memory)?;
        if turn <= 2 {
            let products: Vec<_> = orders.purchases.iter().map(|p| p.product).collect();
            if turn == 1 {
                assert_eq!(products, [FactoryProduct::Infantry]);
            } else {
                assert!(products.contains(&FactoryProduct::FieldGun));
            }
        }
        assert_eq!(orders.deployments.len(), if turn == 3 { 1 } else { 0 });
        assert!(
            turns
                .submit_with_factories(&mut board, RED, turn, vec![], orders)?
                .is_empty()
        );
        assert!(turns.submit(&mut board, BLUE, turn, vec![])?.is_empty());
    }
    assert_eq!(board.units.len(), 1);
    Ok(())
}

#[test]
fn empty_vehicles_deploy_within_normal_refueling_range() -> TestResult {
    let mut board = board()?;
    let refinery = board
        .buildings
        .iter_mut()
        .find(|building| building.kind == BuildingKind::Refinery)
        .fixture()?;
    refinery.stock.current = 0;
    let source = refinery.position;
    // Only two exits touch the refinery. Leave the third vehicle ready.
    for (id, kind) in [
        ("1", UnitKind::Tank),
        ("2", UnitKind::Truck),
        ("3", UnitKind::Tank),
    ] {
        board.factory_units.push(FactoryUnit {
            id: UnitId::parse(id).fixture()?,
            factory: HOME,
            kind,
            turns_left: 0,
        });
    }

    let orders = decide(&board, 1, &mut [], &mut Memory::default())?;
    assert_eq!(orders.deployments.len(), 2);
    for deployment in &orders.deployments {
        assert!(deployment.path.is_none());
        assert!(supplies::adjacent(
            source,
            coordinate(&deployment.destination)
        ));
    }
    let mut turns = Turns::default();
    assert!(
        turns
            .submit_with_factories(&mut board, RED, 1, vec![], orders)?
            .is_empty()
    );
    assert!(turns.submit(&mut board, BLUE, 1, vec![])?.is_empty());
    assert_eq!(board.units.len(), 2);
    let waiting = UnitId::parse("3").fixture()?;
    assert!(
        board
            .factory_units
            .iter()
            .any(|unit| unit.id == waiting && unit.turns_left == 0)
    );
    for vehicle in &board.units {
        assert_eq!(
            vehicle.fuel().fixture()?.current,
            FUEL_PER_REFINERY_PER_TURN / 2
        );
    }
    Ok(())
}

#[test]
fn new_tanks_share_opening_stock_and_keep_enough_to_return() -> TestResult {
    let mut board = board()?;
    let refinery = board
        .buildings
        .iter_mut()
        .find(|building| building.kind == BuildingKind::Refinery)
        .fixture()?;
    let source = refinery.position;
    refinery.stock.current = 256;
    for id in ["1", "2"] {
        board.factory_units.push(FactoryUnit {
            id: UnitId::parse(id).fixture()?,
            factory: HOME,
            kind: UnitKind::Tank,
            turns_left: 0,
        });
    }

    let orders = decide(&board, 1, &mut [], &mut Memory::default())?;
    assert_eq!(orders.deployments.len(), 2);
    let first = orders.deployments.first().fixture()?;
    let second = orders.deployments.get(1).fixture()?;
    let exit = coordinate(&first.destination);
    assert!(!supplies::adjacent(source, exit));
    assert_eq!(first.attack_direction, Some(Direction::East));
    let path = first.path.as_ref().fixture()?;
    assert_eq!(coordinate(path.first().fixture()?), exit);
    let end = coordinate(path.last().fixture()?);
    // Five steps leave enough for the seven-step return. A sixth
    // would require 294 fuel for the round trip.
    assert_eq!(end, Coordinate::new(7, 1));
    assert!(second.path.is_none());
    let waiting = coordinate(&second.destination);
    assert!(supplies::adjacent(source, waiting));

    let mut turns = Turns::default();
    turns.submit_with_factories(&mut board, RED, 1, vec![], orders)?;
    turns.submit(&mut board, BLUE, 1, vec![])?;
    let fuel_at = |position| -> TestResult<i32> {
        let tank = board
            .units
            .iter()
            .find(|unit| unit.board_position() == Some(position))
            .fixture()?;
        Ok(tank.fuel().fixture()?.current)
    };
    assert_eq!(fuel_at(end)?, 151);
    assert_eq!(fuel_at(waiting)?, FUEL_PER_REFINERY_PER_TURN);
    assert_eq!(supplies::refinery_fuel_at(&board, source, RED), Some(0));
    Ok(())
}

#[test]
fn only_a_friendly_refinery_can_supply_a_factory_across_blocked_exits() -> TestResult {
    let mut board = board()?;
    // The only squares touching both the refinery and the factory are impassable.
    board.map = Map::from_ascii(
        ".^...........\n^............\n.............\n.............\n.............",
    )
    .fixture()?;
    board.buildings.retain(|b| b.kind != BuildingKind::Refinery);
    let can_refuel = |source: Building| {
        let mut board = board.clone();
        board.buildings.push(source);
        let sources = logistics::stationary_fuel_sources(&board, RED);
        has_refueling_exit(&board, RED, &sources, HOME, UnitKind::Truck)
    };
    let diagonal = Coordinate::new(0, 0);
    let refinery = |side| Building::new(BuildingKind::Refinery, diagonal, Some(side));
    let depot = |position| Building::new(BuildingKind::Fuel, position, None);
    assert!(can_refuel(refinery(RED)));
    assert!(!can_refuel(refinery(BLUE)));
    assert!(!can_refuel(depot(diagonal)));
    assert!(can_refuel(depot(Coordinate::new(3, 1))));
    Ok(())
}

#[test]
fn planner_advances_new_infantry_on_deployment() -> TestResult {
    let mut board = board()?;
    board.factory_units.push(FactoryUnit {
        id: UnitId::parse("1").fixture()?,
        factory: HOME,
        kind: UnitKind::Infantry,
        turns_left: 0,
    });
    let result = decide(&board, 1, &mut [], &mut Memory::default())?;
    let moving = result.deployments.first().fixture()?;
    let path = moving.path.as_ref().fixture()?;
    assert_eq!(
        coordinate(path.first().fixture()?),
        coordinate(&moving.destination)
    );
    assert!(coordinate(path.last().fixture()?).x() > moving.destination.x);
    assert_eq!(moving.attack_direction, Some(Direction::East));
    Ok(())
}

#[test]
fn planner_supplies_depleted_units_only_from_finished_crates() -> TestResult {
    let mut board = board()?;
    let mut soldier = Unit::starting(
        UnitId::parse("1").fixture()?,
        RED,
        UnitKind::Infantry,
        HOME,
        None,
    );
    soldier.spend_supplies(80);
    let orders = [hold(&soldier, HOME)];
    board.units.push(soldier);
    for count in [0, 1] {
        board.factory_crates = vec![FactoryCrateStock {
            factory: HOME,
            count,
            turns_left: vec![1],
        }];
        let result = decide(&board, 1, &mut orders.clone(), &mut Memory::default())?;
        assert_eq!(
            result.crate_deployments.as_ref().map_or(0, Vec::len),
            count as usize
        );
    }
    Ok(())
}

#[test]
fn planner_can_replenish_from_a_same_turn_crate_purchase() -> TestResult {
    let mut board = board()?;
    let mut soldier = Unit::starting(
        UnitId::parse("1").fixture()?,
        RED,
        UnitKind::Infantry,
        HOME,
        None,
    );
    soldier.spend_supplies(80);
    let mut orders = [hold(&soldier, HOME)];
    board.units.push(soldier);
    // A full factory with a truck in production orders supplies only.
    for id in ["2", "3", "4", "5"] {
        board.factory_units.push(FactoryUnit {
            id: UnitId::parse(id).fixture()?,
            factory: HOME,
            kind: UnitKind::Truck,
            turns_left: 1,
        });
    }
    let result = decide(&board, 1, &mut orders, &mut Memory::default())?;
    assert_eq!(result.purchases.len(), 1);
    assert_eq!(
        result.purchases.first().fixture()?.product,
        FactoryProduct::SupplyCrate
    );
    assert_eq!(result.crate_deployments.as_ref().fixture()?.len(), 1);
    Ok(())
}

#[test]
fn planner_restarts_assault_clock_after_factory_damage() -> TestResult {
    let mut board = board()?;
    let mut memory = Memory::default();
    let mut wave = |board: &Scenario, turn| {
        let mut planner = Planner {
            board,
            player: RED,
            turn,
            policy: Policy::for_turn(PROFILE, turn),
            memory: &mut memory,
        };
        planner.observe_progress();
        planner.assault_wave()
    };
    assert_eq!(wave(&board, 1), None);
    assert_eq!(wave(&board, 42), None);
    assert_eq!(wave(&board, 43), Some(0));
    assert_eq!(wave(&board, 66), Some(1));
    board
        .buildings
        .iter_mut()
        .find(|b| b.position == AWAY)
        .fixture()?
        .damage = 1;
    assert_eq!(wave(&board, 67), None);
    assert_eq!(wave(&board, 109), Some(0));
    Ok(())
}

#[test]
fn factory_pickup_reserves_the_passenger_before_deployment() -> TestResult {
    let mut board = board()?;
    let truck = Unit::starting(
        UnitId::parse("1").fixture()?,
        RED,
        UnitKind::Truck,
        HOME,
        None,
    );
    let mut orders = [hold(&truck, HOME)];
    board.units.push(truck);
    board.factory_units.push(FactoryUnit {
        id: UnitId::parse("2").fixture()?,
        factory: HOME,
        kind: UnitKind::FieldGun,
        turns_left: 0,
    });
    board.factory_crates.push(FactoryCrateStock {
        factory: HOME,
        count: 1,
        turns_left: Vec::new(),
    });
    let result = decide(&board, 1, &mut orders, &mut Memory::default())?;
    let cargo = orders.first().fixture()?.factory_cargo.as_ref().fixture()?;
    assert_eq!(cargo.passengers, ["2"]);
    assert_eq!(cargo.crates, 1);
    assert!(result.deployments.is_empty());
    Ok(())
}

fn refinery_target(origin: Coordinate) -> TestResult<(Scenario, UnitOrderInput)> {
    let mut board = board()?;
    let target = board
        .buildings
        .iter_mut()
        .find(|building| building.position == AWAY)
        .fixture()?;
    *target = Building::new(BuildingKind::Refinery, AWAY, Some(BLUE));
    let gun = Unit::starting(
        UnitId::parse("1").fixture()?,
        RED,
        UnitKind::FieldGun,
        origin,
        None,
    );
    let order = hold(&gun, origin);
    board.units.push(gun);
    Ok((board, order))
}

#[test]
fn an_unseen_intact_refinery_requires_two_estimated_hits() -> TestResult {
    let (board, order) = refinery_target(Coordinate::new(3, 1))?;
    assert!(!visibility::visible_tiles(&board, RED).contains(&AWAY));
    let mut memory = Memory::default();
    for (turn, expected) in [(1, Some(AWAY)), (2, Some(AWAY)), (3, None)] {
        let mut orders = [order.clone()];
        decide(&board, turn, &mut orders, &mut memory)?;
        let planned = orders.first().fixture()?.indirect_fire.as_ref();
        assert_eq!(planned.map(coordinate), expected);
    }
    Ok(())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum RefinerySight {
    Hidden,
    UntilMovement,
    ThroughImpact,
    Continuous,
}

#[test]
fn only_blind_shells_after_the_last_refinery_sighting_remain_estimates() -> TestResult {
    for sight in [
        RefinerySight::ThroughImpact,
        RefinerySight::UntilMovement,
        RefinerySight::Hidden,
        RefinerySight::Continuous,
    ] {
        check_refinery_follow_up(sight)?;
    }
    Ok(())
}

fn check_refinery_follow_up(sight: RefinerySight) -> TestResult {
    let origin = match sight {
        RefinerySight::Continuous => Coordinate::new(8, 1),
        _ => Coordinate::new(3, 1),
    };
    let (mut board, hold_fire) = refinery_target(origin)?;
    let mut defender = Unit::starting(
        UnitId::parse("2").fixture()?,
        BLUE,
        UnitKind::Infantry,
        AWAY,
        None,
    );
    let mut defense = hold(&defender, AWAY);
    // A previous reveal expires on movement or at the end of the turn.
    match sight {
        RefinerySight::UntilMovement => {
            defender.reveal_position();
            defense.path.push(coordinate_input(Coordinate::new(11, 2)));
        }
        RefinerySight::ThroughImpact => defender.reveal_position(),
        RefinerySight::Hidden | RefinerySight::Continuous => {}
    }
    board.units.push(defender);
    let mut observation = PlayerObservation::new(&board, RED);
    let mut memory = Memory::default();
    let mut orders = [hold_fire.clone()];
    let factory_orders = plan(
        &board,
        RED,
        1,
        &mut orders,
        PROFILE,
        &observation,
        &mut memory,
    )?;
    let mut turns = Turns::default();
    assert!(
        turns
            .submit_with_factories(&mut board, RED, 1, orders.into(), factory_orders)?
            .is_empty()
    );
    assert!(turns.submit(&mut board, BLUE, 1, vec![defense])?.is_empty());
    observation.resolve(&board, RED, turns.last_resolution.as_ref().fixture()?);

    let projected = observation.last_resolution.as_ref().fixture()?;
    let opening = projected.frames.first().fixture()?;
    assert_eq!(
        opening.visible_tiles.contains(&AWAY),
        sight != RefinerySight::Hidden
    );
    let impact = projected
        .frames
        .iter()
        .flat_map(|frame| &frame.indirect_impacts)
        .find(|impact| impact.destination == AWAY)
        .fixture()?;
    let observed_hp = match sight {
        RefinerySight::ThroughImpact | RefinerySight::Continuous => Some(1),
        RefinerySight::Hidden | RefinerySight::UntilMovement => None,
    };
    assert_eq!(
        impact.building.as_ref().map(|b| b.after.current),
        observed_hp
    );
    assert_eq!(
        visibility::visible_tiles(&board, RED).contains(&AWAY),
        sight == RefinerySight::Continuous
    );

    let mut orders = [hold_fire];
    plan(
        &board,
        RED,
        2,
        &mut orders,
        PROFILE,
        &observation,
        &mut memory,
    )?;
    let follow_up = orders.first().fixture()?.indirect_fire.as_ref();
    assert_eq!(follow_up.map(coordinate), Some(AWAY), "{sight:?}");
    let estimated = memory.targets.get(&AWAY).fixture()?.shots;
    assert_eq!(
        estimated,
        if observed_hp.is_some() { 1 } else { 2 },
        "{sight:?}"
    );
    Ok(())
}

#[test]
fn a_visible_enemy_refinery_corrects_assumed_damage_even_with_private_fuel() -> TestResult {
    let mut board = board()?;
    let refinery = board
        .buildings
        .iter_mut()
        .find(|building| building.kind == BuildingKind::Refinery)
        .fixture()?;
    refinery.owner = Some(BLUE);
    let position = refinery.position;
    assert!(visibility::visible_tiles(&board, RED).contains(&position));
    let mut memory = Memory::default();
    memory.targets.insert(
        position,
        Bombardment {
            shots: 1,
            last_turn: 1,
        },
    );
    decide(&board, 2, &mut [], &mut memory)?;
    assert!(!memory.targets.contains_key(&position));
    Ok(())
}

#[test]
fn hidden_damage_and_inventory_cannot_inform_planning() -> TestResult {
    let mut board = board()?;
    let origin = Coordinate::new(3, 1);
    let gun = Unit::starting(
        UnitId::parse("1").fixture()?,
        RED,
        UnitKind::FieldGun,
        origin,
        None,
    );
    let mut orders = [hold(&gun, origin)];
    let mut alternate = orders.clone();
    board.units.push(gun);
    assert!(!visibility::visible_tiles(&board, RED).contains(&AWAY));
    // Two estimated hits would be enough to skip a damaged factory. A player
    // who has never seen the building should still try a third shot.
    let mut memory = Memory::default();
    for turn in 1..=2 {
        decide(&board, turn, &mut orders.clone(), &mut memory)?;
    }
    let result = decide(&board, 3, &mut orders, &mut memory.clone())?;
    assert_eq!(
        orders
            .first()
            .fixture()?
            .indirect_fire
            .as_ref()
            .map(coordinate),
        Some(AWAY)
    );

    board
        .buildings
        .iter_mut()
        .find(|b| b.position == AWAY)
        .fixture()?
        .damage = 1;
    board.factory_units.push(FactoryUnit {
        id: UnitId::parse("2").fixture()?,
        factory: AWAY,
        kind: UnitKind::Truck,
        turns_left: 0,
    });
    let mut next_turn = alternate.clone();
    let other = decide(&board, 3, &mut alternate, &mut memory)?;
    assert_eq!(
        serde_json::to_value((orders, result))?,
        serde_json::to_value((alternate, other))?
    );
    decide(&board, 4, &mut next_turn, &mut memory)?;
    assert!(next_turn.first().fixture()?.indirect_fire.is_none());
    Ok(())
}
