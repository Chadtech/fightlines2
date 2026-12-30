use super::*;
use crate::{
    ai::industry::{Memory, Profile},
    combat,
    factory::{self, FactoryCrateStock, FactoryUnit},
    map_definition::MapDefinition,
    player_number::PlayerNumber,
    supplies::CargoStock,
    test_support::{FixtureValue, TestResult},
    turns::Turns,
    visibility::{self, PlayerObservation},
};

const SIDE: PlayerNumber = PlayerNumber::Player1;

fn position_fixture() -> TestResult<Scenario> {
    MapDefinition::parse(r#"{
        "width":23,"height":7,"theme":"GreenForest","features":[],
        "depots":[
            {"kind":"Factory","owner":"Player1","position":{"x":2,"y":3}},
            {"kind":"Refinery","owner":"Player1","position":{"x":1,"y":3}},
            {"kind":"Factory","owner":"Player2","position":{"x":22,"y":3}}
        ],
        "units":[
            {"id":1,"playerNumber":"Player1","kind":"Truck","position":{"x":3,"y":3}},
            {"id":2,"playerNumber":"Player1","kind":"FieldGun","direction":"East","position":{"x":5,"y":3}},
            {"id":3,"playerNumber":"Player1","kind":"Tank","direction":"East","position":{"x":5,"y":5}},
            {"id":4,"playerNumber":"Player2","kind":"Infantry","direction":"West","position":{"x":21,"y":2}}
        ]
    }"#).fixture()?.scenario().fixture()
}

fn holds(board: &Scenario, side: PlayerNumber) -> TestResult<Submission> {
    let orders = board
        .units
        .iter()
        .filter(|u| u.player_number() == side)
        .map(|u| Ok(hold(u, board.physical_position(u).fixture()?)))
        .collect::<TestResult<Vec<_>>>()?;
    Ok(Submission {
        player_number: side,
        orders,
        factory_orders: Default::default(),
    })
}

fn choices(board: &Scenario, preferred: Option<(UnitId, UnitId)>) -> TestResult<Vec<Operation>> {
    let visible = visibility::visible_tiles(board, SIDE);
    let observed = visibility::observed_scenario(board, SIDE, &visible);
    let mut memory = Memory::default();
    let observation = PlayerObservation::new(board, SIDE);
    let mut proposals = Proposals::new(
        &observed,
        SIDE,
        Profile::for_game(SIDE, 42),
        1,
        &mut memory,
        &observation,
        &visible,
    );
    let moves = generate(&observed, &holds(board, SIDE)?, &mut proposals, preferred)?;
    assert!(moves.len() <= MAX_OPERATIONS);
    for option in &moves {
        AcceptedTurnPlan::validate(
            board,
            SIDE,
            option.plan.orders.clone(),
            option.plan.factory_orders.clone(),
        )?;
    }
    Ok(moves)
}

fn resolve(board: &mut Scenario, turns: &mut Turns, op: Operation) -> TestResult {
    let number = turns.number;
    let enemy = holds(board, SIDE.opponent())?;
    turns.submit_with_factories(board, SIDE, number, op.plan.orders, op.plan.factory_orders)?;
    turns.submit(board, SIDE.opponent(), number, enemy.orders)?;
    Ok(())
}

#[test]
fn only_the_return_trip_shares_a_shortlist_category_across_cargo_types() {
    let gun = FactoryPickup::Gun;
    let stock = FactoryPickup::Provisions;
    assert!(Action::ReturnToFactory(gun).same_category(Action::ReturnToFactory(stock)));
    assert!(!Action::Load(gun).same_category(Action::Load(stock)));
    assert!(!Action::Deploy(Intent::Fuel).same_category(Action::Deploy(Intent::Supply)));
    assert!(!Action::Drop(ResourceKind::Fuel).same_category(Action::Drop(ResourceKind::Supply)));
}

#[test]
fn board_carry_and_dismount_at_a_firing_position() -> TestResult {
    let mut board = position_fixture()?;
    let mut turns = Turns::default();
    let pickup = choices(&board, None)?
        .into_iter()
        .find(|op| op.action == Action::BoardGun)
        .fixture()?;
    let mission = (pickup.truck, pickup.target);
    resolve(&mut board, &mut turns, pickup)?;
    let gun = |b: &Scenario| b.units.iter().find(|u| u.unit_id() == mission.1).cloned();
    assert_eq!(gun(&board).fixture()?.carrier_id(), Some(mission.0));
    for _ in 0..6 {
        let movement = choices(&board, Some(mission))?
            .into_iter()
            .find(|op| op.intent() == Intent::Transport && op.target == mission.1)
            .fixture()?;
        resolve(&mut board, &mut turns, movement)?;
        if let Some(tile) = gun(&board).fixture()?.board_position() {
            assert!(combat::within_indirect_range(
                tile,
                Coordinate::new(22, 3),
                combat::rules(UnitKind::FieldGun).indirect_range
            ));
            return Ok(());
        }
    }
    Err("gun never reached the front".into())
}

#[test]
fn rescue_stranded_units_and_keep_preferred_operation() -> TestResult {
    let mut board = position_fixture()?;
    let truck = board.units.first_mut().fixture()?;
    truck.set_fuel_for_test(0);
    truck
        .supply_cargo
        .push(CargoStock::new(ResourceKind::Supply, 256));
    truck
        .supply_cargo
        .push(CargoStock::new(ResourceKind::Fuel, 512));
    let truck_id = truck.unit_id();
    let gun = board.units.get_mut(1).fixture()?;
    gun.set_supplies_for_test(12);
    let tank = board.units.get_mut(2).fixture()?;
    tank.set_fuel_for_test(0);
    tank.move_to(Coordinate::new(3, 5));
    let tank_id = tank.unit_id();
    let moves = choices(&board, Some((truck_id, tank_id)))?;
    assert!(
        moves
            .iter()
            .any(|op| op.action == Action::Drop(ResourceKind::Supply))
    );
    assert_eq!(moves.first().fixture()?.target, tank_id);
    let fuel = moves
        .into_iter()
        .find(|op| op.action == Action::Drop(ResourceKind::Fuel))
        .fixture()?;
    resolve(&mut board, &mut Turns::default(), fuel)?;
    assert!(board.units.get(2).fixture()?.fuel().fixture()?.current > 0);
    Ok(())
}

#[test]
fn preload_gun_and_ammunition_and_launch_from_factory() -> TestResult {
    let mut board = position_fixture()?;
    let factory = Coordinate::new(2, 3);
    board.factory_crates.push(FactoryCrateStock {
        factory,
        count: 1,
        turns_left: Vec::new(),
    });
    for kind in [UnitKind::Truck, UnitKind::FieldGun] {
        let id = board.allocate_factory_unit_id(factory::factory_id_seat(SIDE))?;
        board.factory_units.push(FactoryUnit {
            id,
            kind,
            factory,
            turns_left: 0,
        });
    }
    let moves = choices(&board, None)?;
    assert!(
        moves
            .iter()
            .any(|op| op.action == Action::Load(FactoryPickup::Gun))
    );
    let launch = moves
        .into_iter()
        .find(|op| op.action == Action::Deploy(Intent::Transport))
        .fixture()?;
    let truck = launch.truck;
    let target = launch.target;
    resolve(&mut board, &mut Turns::default(), launch)?;
    let carrier = board
        .units
        .iter()
        .find(|u| u.unit_id() == truck)
        .fixture()?;
    assert!(
        carrier
            .supply_cargo
            .iter()
            .any(|c| c.kind == ResourceKind::Supply)
    );
    assert_eq!(
        board
            .units
            .iter()
            .find(|u| u.unit_id() == target)
            .fixture()?
            .carrier_id(),
        Some(truck)
    );
    Ok(())
}
