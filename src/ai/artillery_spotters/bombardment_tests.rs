use super::{EnemyMemory, PlanningMode, plan_with_forecast_score};
use crate::{
    map::Coordinate,
    map_definition::MapDefinition,
    player_number::PlayerNumber,
    scenario::{Scenario, UnitKind},
    test_support::{FixtureValue, TestResult},
    turns::UnitOrderInput,
};

const TARGET: Coordinate = Coordinate::new(5, 2);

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
