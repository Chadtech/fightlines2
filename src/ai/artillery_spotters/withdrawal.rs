//! An opponent can make room or take cover instead of holding or advancing.
use super::{affordable_path, coordinate_input, distance, neighbors};
use crate::{
    map::{Coordinate, Terrain},
    movement,
    player_number::PlayerNumber,
    scenario::{Scenario, Unit, UnitKind},
    turns::UnitOrderInput,
    visibility,
};
use std::{cmp::Reverse, collections::BTreeSet};

const THREAT_RANGE: i32 = 4;
const MAX_WITHDRAWALS: usize = 2;

/// Start from the planner's observation, then consider only threats visible
/// to the simulated opponent. Leave other units on their defensive orders.
pub(super) fn reply(
    observed: &Scenario,
    player: PlayerNumber,
    defense: &[UnitOrderInput],
) -> Result<Option<Vec<UnitOrderInput>>, &'static str> {
    let opponent = player.opponent();
    let visible = visibility::visible_tiles(observed, opponent);
    let opponent_board = visibility::observed_scenario(observed, opponent, &visible);
    let threats: Vec<_> = opponent_board
        .units
        .iter()
        .filter(|unit| unit.player_number() == player && unit.kind() != UnitKind::Truck)
        .filter_map(Unit::board_position)
        .collect();
    let nearest_threat = |tile| threats.iter().map(|other| distance(tile, *other)).min();
    let mut blocked: BTreeSet<_> = opponent_board
        .units
        .iter()
        .filter_map(Unit::board_position)
        .collect();
    let rules = movement::rules();
    let mut reply = defense.to_vec();
    let mut withdrawn = 0;
    for order in &mut reply {
        let unit = opponent_board
            .units
            .iter()
            .find(|unit| unit.id() == order.unit_id)
            .ok_or("the AI reply has no unit.")?;
        match unit.kind() {
            UnitKind::Infantry | UnitKind::Tank => {}
            UnitKind::FieldGun | UnitKind::Truck => continue,
        }
        let Some(origin) = unit.board_position() else {
            continue;
        };
        let Some(nearest_before) =
            nearest_threat(origin).filter(|distance| *distance <= THREAT_RANGE)
        else {
            continue;
        };
        let rule = rules
            .iter()
            .find(|rule| rule.kind == unit.kind())
            .ok_or("the AI reply unit has no movement rule.")?;
        let rank = |tile: Coordinate, distance| {
            let cover = matches!(
                observed.map.tile_at(tile),
                Some(Terrain::Forest | Terrain::Hills)
            );
            (i32::from(cover) * 2 + distance, cover)
        };
        let before = rank(origin, nearest_before);
        let mut exits: Vec<_> = neighbors(origin)
            .filter(|tile| !blocked.contains(tile))
            .filter(|tile| {
                observed.map.tile_at(*tile).is_some_and(|terrain| {
                    rule.terrain_costs
                        .iter()
                        .any(|entry| entry.terrain == terrain && entry.cost > 0)
                })
            })
            .filter_map(|tile| {
                let nearest = nearest_threat(tile)?;
                let after = rank(tile, nearest);
                (nearest >= nearest_before && after > before).then_some((Reverse(after), tile))
            })
            .collect();
        exits.sort();
        for (_, exit) in exits {
            let path = affordable_path(&opponent_board, unit, &[origin, exit], false)?;
            if path.len() != 2 {
                continue;
            }
            order.path = path.into_iter().map(coordinate_input).collect();
            order.ambush = None;
            order.direction = None;
            blocked.insert(exit);
            withdrawn += 1;
            break;
        }
        if withdrawn == MAX_WITHDRAWALS {
            break;
        }
    }
    Ok((withdrawn > 0).then_some(reply))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        ai::artillery_spotters::{
            EnemyMemory, PlanningMode, defensive_orders, plan_with_forecast_score,
        },
        map_definition::MapDefinition,
        test_support::{FixtureValue, TestResult},
        turns,
    };
    use std::cell::Cell;

    fn battlefield() -> TestResult<Scenario> {
        MapDefinition::parse(
            r#"{
                "width": 8, "height": 6, "theme": "GreenForest", "depots": [],
                "features": [
                    {"position": {"x": 3, "y": 0}, "terrain": "Forest"},
                    {"position": {"x": 3, "y": 3}, "terrain": "Forest"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 3, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "South"},
                    {"id": 2, "position": {"x": 3, "y": 2}, "playerNumber": "Player2", "kind": "Infantry", "direction": "North"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()
    }

    #[test]
    fn withdrawal_needs_a_visible_threat_and_prefers_cover() -> TestResult {
        let mut board = battlefield()?;
        let player = PlayerNumber::Player1;
        let defense = defensive_orders(&board, player)?;
        assert!(reply(&board, player, &defense)?.is_none());

        board.units.first_mut().fixture()?.reveal_position();
        let orders = reply(&board, player, &defense)?.fixture()?;
        let order = orders.first().fixture()?;
        let destination = order.path.last().fixture()?;
        assert_eq!((destination.x, destination.y), (3, 3));
        assert!(order.ambush.is_none());
        turns::validate(&board, player.opponent(), orders)?;
        Ok(())
    }

    #[test]
    fn learned_planning_scores_withdrawal_and_artillery_spotters_does_not() -> TestResult {
        let mut board = battlefield()?;
        board.units.first_mut().fixture()?.reveal_position();
        let defender = board.units.last().fixture()?.unit_id();
        let cover = Coordinate::new(3, 3);
        let player = PlayerNumber::Player1;
        let saw_withdrawal = |mode| -> TestResult<bool> {
            let saw_cover = Cell::new(false);
            plan_with_forecast_score(
                &board,
                player,
                &EnemyMemory::default(),
                1,
                0,
                mode,
                |forecast, _, _| {
                    if forecast.units.iter().any(|unit| {
                        unit.unit_id() == defender && unit.board_position() == Some(cover)
                    }) {
                        saw_cover.set(true);
                    }
                    0
                },
            )?;
            Ok(saw_cover.get())
        };
        assert!(!saw_withdrawal(PlanningMode::ArtillerySpotters)?);
        assert!(saw_withdrawal(PlanningMode::Learned)?);
        Ok(())
    }
}
