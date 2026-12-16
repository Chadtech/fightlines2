use super::{EnemyMemory, PlanningMode, plan_with_forecast_score};
use crate::{
    ai::{ForecastTurn, artillery_spotters, coordinate_input, easy, hold, learned},
    map::{Coordinate, Map},
    map_definition::MapDefinition,
    player_number::PlayerNumber,
    scenario::{Building, BuildingKind, Scenario, UnitKind},
    test_support::{FixtureValue, TestResult},
    turns::{Turns, UnitOrderInput},
    visibility::{self, PlayerObservation},
};

const TARGET: Coordinate = Coordinate::new(5, 2);
const LANDING: Coordinate = Coordinate::new(10, 2);

struct GunTurn {
    board: Scenario,
    observation: PlayerObservation,
    memory: EnemyMemory,
}

impl GunTurn {
    fn planning_board(&self, number: i32) -> Scenario {
        let player = PlayerNumber::Player1;
        let visible = visibility::visible_tiles(&self.board, player);
        let turn = ForecastTurn {
            number,
            collision_seed: 0,
        };
        turn.planning_board(&self.board, player, &visible, &self.memory.gun_reveals)
    }

    fn expects_gun_reveal(&self, turn: i32) -> TestResult<bool> {
        let forecast = self.planning_board(turn);
        Ok(forecast.units.first().fixture()?.position_revealed())
    }

    fn saw_collision(&self) -> TestResult<bool> {
        let projected = self.observation.last_resolution.as_ref().fixture()?;
        Ok(projected
            .frames
            .iter()
            .any(|frame| !frame.collisions.is_empty()))
    }
}

fn forest_gun() -> TestResult<Scenario> {
    MapDefinition::parse(
        r#"{
            "width": 13, "height": 5, "theme": "GreenForest",
            "features": [{"terrain": "Forest", "position": {"x": 2, "y": 2}}],
            "depots": [],
            "units": [
                {"id": 1, "playerNumber": "Player1", "kind": "FieldGun",
                 "position": {"x": 2, "y": 2}, "direction": "East"},
                {"id": 2, "playerNumber": "Player2", "kind": "Infantry",
                 "position": {"x": 3, "y": 2}, "direction": "West"},
                {"id": 3, "playerNumber": "Player2", "kind": "Infantry",
                 "position": {"x": 10, "y": 2}, "direction": "West"}
            ]
        }"#,
    )
    .fixture()?
    .scenario()
    .fixture()
}

fn bombard(mut board: Scenario, aim: Coordinate) -> TestResult<GunTurn> {
    board.units.last_mut().fixture()?.dig_in();
    let player = PlayerNumber::Player1;
    let gun = board.units.first().fixture()?;
    let mut fire = hold(gun, gun.board_position().fixture()?);
    fire.indirect_fire = Some(coordinate_input(aim));
    let defense = board
        .units
        .iter()
        .filter(|unit| unit.player_number() == player.opponent())
        .map(|unit| Ok(hold(unit, unit.board_position().fixture()?)))
        .collect::<TestResult<Vec<_>>>()?;
    resolve_gun_turn(board, fire, defense)
}

fn resolve_gun_turn(
    mut board: Scenario,
    gun_order: UnitOrderInput,
    enemy_orders: Vec<UnitOrderInput>,
) -> TestResult<GunTurn> {
    let player = PlayerNumber::Player1;
    let mut observation = PlayerObservation::new(&board, player);
    let mut turns = Turns::new(1, 0);
    turns.submit(&mut board, player, 1, vec![gun_order])?;
    turns.submit(&mut board, player.opponent(), 1, enemy_orders)?;
    observation.resolve(&board, player, turns.last_resolution.as_ref().fixture()?);
    let projected = observation.last_resolution.as_ref().fixture()?;
    let mut memory = EnemyMemory::default();
    memory.observe_resolved_turn(player, &turns, projected);
    Ok(GunTurn {
        board,
        observation,
        memory,
    })
}

fn blocked_entry(terrain: &str, mover: PlayerNumber) -> TestResult<GunTurn> {
    let mut board = forest_gun()?;
    board.units.truncate(2);
    board.map = Map::from_ascii(terrain).fixture()?;
    let gun_tile = Coordinate::new(0, 0);
    let adjacent = Coordinate::new(1, 0);
    let gun = board.units.first_mut().fixture()?;
    gun.move_to(gun_tile);
    let mut gun_order = hold(gun, gun_tile);
    let infantry = board.units.last_mut().fixture()?;
    let infantry_order = match mover {
        PlayerNumber::Player1 => {
            gun_order.path.push(coordinate_input(adjacent));
            infantry.move_to(adjacent);
            hold(infantry, adjacent)
        }
        PlayerNumber::Player2 => {
            let start = Coordinate::new(2, 0);
            infantry.move_to(start);
            let mut advance = hold(infantry, start);
            advance.path.push(coordinate_input(adjacent));
            advance.path.push(coordinate_input(gun_tile));
            advance
        }
    };
    resolve_gun_turn(board, gun_order, vec![infantry_order])
}

#[test]
fn a_visible_blocked_entry_exposes_a_silent_forest_gun_for_one_turn() -> TestResult {
    let mut contact = blocked_entry("#..\n#..", PlayerNumber::Player2)?;
    let projected = contact.observation.last_resolution.as_ref().fixture()?;
    assert!(projected.frames.iter().all(|frame| frame.shots.is_empty()));
    assert!(contact.saw_collision()?);
    assert!(contact.board.units.first().fixture()?.position_revealed());
    assert!(contact.expects_gun_reveal(2)?);
    assert!(!contact.expects_gun_reveal(3)?);

    contact
        .board
        .units
        .first_mut()
        .fixture()?
        .move_to(Coordinate::new(0, 1));
    assert!(!contact.expects_gun_reveal(2)?);
    Ok(())
}

#[test]
fn a_concealed_mover_does_not_confirm_gun_exposure() -> TestResult {
    let contact = blocked_entry("##.", PlayerNumber::Player2)?;
    assert!(!contact.saw_collision()?);
    assert!(contact.board.units.first().fixture()?.position_revealed());
    assert!(!contact.expects_gun_reveal(2)?);
    Ok(())
}

#[test]
fn a_gun_blocked_by_concealed_infantry_stays_hidden() -> TestResult {
    let contact = blocked_entry("##", PlayerNumber::Player1)?;
    assert!(contact.saw_collision()?);
    assert!(!contact.board.units.first().fixture()?.position_revealed());
    assert!(!contact.expects_gun_reveal(2)?);
    Ok(())
}

#[test]
fn visible_contact_on_open_ground_does_not_grant_a_reveal() -> TestResult {
    // The hill hides the gun when the infantry plans its route.
    let contact = blocked_entry(".%.", PlayerNumber::Player2)?;
    assert!(contact.saw_collision()?);
    assert!(!contact.board.units.first().fixture()?.position_revealed());
    assert!(!contact.expects_gun_reveal(2)?);
    Ok(())
}

#[test]
fn a_hidden_nonlethal_hit_and_a_miss_produce_the_same_orders() -> TestResult {
    let mut off_target = forest_gun()?;
    off_target
        .units
        .last_mut()
        .fixture()?
        .move_to(Coordinate::new(11, 2));
    let miss = bombard(off_target, LANDING)?;
    let hit = bombard(forest_gun()?, LANDING)?;
    let health = hit.board.units.last().fixture()?.hit_points();
    assert!((1..health.maximum()).contains(&health.current()));

    let player = PlayerNumber::Player1;
    let origin = Coordinate::new(2, 2);
    let sees_gun = |board| visibility::visible_tiles(board, player.opponent()).contains(&origin);
    assert!(!sees_gun(&miss.board));
    assert!(sees_gun(&hit.board));
    assert!(!hit.expects_gun_reveal(2)?);
    assert_eq!(miss.planning_board(2), hit.planning_board(2));
    assert_eq!(
        serde_json::to_value(&miss.observation.last_resolution)?,
        serde_json::to_value(&hit.observation.last_resolution)?
    );

    let orders = |result: &GunTurn| -> TestResult<_> {
        let board = &result.board;
        let memory = &result.memory;
        Ok(serde_json::to_value([
            learned::plan(board, player, memory, 2, 0)?,
            artillery_spotters::plan(board, player, memory, 2, 0)?,
            easy::plan_with_observation(board, player, 2, 0, &result.observation)?,
        ])?)
    };
    assert_eq!(orders(&miss)?, orders(&hit)?);
    Ok(())
}

#[test]
fn a_confirmed_hit_exposes_the_gun_even_after_the_target_disappears() -> TestResult {
    let mut board = forest_gun()?;
    board.units.last_mut().fixture()?.reveal_position();
    let mut hit = bombard(board, LANDING)?;
    let player = PlayerNumber::Player1;
    assert!(!visibility::visible_tiles(&hit.board, player).contains(&LANDING));
    assert!(hit.expects_gun_reveal(2)?);
    assert!(!hit.expects_gun_reveal(3)?);
    hit.board
        .units
        .first_mut()
        .fixture()?
        .move_to(Coordinate::new(1, 2));
    assert!(!hit.expects_gun_reveal(2)?);
    Ok(())
}

#[test]
fn only_confirmed_enemy_building_damage_informs_the_planner() -> TestResult {
    for position in [Coordinate::new(2, 1), Coordinate::new(9, 1)] {
        let mut board = forest_gun()?;
        let player = PlayerNumber::Player1;
        board.buildings.push(Building::new(
            BuildingKind::City,
            position,
            Some(player.opponent()),
        ));
        let visible = visibility::visible_tiles(&board, player).contains(&position);
        let hit = bombard(board, position)?;
        let gun = hit.board.units.first().fixture()?;
        assert!(gun.position_revealed());
        assert_eq!(hit.expects_gun_reveal(2)?, visible);
    }
    Ok(())
}

fn encircled_hill(target_kind: UnitKind) -> TestResult<Scenario> {
    let mut definition = MapDefinition::parse(
        r#"{
            "width": 8, "height": 5, "theme": "GreenForest",
            "depots": [],
            "features": [
                {"terrain": "Hills", "position": {"x": 5, "y": 2}},
                {"terrain": "Mountains", "position": {"x": 4, "y": 2}},
                {"terrain": "Mountains", "position": {"x": 5, "y": 1}},
                {"terrain": "Mountains", "position": {"x": 5, "y": 3}},
                {"terrain": "Mountains", "position": {"x": 6, "y": 2}}
            ],
            "units": [
                {"id": 1, "playerNumber": "Player1", "kind": "FieldGun",
                 "position": {"x": 2, "y": 1}, "direction": "East"},
                {"id": 2, "playerNumber": "Player1", "kind": "FieldGun",
                 "position": {"x": 2, "y": 3}, "direction": "East"},
                {"id": 3, "playerNumber": "Player2", "kind": "Tank",
                 "position": {"x": 5, "y": 2}, "direction": "West"}
            ]
        }"#,
    )
    .fixture()?;
    definition.units.last_mut().fixture()?.kind = target_kind;
    let mut scenario = definition.scenario().fixture()?;
    scenario.units.last_mut().fixture()?.reveal_position();
    Ok(scenario)
}

fn plan(scenario: &Scenario, mode: PlanningMode) -> TestResult<Vec<UnitOrderInput>> {
    plan_with_forecast_score(
        scenario,
        PlayerNumber::Player1,
        &EnemyMemory::default(),
        1,
        0,
        mode,
        |_, _, _| 0,
    )
    .fixture()
}

fn shell_count(orders: &[UnitOrderInput], target: Coordinate) -> usize {
    orders
        .iter()
        .filter_map(|order| order.indirect_fire.as_ref())
        .filter(|shell| shell.x == target.x() && shell.y == target.y())
        .count()
}

#[test]
fn a_second_gun_saves_its_shell_when_one_can_kill() -> TestResult {
    let scenario = encircled_hill(UnitKind::FieldGun)?;
    let orders = plan(&scenario, PlanningMode::ArtillerySpotters)?;
    assert_eq!(shell_count(&orders, TARGET), 1);
    Ok(())
}

#[test]
fn the_battery_concentrates_fire_when_one_shell_leaves_the_target_alive() -> TestResult {
    // Ambush protects the tank on this hill enough to survive either gun alone.
    let scenario = encircled_hill(UnitKind::Tank)?;
    let orders = plan(&scenario, PlanningMode::ArtillerySpotters)?;
    assert_eq!(shell_count(&orders, TARGET), 2);
    Ok(())
}

#[test]
fn a_gun_can_aim_where_a_tank_is_expected_to_leave_cover() -> TestResult {
    let scenario = MapDefinition::parse(
        r#"{
            "width": 8, "height": 5, "theme": "GreenForest",
            "features": [{"terrain": "Hills", "position": {"x": 6, "y": 4}}],
            "depots": [{"kind": "Fortress", "position": {"x": 3, "y": 2}}],
            "units": [
                {"id": 1, "playerNumber": "Player1", "kind": "FieldGun",
                 "position": {"x": 6, "y": 4}, "direction": "West"},
                {"id": 2, "playerNumber": "Player2", "kind": "Tank",
                 "position": {"x": 3, "y": 2}, "direction": "East"}
            ]
        }"#,
    )
    .fixture()?
    .scenario()
    .fixture()?;
    // The hill gives sight of the fortress. The tank advances out of cover
    // toward the center without crossing an ambush line from the gun.
    let orders = plan(&scenario, PlanningMode::ArtillerySpotters)?;
    assert_eq!(shell_count(&orders, Coordinate::new(4, 2)), 1);
    Ok(())
}

#[test]
fn learned_artillery_can_aim_at_a_withdrawal_destination() -> TestResult {
    let scenario = MapDefinition::parse(
        r#"{
            "width": 5, "height": 4, "theme": "GreenForest",
            "features": [
                {"terrain": "Water", "position": {"x": 4, "y": 1}},
                {"terrain": "Water", "position": {"x": 3, "y": 2}},
                {"terrain": "Water", "position": {"x": 3, "y": 3}},
                {"terrain": "Forest", "position": {"x": 4, "y": 3}}
            ],
            "depots": [{"kind": "Fortress", "position": {"x": 4, "y": 2}}],
            "units": [
                {"id": 1, "playerNumber": "Player1", "kind": "FieldGun",
                 "position": {"x": 2, "y": 0}, "direction": "South"},
                {"id": 2, "playerNumber": "Player2", "kind": "Infantry",
                 "position": {"x": 4, "y": 2}, "direction": "North"}
            ]
        }"#,
    )
    .fixture()?
    .scenario()
    .fixture()?;
    // Water cuts off the advance toward the gun, leaving a forest withdrawal
    // as the only way for the infantry to leave the fortress.
    let withdrawal = Coordinate::new(4, 3);
    let medium = plan(&scenario, PlanningMode::ArtillerySpotters)?;
    let hard = plan(&scenario, PlanningMode::Learned)?;
    assert_eq!(shell_count(&medium, withdrawal), 0);
    assert_eq!(shell_count(&hard, withdrawal), 1);
    Ok(())
}
