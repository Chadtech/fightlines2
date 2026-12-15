use super::*;
use crate::{
    factory::{FactoryCrateStock, FactoryProduct, FactoryUnit},
    map_definition::MapDefinition,
    test_support::{FixtureValue, TestResult},
    turns::Turns,
};

const FIRST_LEAGUE: Profile = Profile {
    checkpoint: IndustryCheckpoint::Checkpoint05h,
    seed: 5,
};
const SECOND_LEAGUE: Profile = Profile {
    checkpoint: IndustryCheckpoint::Checkpoint05b,
    seed: 5,
};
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
            {"position": {"x": 3, "y": 0}, "kind": "City", "owner": "Player1"}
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
        FIRST_LEAGUE,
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
        if turn == 1 {
            let products: Vec<_> = orders.purchases.iter().map(|p| p.product).collect();
            assert_eq!(
                products,
                [FactoryProduct::Infantry, FactoryProduct::FieldGun]
            );
        }
        assert_eq!(orders.deployments.len(), if turn == 3 { 2 } else { 0 });
        assert!(
            turns
                .submit_with_factories(&mut board, RED, turn, vec![], orders)?
                .is_empty()
        );
        assert!(turns.submit(&mut board, BLUE, turn, vec![])?.is_empty());
    }
    assert_eq!(board.units.len(), 2);
    Ok(())
}

#[test]
fn only_05b_advances_new_infantry_on_deployment() -> TestResult {
    let mut board = board()?;
    board.factory_units.push(FactoryUnit {
        id: UnitId::parse("1").fixture()?,
        factory: HOME,
        kind: UnitKind::Infantry,
        turns_left: 0,
    });
    let original = decide(&board, 1, &mut [], &mut Memory::default())?;
    assert!(original.deployments.first().fixture()?.path.is_none());

    let result = plan(
        &board,
        RED,
        1,
        &mut [],
        SECOND_LEAGUE,
        &PlayerObservation::new(&board, RED),
        &mut Memory::default(),
    )?;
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
fn checkpoint_05b_supplies_depleted_units_only_from_finished_crates() -> TestResult {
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
        let result = plan(
            &board,
            RED,
            1,
            &mut orders.clone(),
            SECOND_LEAGUE,
            &PlayerObservation::new(&board, RED),
            &mut Memory::default(),
        )?;
        assert_eq!(
            result.crate_deployments.as_ref().map_or(0, Vec::len),
            count as usize
        );
    }
    Ok(())
}

#[test]
fn checkpoint_05b_restarts_assault_clock_after_factory_damage() -> TestResult {
    let mut board = board()?;
    let mut memory = Memory::default();
    let mut wave = |board: &Scenario, turn| {
        let mut planner = Planner {
            board,
            player: RED,
            turn,
            policy: Policy::for_turn(SECOND_LEAGUE, turn),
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
