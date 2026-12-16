//! Economic inputs appended to Hard's tactical features by the industry networks.
use super::features;
use crate::{
    ai::{distance, industry, logistics},
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{BuildingKind, FUEL_PER_REFINERY_PER_TURN, Scenario, UnitKind},
    supplies, visibility,
};
use std::collections::BTreeSet;

const EXTRA: [&str; 12] = [
    "cash_in_tank_costs",
    "income_in_infantry_costs",
    "fuel_in_vehicle_loads",
    "refinery_income_in_vehicle_loads",
    "operating_factories",
    "factory_health",
    "busy_factory_slot_share",
    "units_ready_to_deploy",
    "ready_vehicles_without_fuel",
    "known_enemy_factory_health",
    "nearest_factory_to_enemy_contact",
    "nearest_gun_to_enemy_factory",
];
pub(super) const COUNT: usize = features::COUNT + EXTRA.len();
pub(super) const NAMES: &[&str] = &{
    let mut names = [""; COUNT];
    let (base, extra) = names.split_at_mut(features::COUNT);
    base.copy_from_slice(features::NAMES);
    extra.copy_from_slice(&EXTRA);
    names
};

/// Use the frozen league scales, including twelve zeroes on classic maps.
/// The planner passes a simulated board projected from the player's observation.
pub(super) fn extend(
    tactical: [f64; features::COUNT],
    board: &Scenario,
    side: PlayerNumber,
    visible: &BTreeSet<Coordinate>,
) -> [f64; COUNT] {
    let mut row = [0.0; COUNT];
    let (base, industrial) = row.split_at_mut(features::COUNT);
    base.copy_from_slice(&tactical);
    if board
        .buildings
        .iter()
        .any(|b| b.kind == BuildingKind::Factory)
    {
        industrial.copy_from_slice(&economy(board, side, visible));
    }
    row
}

fn economy(
    board: &Scenario,
    side: PlayerNumber,
    visible: &BTreeSet<Coordinate>,
) -> [f64; EXTRA.len()] {
    let mut own_health = 0;
    let mut enemy_health = 0;
    let mut factories = 0;
    let mut threat_distance = 40;
    let mut siege_distance = 40;
    // Keep the trained model's aggregate inputs. Only the local stock
    // at an individual refinery can actually be spent.
    let mut fuel = 0;
    let mut production = 0;
    for building in &board.buildings {
        if let Some(stock) = supplies::refinery_fuel_available(building, side) {
            fuel += stock;
            production += FUEL_PER_REFINERY_PER_TURN;
        }
        if building.kind != BuildingKind::Factory {
            continue;
        }
        let hp = building.hit_points();
        if building.owner == Some(side) && !building.is_destroyed() {
            own_health += hp.current;
            factories += 1;
            for unit in &board.units {
                if unit.player_number() != side
                    && unit.kind() != UnitKind::Truck
                    && visibility::unit_observable(&board.map, visible, unit)
                    && let Some(position) = unit.board_position()
                {
                    threat_distance = threat_distance.min(distance(position, building.position));
                }
            }
        } else if building.owner == Some(side.opponent()) {
            // Unknown damage is treated as zero for publicly known geography.
            let health = if visible.contains(&building.position) {
                hp.current
            } else {
                hp.maximum
            };
            enemy_health += health;
            if health > 0 {
                for unit in &board.units {
                    if unit.player_number() == side
                        && unit.kind() == UnitKind::FieldGun
                        && let Some(position) = unit.board_position()
                    {
                        siege_distance = siege_distance.min(distance(position, building.position));
                    }
                }
            }
        }
    }
    let mut busy = 0;
    let mut ready = 0;
    let mut stranded_vehicles = 0;
    let sources = logistics::stationary_fuel_sources(board, side);
    for unit in &board.factory_units {
        if unit.belongs_to(&board.buildings, side) {
            if unit.turns_left > 0 {
                busy += 1;
            } else {
                ready += 1;
                if unit.kind.uses_fuel()
                    && !industry::has_refueling_exit(board, side, &sources, unit.factory, unit.kind)
                {
                    stranded_vehicles += 1;
                }
            }
        }
    }
    [
        f64::from(board.purse(side).dollars().min(65_536)) / 8192.0,
        f64::from(board.cash_income(side).map_or(0, |x| x.dollars())) / 1024.0,
        f64::from(fuel.min(8192)) / 512.0,
        f64::from(production) / 512.0,
        f64::from(factories),
        f64::from(own_health) / 3.0,
        f64::from(busy) / f64::from(4 * factories.max(1)),
        f64::from(ready),
        f64::from(stranded_vehicles),
        f64::from(enemy_health) / 3.0,
        f64::from(threat_distance) / 40.0,
        f64::from(siege_distance) / 40.0,
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map_definition::MapDefinition,
        test_support::{FixtureValue, TestResult},
    };

    #[test]
    fn hides_opponent_economy_and_unknown_factory_damage() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
            "width": 24, "height": 4, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 0, "y": 1}, "kind": "Factory", "owner": "Player1"},
                {"position": {"x": 23, "y": 1}, "kind": "Factory", "owner": "Player2"},
                {"position": {"x": 23, "y": 2}, "kind": "Refinery", "owner": "Player2"},
                {"position": {"x": 0, "y": 0}, "kind": "City", "owner": "Player1"},
                {"position": {"x": 23, "y": 0}, "kind": "City", "owner": "Player2"}
            ],
            "units": [
                {"id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1",
                    "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 22, "y": 1}, "playerNumber": "Player2",
                    "kind": "Infantry", "direction": "West"}
            ]
        }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let observer = PlayerNumber::Player1;
        let opponent = observer.opponent();
        let sample = |board: &Scenario| {
            let visible = visibility::visible_tiles(board, observer);
            economy(board, observer, &visible)
        };
        let original = sample(&board);
        assert_eq!(
            original,
            [0.125, 0.5, 0.0, 0.0, 1.0, 1.0, 0.0, 0.0, 0.0, 1.0, 1.0, 1.0]
        );
        board.debit_purse(opponent, 512)?;
        board
            .buildings
            .iter_mut()
            .find(|b| b.owner == Some(opponent) && b.kind == BuildingKind::Refinery)
            .fixture()?
            .stock
            .current = 0;
        board
            .buildings
            .iter_mut()
            .find(|b| b.owner == Some(opponent) && b.kind == BuildingKind::Factory)
            .fixture()?
            .damage = 3;
        assert_eq!(original, sample(&board));
        board.debit_purse(observer, 512)?;
        assert_ne!(original, sample(&board));
        Ok(())
    }
}
