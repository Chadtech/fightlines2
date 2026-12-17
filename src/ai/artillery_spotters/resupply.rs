use super::{EnemyMemory, RouteSearch, neighbors};
use crate::{
    map::Coordinate,
    scenario::{ResourceKind, Scenario, Unit, UnitKind},
    supplies::{self, GroundSupplyCrate},
};
use std::{cmp::Reverse, collections::BTreeSet};

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum RefillSource {
    Visible,
    Remembered,
}

pub(super) struct LastChanceRefill {
    pub(super) path: Vec<Coordinate>,
    pub(super) source: RefillSource,
}

/// If a quiet turn would use up the walking reserve of the last infantry,
/// give its affordable refill priority. A remembered crate is a destination
/// worth trying; forecasts count only ground crates in the observation.
pub(super) fn last_chance_path(
    observed: &Scenario,
    visible: &BTreeSet<Coordinate>,
    memory: &EnemyMemory,
    infantry: &Unit,
    reserved: &BTreeSet<Coordinate>,
) -> Result<Option<LastChanceRefill>, &'static str> {
    let origin = infantry
        .board_position()
        .ok_or("the AI infantry is not on the map.")?;
    let provisions = infantry.supplies();
    let current = provisions.current();
    let capacity = provisions.maximum();
    let upkeep = provisions.upkeep_per_turn();
    let city_supply =
        |tile| supplies::city_supply_at(&observed.buildings, infantry.player_number(), tile);
    let upkeep_at_origin = upkeep - city_supply(origin);
    if current * 2 >= capacity || resupply_in_place(observed, infantry, origin, upkeep_at_origin) {
        return Ok(None);
    }

    let crates = observed
        .supply_crates
        .iter()
        .map(|source| (RefillSource::Visible, source))
        .chain(
            memory
                .remembered_supply_crates(visible)
                .map(|source| (RefillSource::Remembered, source)),
        )
        .filter(|(_, source)| supply_stock(source) > upkeep)
        .filter(|(_, source)| !supplies::adjacent(source.position, origin))
        .collect::<Vec<_>>();
    if crates.is_empty() {
        return Ok(None);
    }

    let routes = RouteSearch::for_resupply(observed, infantry, reserved)?;
    let after_holding = (current - upkeep_at_origin).max(0);
    let mut best = None;
    for (source_kind, source) in crates {
        for destination in neighbors(source.position).chain([source.position]) {
            let Some(path) = routes.path_ending_at(destination)? else {
                continue;
            };
            let cost = provisions.movement_cost(&observed.map, &path);
            let after_travel = current - cost;
            let refill = source.stock.current + city_supply(destination);
            let after_refill = ((after_travel + refill).min(capacity) - upkeep).max(0);
            if after_refill <= after_holding {
                continue;
            }
            let rank = (
                source_kind,
                cost,
                Reverse(source.stock.current),
                destination,
            );
            if best.as_ref().is_none_or(|(prior, _)| rank < *prior) {
                best = Some((rank, path));
            }
        }
    }
    let next_turn_budget = (after_holding - upkeep).max(0);
    Ok(best
        .filter(|((_, cost, _, _), _)| *cost > next_turn_budget)
        .map(|((source, _, _, _), path)| LastChanceRefill { path, source }))
}

fn supply_stock(source: &GroundSupplyCrate) -> i32 {
    match source.stock.kind {
        ResourceKind::Supply => source.stock.current,
        ResourceKind::Fuel => 0,
    }
}

fn resupply_in_place(
    scenario: &Scenario,
    infantry: &Unit,
    origin: Coordinate,
    upkeep: i32,
) -> bool {
    scenario.buildings.iter().any(|building| {
        building.stock_visible
            && !building.is_destroyed()
            && building.kind.resource_kind() == Some(ResourceKind::Supply)
            && building.stock.current > upkeep
            && supplies::adjacent(building.position, origin)
    }) || scenario
        .supply_crates
        .iter()
        .any(|source| supply_stock(source) > upkeep && supplies::adjacent(source.position, origin))
        || scenario.units.iter().any(|truck| {
            truck.kind() == UnitKind::Truck
                && truck.player_number() == infantry.player_number()
                && truck
                    .board_position()
                    .is_some_and(|tile| supplies::adjacent(tile, origin))
                && truck
                    .supply_cargo
                    .iter()
                    .any(|stock| stock.kind == ResourceKind::Supply && stock.current > upkeep)
        })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map_definition::MapDefinition,
        scenario::{Building, BuildingKind},
        supplies::CargoStock,
        test_support::{FixtureValue, TestResult},
    };

    #[test]
    fn last_chance_refill_improves_end_of_turn_provisions() -> TestResult {
        let mut scenario = MapDefinition::parse(
            r#"{
                "width": 5, "height": 1, "theme": "GreenForest", "depots": [],
                "features": [
                    {"position": {"x": 1, "y": 0}, "terrain": "Forest"},
                    {"position": {"x": 2, "y": 0}, "terrain": "Forest"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1",
                        "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 4, "y": 0}, "playerNumber": "Player2",
                        "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        scenario.units.truncate(1);
        let path = [
            Coordinate::new(0, 0),
            Coordinate::new(1, 0),
            Coordinate::new(2, 0),
        ];
        let crate_position = Coordinate::new(3, 0);
        let visible = BTreeSet::from([crate_position]);
        let memory = EnemyMemory::default();
        let reserved = BTreeSet::new();

        // Two forest steps cost 34. At 39 supplies, a crate with 38 leaves
        // 39 after upkeep. Holding leaves 35 and puts the route out of reach.
        for (current, stock, expected) in [
            (39, 38, Some(path.as_slice())),
            (39, 34, None), // The refill ties with holding.
            (37, 38, None), // The route is already unaffordable.
            (42, 38, None), // The route will still be affordable next turn.
        ] {
            scenario
                .units
                .first_mut()
                .fixture()?
                .set_supplies_for_test(current);
            scenario.supply_crates = vec![GroundSupplyCrate {
                position: crate_position,
                stock: CargoStock::new(ResourceKind::Supply, stock),
            }];
            let infantry = scenario.units.first().fixture()?;
            let route = last_chance_path(&scenario, &visible, &memory, infantry, &reserved)?;
            assert_eq!(
                route.as_ref().map(|route| route.path.as_slice()),
                expected,
                "{current} supplies, crate stock {stock}"
            );
        }

        // On a city, 41 leaves exactly 38 after holding, enough to walk
        // next turn. With 40 the infantry needs to leave now.
        let infantry = scenario.units.first().fixture()?;
        let owner = infantry.player_number();
        scenario.buildings.push(Building::new(
            BuildingKind::City,
            infantry.board_position().fixture()?,
            Some(owner),
        ));
        scenario.supply_crates.first_mut().fixture()?.stock.current = 38;
        for (current, last_chance) in [(41, false), (40, true)] {
            scenario
                .units
                .first_mut()
                .fixture()?
                .set_supplies_for_test(current);
            let infantry = scenario.units.first().fixture()?;
            let route = last_chance_path(&scenario, &visible, &memory, infantry, &reserved)?;
            assert_eq!(route.is_some(), last_chance);
        }
        let infantry = scenario.units.first().fixture()?;
        // The city and four nearby supplies together more than cover upkeep.
        scenario.supply_crates.push(GroundSupplyCrate {
            position: Coordinate::new(1, 0),
            stock: CargoStock::new(ResourceKind::Supply, 4),
        });
        assert!(last_chance_path(&scenario, &visible, &memory, infantry, &reserved)?.is_none());
        scenario.supply_crates.pop().fixture()?;

        // A city at the destination makes a crate that only repays the walk worthwhile.
        scenario.buildings.first_mut().fixture()?.position = Coordinate::new(2, 0);
        scenario.supply_crates.first_mut().fixture()?.stock.current = 34;
        assert!(last_chance_path(&scenario, &visible, &memory, infantry, &reserved)?.is_some());
        Ok(())
    }
}
