use super::{EnemyMemory, plan};
use crate::{
    ai::{coordinate_input, hold},
    map::Coordinate,
    map_definition::MapDefinition,
    player_number::PlayerNumber,
    scenario::{ResourceKind, Scenario},
    supplies::{CargoStock, GroundSupplyCrate},
    test_support::{FixtureValue, TestResult},
    turns::{CrateUnloadInput, GameOutcome, Turns, UnitOrderInput},
    visibility,
};

const LEARNED: PlayerNumber = PlayerNumber::Player1;
const INFANTRY_ID: &str = "1";
const TRUCK_ID: &str = "2";
const CRATE_POSITION: Coordinate = Coordinate::new(4, 2);
const RESUPPLY_POSITION: Coordinate = Coordinate::new(4, 3);

#[test]
fn infantry_reaches_an_own_drop_before_upkeep_puts_it_out_of_reach() -> TestResult {
    let mut board = MapDefinition::parse(
        r#"{
            "width": 20, "height": 7, "theme": "GreenForest",
            "features": [
                {"position": {"x": 4, "y": 2}, "terrain": "Forest"},
                {"position": {"x": 4, "y": 3}, "terrain": "Forest"},
                {"position": {"x": 4, "y": 4}, "terrain": "Forest"}
            ],
            "depots": [],
            "units": [
                {"id": 1, "position": {"x": 4, "y": 5}, "playerNumber": "Player1",
                    "kind": "Infantry", "direction": "North"},
                {"id": 2, "position": {"x": 5, "y": 2}, "playerNumber": "Player1",
                    "kind": "Truck"},
                {"id": 3, "position": {"x": 18, "y": 6}, "playerNumber": "Player2",
                    "kind": "Infantry", "direction": "West"}
            ]
        }"#,
    )
    .fixture()?
    .scenario()
    .fixture()?;
    board.units.first_mut().fixture()?.set_supplies_for_test(39);
    board.units.get_mut(1).fixture()?.supply_cargo.extend([
        CargoStock::new(ResourceKind::Supply, 43),
        CargoStock::new(ResourceKind::Supply, 11),
    ]);
    board.units.last_mut().fixture()?.set_supplies_for_test(44);

    let mut memory = EnemyMemory::default();
    let mut turns = Turns::default();
    let mut orders = holds(&board, LEARNED)?;
    order_for(&mut orders, TRUCK_ID)?.crate_unloads =
        Some(vec![CrateUnloadInput::new(0, CRATE_POSITION)]);
    submit(&mut board, &mut turns, orders)?;
    assert_eq!(
        board.supply_crates.first().fixture()?.position,
        CRATE_POSITION
    );
    observe(&mut memory, &board, &turns)?;

    let mut orders = holds(&board, LEARNED)?;
    order_for(&mut orders, TRUCK_ID)?.path = (5..=12)
        .map(|x| coordinate_input(Coordinate::new(x, 2)))
        .collect();
    submit(&mut board, &mut turns, orders)?;
    observe(&mut memory, &board, &turns)?;

    // Two forest steps and upkeep cost thirty supplies. Holding for one
    // more turn leaves twenty-seven, so the same path is then unaffordable.
    let infantry = board.units.first().fixture()?;
    let resupply_path = [
        Coordinate::new(4, 5),
        Coordinate::new(4, 4),
        RESUPPLY_POSITION,
    ];
    assert_eq!(infantry.supplies().current(), 31);
    assert!(
        infantry
            .supplies()
            .can_afford_movement(&board.map, &resupply_path)
    );
    let mut delayed_board = board.clone();
    let mut delayed_turns = turns.clone();
    let orders = holds(&delayed_board, LEARNED)?;
    submit(&mut delayed_board, &mut delayed_turns, orders)?;
    assert!(
        !delayed_board
            .units
            .first()
            .fixture()?
            .supplies()
            .can_afford_movement(&delayed_board.map, &resupply_path)
    );

    let orders = plan(&board, LEARNED, &memory, turns.number, turns.collision_seed)?;
    let mut depleted_board = board.clone();
    depleted_board.supply_crates.clear();
    let mut depleted_turns = turns.clone();
    let depleted_orders = plan(
        &depleted_board,
        LEARNED,
        &memory,
        turns.number,
        turns.collision_seed,
    )?;
    assert_eq!(
        serde_json::to_value(&orders)?,
        serde_json::to_value(&depleted_orders)?,
    );
    submit(&mut depleted_board, &mut depleted_turns, depleted_orders)?;
    assert_eq!(
        depleted_board.units.first().fixture()?.supplies().current(),
        1
    );

    submit(&mut board, &mut turns, orders)?;
    let infantry = board.units.first().fixture()?;
    assert_eq!(infantry.id(), INFANTRY_ID);
    assert_eq!(infantry.board_position(), Some(RESUPPLY_POSITION));
    assert_eq!(infantry.supplies().current(), 44);

    while turns.number <= 13 && turns.outcome.is_none() {
        let orders = holds(&board, LEARNED)?;
        submit(&mut board, &mut turns, orders)?;
    }
    assert_eq!(turns.outcome, Some(GameOutcome::Victory(LEARNED)));
    assert_eq!(board.units.first().fixture()?.supplies().current(), 4);
    Ok(())
}

#[test]
fn infantry_accounts_for_a_truck_sharing_its_last_chance_refill() -> TestResult {
    let mut board = visible_refill_board()?;
    board.units.get_mut(1).fixture()?.set_supplies_for_test(28);
    assert!(visibility::visible_tiles(&board, LEARNED).contains(&CRATE_POSITION));

    // Walking costs eighteen. Only the larger crate provides enough to make
    // the trip worthwhile after the infantry and truck split its supplies.
    for (stock, path_length, provisions) in [(20, 1, 19), (40, 3, 21)] {
        let mut board = board.clone();
        board.supply_crates = vec![GroundSupplyCrate {
            position: CRATE_POSITION,
            stock: CargoStock::new(ResourceKind::Supply, stock),
        }];
        let mut turns = Turns::default();
        let orders = plan(
            &board,
            LEARNED,
            &EnemyMemory::default(),
            turns.number,
            turns.collision_seed,
        )?;
        assert_eq!(orders.first().fixture()?.path.len(), path_length);
        submit(&mut board, &mut turns, orders)?;
        assert_eq!(
            board.units.first().fixture()?.supplies().current(),
            provisions
        );
        assert_eq!(board.units.get(1).fixture()?.supplies().current(), 44);
    }
    Ok(())
}

#[test]
fn infantry_waits_for_a_loaded_truck_when_it_beats_the_last_chance_refill() -> TestResult {
    let mut board = visible_refill_board()?;
    let truck = board.units.get_mut(1).fixture()?;
    truck.move_to(Coordinate::new(6, 5));
    truck.supply_cargo = (0..truck.cargo_capacity())
        .map(|_| CargoStock::new(ResourceKind::Supply, 256))
        .collect();
    board.supply_crates = vec![GroundSupplyCrate {
        position: CRATE_POSITION,
        stock: CargoStock::new(ResourceKind::Supply, 40),
    }];
    assert!(visibility::visible_tiles(&board, LEARNED).contains(&CRATE_POSITION));

    let mut turns = Turns::default();
    let orders = plan(
        &board,
        LEARNED,
        &EnemyMemory::default(),
        turns.number,
        turns.collision_seed,
    )?;
    assert_eq!(orders.first().fixture()?.path.len(), 1);
    submit(&mut board, &mut turns, orders)?;
    let infantry = board.units.first().fixture()?;
    let provisions = infantry.supplies();
    assert_eq!(infantry.board_position(), Some(Coordinate::new(4, 5)));
    assert_eq!(
        provisions.current(),
        provisions.maximum() - provisions.upkeep_per_turn()
    );
    assert_eq!(
        board.units.get(1).fixture()?.board_position(),
        Some(Coordinate::new(5, 5))
    );
    Ok(())
}

fn visible_refill_board() -> TestResult<Scenario> {
    let mut board = MapDefinition::parse(
        r#"{
            "width": 20, "height": 9, "theme": "GreenForest",
            "features": [], "depots": [],
            "units": [
                {"id": 1, "position": {"x": 4, "y": 5}, "playerNumber": "Player1",
                    "kind": "Infantry", "direction": "North"},
                {"id": 2, "position": {"x": 5, "y": 2}, "playerNumber": "Player1",
                    "kind": "Truck"},
                {"id": 3, "position": {"x": 18, "y": 8}, "playerNumber": "Player2",
                    "kind": "Infantry", "direction": "West"}
            ]
        }"#,
    )
    .fixture()?
    .scenario()
    .fixture()?;
    board.units.first_mut().fixture()?.set_supplies_for_test(23);
    Ok(board)
}

fn holds(board: &Scenario, player: PlayerNumber) -> TestResult<Vec<UnitOrderInput>> {
    board
        .units
        .iter()
        .filter(|unit| unit.player_number() == player)
        .map(|unit| Ok(hold(unit, unit.board_position().fixture()?)))
        .collect()
}

fn order_for<'a>(orders: &'a mut [UnitOrderInput], id: &str) -> TestResult<&'a mut UnitOrderInput> {
    orders
        .iter_mut()
        .find(|order| order.unit_id == id)
        .fixture()
}

fn submit(board: &mut Scenario, turns: &mut Turns, own_orders: Vec<UnitOrderInput>) -> TestResult {
    let enemy = LEARNED.opponent();
    let enemy_orders = holds(board, enemy)?;
    turns.submit(board, LEARNED, turns.number, own_orders)?;
    turns.submit(board, enemy, turns.number, enemy_orders)?;
    Ok(())
}

fn observe(memory: &mut EnemyMemory, board: &Scenario, turns: &Turns) -> TestResult {
    let visible = visibility::visible_tiles(board, LEARNED);
    assert!(!visible.contains(&CRATE_POSITION));
    let resolution = turns.last_resolution.as_ref().fixture()?;
    let projected = visibility::observed_resolution(board, LEARNED, &visible, resolution);
    memory.observe_resolved_turn(LEARNED, turns, &projected);
    Ok(())
}
