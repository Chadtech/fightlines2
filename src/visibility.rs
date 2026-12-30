use crate::{
    combat::CombatKind,
    map::{Coordinate, Map, Terrain},
    player_number::PlayerNumber,
    scenario::{Building, BuildingKind, Direction, Scenario, Unit, UnitKind},
    supplies::GroundSupplyCrate,
    turns::{TurnFrame, TurnResolution, UnitDeparture},
};
use std::collections::{BTreeMap, BTreeSet};
use std::iter;

fn building_condition_visible(
    building: &Building,
    player: PlayerNumber,
    visible: &BTreeSet<Coordinate>,
) -> bool {
    // Owners retain their economic buildings' condition, even when under fog.
    (building.kind.requires_owner() && building.owner == Some(player))
        || visible.contains(&building.position)
}

/// Per-player building condition and freight observations, advanced during resolution.
/// Memories are presentation data only; validation uses observed_scenario.
pub struct PlayerObservation {
    building_damage: BTreeMap<Coordinate, i32>,
    pub supply_crates: Vec<GroundSupplyCrate>,
    pub last_resolution: Option<TurnResolution>,
}

impl PlayerObservation {
    pub fn new(scenario: &Scenario, player: PlayerNumber) -> Self {
        let visible = visible_tiles(scenario, player);
        let mut observation = Self {
            building_damage: scenario
                .buildings
                .iter()
                .map(|building| {
                    (
                        building.position,
                        if building_condition_visible(building, player, &visible) {
                            building.damage
                        } else {
                            0
                        },
                    )
                })
                .collect(),
            supply_crates: Vec::new(),
            last_resolution: None,
        };
        observation.refresh_crates(&scenario.supply_crates, &visible);
        observation
    }

    pub fn resolve(
        &mut self,
        scenario: &Scenario,
        player: PlayerNumber,
        resolution: &TurnResolution,
    ) {
        let visible = visible_tiles(scenario, player);
        let mut projected = observed_resolution(scenario, player, &visible, resolution);
        // A successful deployment establishes a last known crate even if the
        // factory has no nearby observers. Actual sightings still supersede it.
        for report in &projected.reports {
            for deployed in &report.deployed_crates {
                self.supply_crates
                    .retain(|old| old.position != deployed.position);
                self.supply_crates.push(deployed.clone());
            }
        }
        for frame in &mut projected.frames {
            let sight = frame.visible_tiles.iter().copied().collect();
            self.refresh_buildings(&mut frame.buildings, player, &sight);
            self.refresh_crates(&frame.supply_crates, &sight);
            frame.supply_crates = self.supply_crates.clone();
        }
        let mut buildings = scenario.buildings.clone();
        self.refresh_buildings(&mut buildings, player, &visible);
        self.refresh_crates(&scenario.supply_crates, &visible);
        self.last_resolution = Some(projected);
    }

    /// Current stock stays hidden in fog; only the last observed structural state persists.
    fn refresh_buildings(
        &mut self,
        buildings: &mut [Building],
        player: PlayerNumber,
        visible: &BTreeSet<Coordinate>,
    ) {
        for building in buildings {
            if building_condition_visible(building, player, visible) {
                self.building_damage
                    .insert(building.position, building.damage);
            } else if let Some(damage) = self.building_damage.get(&building.position) {
                building.damage = *damage;
            }
        }
    }

    pub fn apply_building_memory(
        &self,
        buildings: &mut [Building],
        player: PlayerNumber,
        visible: &BTreeSet<Coordinate>,
    ) {
        for building in buildings
            .iter_mut()
            .filter(|building| !building_condition_visible(building, player, visible))
        {
            if let Some(damage) = self.building_damage.get(&building.position) {
                building.damage = *damage;
            }
        }
    }

    fn refresh_crates(&mut self, crates: &[GroundSupplyCrate], visible: &BTreeSet<Coordinate>) {
        // Seeing a square replaces its previous observation, including with absence.
        self.supply_crates
            .retain(|freight| !visible.contains(&freight.position));
        self.supply_crates.extend(
            crates
                .iter()
                .filter(|freight| visible.contains(&freight.position))
                .cloned(),
        );
    }
}

const CITY_SIGHT_RANGE: i32 = 1;

/// Sight is a circular radius measured between tile centers.
pub fn sight_range(kind: UnitKind) -> i32 {
    match kind {
        UnitKind::Infantry => 3,
        UnitKind::FieldGun => 3,
        UnitKind::Truck => 1,
        UnitKind::Tank => 1,
    }
}

pub(crate) fn sight_bonus(map: &Map, position: Coordinate) -> i32 {
    match map.tile_at(position) {
        Some(Terrain::Mountains) => 2,
        Some(Terrain::Hills) => 1,
        _ => 0,
    }
}

/// Natural sight from a position using the given unit kind's range.
/// Forests conceal other tiles' contents, and combat reveals are applied separately.
pub(crate) fn terrain_sight(
    map: &Map,
    origin: Coordinate,
    kind: UnitKind,
) -> impl Iterator<Item = Coordinate> + '_ {
    sight_from(map, origin, sight_range(kind))
}

fn sight_from(
    map: &Map,
    origin: Coordinate,
    base_range: i32,
) -> impl Iterator<Item = Coordinate> + '_ {
    let range = base_range + sight_bonus(map, origin);
    let min_x = (origin.x() - range).max(0);
    let max_x = (origin.x() + range).min(map.width() - 1);
    let min_y = (origin.y() - range).max(0);
    let max_y = (origin.y() + range).min(map.height() - 1);
    let visible_tiles = (min_y..=max_y).flat_map(move |y| {
        (min_x..=max_x).filter_map(move |x| {
            let target = Coordinate::new(x as u16, y as u16);
            let dx = x - origin.x();
            let dy = y - origin.y();
            let within_sight = dx * dx + dy * dy <= range * range;
            (target != origin
                && within_sight
                && map.tile_at(target) != Some(Terrain::Forest)
                && clear_line(map, origin, target))
            .then_some(target)
        })
    });
    // The observer's square is known even in a forest.
    iter::once(origin).chain(visible_tiles)
}

pub fn visible_tiles(scenario: &Scenario, player_number: PlayerNumber) -> BTreeSet<Coordinate> {
    let mut visible = BTreeSet::new();
    for (unit, origin) in scenario
        .units
        .iter()
        .filter(|unit| unit.player_number() == player_number && unit.is_alive())
        .filter_map(|unit| unit.board_position().map(|origin| (unit, origin)))
    {
        visible.extend(terrain_sight(&scenario.map, origin, unit.kind()));
    }
    for building in scenario
        .buildings
        .iter()
        .filter(|building| building.owner == Some(player_number) && !building.is_destroyed())
    {
        match building.kind {
            BuildingKind::City => visible.extend(sight_from(
                &scenario.map,
                building.position,
                CITY_SIGHT_RANGE,
            )),
            BuildingKind::Factory | BuildingKind::Refinery => {
                visible.insert(building.position);
            }
            BuildingKind::Supply | BuildingKind::Fuel | BuildingKind::Fortress => {}
        }
    }
    // Revealed positions contribute only their occupied tile.
    visible.extend(
        scenario
            .units
            .iter()
            .filter(|unit| unit.player_number() != player_number && unit.position_revealed())
            .filter_map(Unit::board_position),
    );
    visible
}

/// Trace cells crossed by the center-to-center sight line. Touching a corner
/// does not enter the adjacent cells, so their terrain does not block sight.
/// Target hills and mountains remain visible; forests conceal their contents.
/// Intervening hills, mountains and forests block ground-level observers.
/// Hill observers see over hills and forests, but mountains still block them.
/// Mountain observers see over all terrain; forests still conceal their contents.
pub(crate) fn clear_line(map: &Map, origin: Coordinate, target: Coordinate) -> bool {
    let origin_terrain = map.tile_at(origin);
    match origin_terrain {
        Some(Terrain::Mountains) => return true,
        Some(
            Terrain::Hills
            | Terrain::Forest
            | Terrain::Plain
            | Terrain::Water
            | Terrain::Beach
            | Terrain::Road(_),
        )
        | None => {}
    }
    let dx = target.x() - origin.x();
    let dy = target.y() - origin.y();
    let nx = dx.abs();
    let ny = dy.abs();
    let mut x = origin.x();
    let mut y = origin.y();
    let mut ix = 0;
    let mut iy = 0;
    let blocks = |x: i32, y: i32| {
        let position = Coordinate::new(x as u16, y as u16);
        let blocking_terrain = match map.tile_at(position) {
            Some(Terrain::Mountains) => true,
            Some(Terrain::Hills | Terrain::Forest) => origin_terrain != Some(Terrain::Hills),
            Some(Terrain::Plain | Terrain::Water | Terrain::Beach | Terrain::Road(_)) | None => {
                false
            }
        };
        position != origin && position != target && blocking_terrain
    };
    while ix < nx || iy < ny {
        let decision =
            i64::from(1 + 2 * ix) * i64::from(ny) - i64::from(1 + 2 * iy) * i64::from(nx);
        if decision == 0 {
            x += dx.signum();
            y += dy.signum();
            ix += 1;
            iy += 1;
        } else if decision < 0 {
            x += dx.signum();
            ix += 1;
        } else {
            y += dy.signum();
            iy += 1;
        }
        if blocks(x, y) {
            return false;
        }
    }
    true
}

pub(crate) fn observable(map: &Map, visible: &BTreeSet<Coordinate>, position: Coordinate) -> bool {
    visible.contains(&position) && map.tile_at(position) != Some(Terrain::Forest)
}

/// Revealed units are visible even when forest terrain conceals the tile's contents.
pub(crate) fn unit_observable(map: &Map, visible: &BTreeSet<Coordinate>, unit: &Unit) -> bool {
    unit.board_position()
        .is_some_and(|position| unit.position_revealed() || observable(map, visible, position))
}

pub fn observed_scenario(
    scenario: &Scenario,
    player_number: PlayerNumber,
    visible: &BTreeSet<Coordinate>,
) -> Scenario {
    let mut observed = scenario.clone();
    observed.conceal_opponent_purse(player_number);
    observed.conceal_opponent_factory_inventory(player_number);
    observed.units.retain(|unit| {
        unit.player_number() == player_number || unit_observable(&scenario.map, visible, unit)
    });
    for unit in &mut observed.units {
        if unit.player_number() != player_number {
            unit.conceal_resources();
        } else if unit.kind() == UnitKind::FieldGun {
            // The defender sees a damaging gun. Its owner cannot use that
            // reveal as confirmation that a shell landed on a hidden target.
            unit.finish_position_reveal(false);
        }
    }
    for building in &mut observed.buildings {
        let condition_visible = building_condition_visible(building, player_number, visible);
        if !condition_visible {
            building.damage = 0;
        }
        // Seeing an opposing refinery reveals its condition, never its private fuel.
        let private_fuel =
            building.kind == BuildingKind::Refinery && building.owner != Some(player_number);
        building.stock_visible = condition_visible && !private_fuel;
        if private_fuel {
            building.stock.current = 0;
        }
    }
    observed
        .supply_crates
        .retain(|supply_crate| visible.contains(&supply_crate.position));
    observed
}

/// Keep own summary events and only wholly observable enemy summaries.
/// Partial enemy sightings are represented exclusively by projected frames.
pub fn observed_resolution(
    scenario: &Scenario,
    player_number: PlayerNumber,
    visible: &BTreeSet<Coordinate>,
    resolution: &TurnResolution,
) -> TurnResolution {
    let mut before = scenario.clone();
    if let Some(first) = resolution.frames.first() {
        before.units = first.units.clone();
        before.buildings = first.buildings.clone();
    }
    let initial_visible = visible_tiles(&before, player_number);
    let mut observed = resolution.clone();
    observed.frames = observed_frames(scenario, player_number, resolution);
    observed
        .reports
        .retain(|report| report.player_number == player_number);
    for report in &mut observed.reports {
        let shots: Vec<_> = observed
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .filter(|shot| {
                shot.attacker.player_number() == player_number
                    && shot.target.player_number() != player_number
            })
            .collect();
        report.damage_inflicted = shots
            .iter()
            .map(|shot| {
                (shot.target_health.before.current() - shot.target_health.after.current()).max(0)
            })
            .sum();
        report.enemy_units_destroyed = shots
            .iter()
            .filter(|shot| {
                shot.target_health.before.current() > 0 && shot.target_health.after.current() == 0
            })
            .map(|shot| shot.target.unit_id())
            .collect::<BTreeSet<_>>()
            .len() as i32;
    }
    observed.events.retain(|event| {
        let unit: Option<&Unit> = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == event.unit_id)
            .or_else(|| {
                before
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == event.unit_id)
            });
        unit.is_some_and(|unit| {
            unit.player_number() == player_number
                || (unit
                    .board_position()
                    .is_some_and(|position| observable(&scenario.map, visible, position))
                    && event.path.iter().all(|position| {
                        observable(&scenario.map, &initial_visible, *position)
                            && observable(&scenario.map, visible, *position)
                    })
                    && observed.frames.iter().all(|frame| {
                        frame
                            .units
                            .iter()
                            .any(|seen| seen.unit_id() == event.unit_id)
                            && event.path.iter().all(|position| {
                                frame.visible_tiles.contains(position)
                                    && scenario.map.tile_at(*position) != Some(Terrain::Forest)
                            })
                    }))
        })
    });
    observed
}

fn is_volley(frame: &TurnFrame) -> bool {
    // Shells that miss units still land and can destroy an observing city.
    !frame.shots.is_empty() || !frame.indirect_impacts.is_empty()
}

fn quiet_on_same_board(before: &TurnFrame, after: &TurnFrame) -> bool {
    after.losses.is_empty()
        && after.sabotages.is_empty()
        && after.departures.is_empty()
        && after.collisions.is_empty()
        && !is_volley(after)
        && before.buildings == after.buildings
        && before.supply_crates == after.supply_crates
        && before.visible_tiles == after.visible_tiles
}

fn only_facing_changed(before: &TurnFrame, after: &TurnFrame) -> bool {
    before.units.len() == after.units.len()
        && before.units != after.units
        && quiet_on_same_board(before, after)
        && before
            .units
            .iter()
            .zip(&after.units)
            .all(|(before, after)| {
                if before == after {
                    return true;
                }
                let mut turned = before.clone();
                turned.combat_facing = after.combat_facing;
                &turned == after
            })
}

/// Project authoritative shared frames independently, withholding hidden units.
fn observed_frames(
    scenario: &Scenario,
    player_number: PlayerNumber,
    resolution: &TurnResolution,
) -> Vec<TurnFrame> {
    let mut board_sight = BTreeSet::new();
    let mut volley_sight = None;
    let mut previous_volley = false;
    let mut previous_source = None;
    let mut casualties = BTreeSet::new();
    let mut concealed_casualties = BTreeSet::new();
    let projected_frames = resolution
        .frames
        .iter()
        .enumerate()
        .map(|(index, frame)| {
            let changed_facing = previous_source
                .replace(frame)
                .is_some_and(|before| only_facing_changed(before, frame));
            let facing_only = changed_facing && index + 1 < resolution.frames.len();
            let mut board = scenario.clone();
            board.units = frame.units.clone();
            board.buildings = frame.buildings.clone();
            board.supply_crates = frame.supply_crates.clone();
            // Facing markers do not advance the volley or its feedback pause.
            if !facing_only {
                let volley = is_volley(frame);
                if volley {
                    // Keep pre-impact sight, but never inherit a prior volley's extra sight.
                    volley_sight = Some(std::mem::take(&mut board_sight));
                } else if !previous_volley {
                    volley_sight = None;
                }
                board_sight = visible_tiles(&board, player_number);
                if let Some(held) = &mut volley_sight {
                    held.extend(&board_sight);
                }
                previous_volley = volley;
            }
            let visible = volley_sight.as_ref().unwrap_or(&board_sight);
            let known_endpoint = |position| {
                observable(&board.map, visible, position)
                    || board.units.iter().any(|unit| {
                        unit.board_position() == Some(position)
                            && (unit.player_number() == player_number
                                || unit_observable(&board.map, visible, unit))
                    })
            };
            let mut observed = observed_scenario(&board, player_number, visible);
            // Corpses persist until cleanup. Later sight or a firing reveal
            // must not disclose a casualty that was hidden when it happened.
            for loss in &frame.losses {
                let unit = loss.unit();
                if unit.player_number() != player_number
                    && casualties.insert(unit.unit_id())
                    && !observed
                        .units
                        .iter()
                        .any(|seen| seen.unit_id() == unit.unit_id())
                {
                    concealed_casualties.insert(unit.unit_id());
                }
            }
            observed
                .units
                .retain(|unit| !concealed_casualties.contains(&unit.unit_id()));
            let projected = TurnFrame {
                losses: frame
                    .losses
                    .iter()
                    .filter_map(|loss| loss.projected(&observed.units, player_number))
                    .collect(),
                sabotages: frame
                    .sabotages
                    .iter()
                    .filter(|position| visible.contains(position))
                    .copied()
                    .collect(),
                departures: Vec::new(),
                collisions: frame
                    .collisions
                    .iter()
                    .filter(|collision| {
                        [collision.first_unit_id, collision.second_unit_id]
                            .into_iter()
                            .all(|id| {
                                observed.units.iter().any(|unit| {
                                    unit.unit_id() == id && unit.board_position().is_some()
                                })
                            })
                    })
                    .copied()
                    .collect(),
                indirect_impacts: frame
                    .indirect_impacts
                    .iter()
                    .filter_map(|impact| {
                        // Owners know damage to their buildings even when the tile
                        // and any unit occupying it are outside their sight.
                        let own_building = impact
                            .building
                            .as_ref()
                            .is_some_and(|building| building.owner == Some(player_number));
                        if impact.player_number != player_number
                            && !own_building
                            && !known_endpoint(impact.destination)
                        {
                            return None;
                        }
                        let mut projected = impact.clone();
                        if !own_building && !visible.contains(&impact.destination) {
                            projected.building = None;
                        }
                        // Known target health survives concealed-gun filtering.
                        // Hidden occupants, their health, and hidden casualties do not.
                        projected.target = impact
                            .target
                            .as_ref()
                            .filter(|target| {
                                observed
                                    .units
                                    .iter()
                                    .any(|unit| unit.unit_id() == target.unit.unit_id())
                            })
                            .cloned();
                        projected.attacker = impact
                            .attacker
                            .as_ref()
                            .filter(|attacker| {
                                observed
                                    .units
                                    .iter()
                                    .any(|unit| unit.unit_id() == attacker.unit.unit_id())
                            })
                            .cloned();
                        Some(projected)
                    })
                    .collect(),
                buildings: observed.buildings,
                supply_crates: observed.supply_crates,
                shots: frame
                    .shots
                    .iter()
                    .filter(|shot| {
                        let unconfirmed_bombardment = shot.kind == CombatKind::IndirectFire
                            && shot.target.player_number() != player_number
                            && !known_endpoint(shot.destination);
                        // A confirmed hit must not disclose a concealed gun's origin.
                        // Its landing remains available through indirect_impacts.
                        let concealed_bombardment = shot.kind == CombatKind::IndirectFire
                            && shot.attacker.player_number() != player_number
                            && !observed
                                .units
                                .iter()
                                .any(|unit| unit.unit_id() == shot.attacker.unit_id());
                        !unconfirmed_bombardment
                            && !concealed_bombardment
                            && (shot.attacker.player_number() == player_number
                                || shot.target.player_number() == player_number
                                || (known_endpoint(shot.origin)
                                    && known_endpoint(shot.destination)))
                    })
                    .cloned()
                    .collect(),
                duration_ms: frame.duration_ms,
                units: observed.units,
                visible_tiles: visible.iter().copied().collect(),
            };
            (projected, facing_only)
        })
        .zip(&resolution.frames);
    let mut frames = Vec::<(&TurnFrame, TurnFrame)>::with_capacity(resolution.frames.len());
    let mut hidden_duration_ms = 0;
    for ((mut projected, facing_only), source) in projected_frames {
        // A hidden facing change must not add an observable timing boundary.
        // Keep the source paired with retained frames for fog departures below.
        let hidden_facing_change = facing_only
            && frames.last().is_some_and(|(_, before)| {
                before.units == projected.units && quiet_on_same_board(before, &projected)
            });
        if hidden_facing_change {
            hidden_duration_ms += projected.duration_ms;
        } else {
            projected.duration_ms += std::mem::take(&mut hidden_duration_ms);
            frames.push((source, projected));
        }
    }
    let departures: Vec<Vec<UnitDeparture>> = frames
        .iter()
        .zip(frames.iter().skip(1))
        .map(|((_, before), (after, next))| {
            // An exit is disclosed only from a current sighting and one adjacent
            // movement edge. Losing an observer, boarding, and death are not exits.
            before
                .units
                .iter()
                .filter_map(|unit| {
                    if unit.player_number() == player_number
                        || !unit.is_alive()
                        || next
                            .units
                            .iter()
                            .any(|seen| seen.unit_id() == unit.unit_id())
                    {
                        return None;
                    }
                    let target = after
                        .units
                        .iter()
                        .find(|target| target.unit_id() == unit.unit_id() && target.is_alive())?;
                    let origin = unit.board_position()?;
                    let destination = target.board_position()?;
                    if (origin.x() - destination.x()).abs() + (origin.y() - destination.y()).abs()
                        != 1
                    {
                        return None;
                    }
                    Some(UnitDeparture {
                        unit_id: unit.unit_id(),
                        direction: Direction::between(origin, destination)?,
                    })
                })
                .collect()
        })
        .collect();
    for ((_, frame), exits) in frames.iter_mut().zip(departures) {
        frame.departures = exits;
    }
    frames.into_iter().map(|(_, frame)| frame).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::combat::{CombatFacing, CombatHealth, Shot};
    use crate::map_definition::MapDefinition;
    use crate::scenario::{ResourceKind, UnitId};
    use crate::supplies::CargoStock;
    use crate::test_support::{FixtureValue, TestResult};
    use crate::turns::{MovementCollision, TurnEvent, TurnEventKind};
    use crate::unit_loss;

    fn scenario(kind: UnitKind, sketch: &str) -> TestResult<Scenario> {
        Ok({
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            scenario.map = Map::from_ascii(sketch).fixture()?;
            scenario.units.retain(|unit| {
                unit.player_number() == PlayerNumber::Player1 && unit.kind() == kind
            });
            scenario.units.truncate(1);
            scenario.units[0].move_to(Coordinate::new(0, 0));
            scenario
        })
    }

    fn recorded_frame(board: &Scenario) -> TurnFrame {
        TurnFrame {
            losses: Vec::new(),
            sabotages: Vec::new(),
            departures: Vec::new(),
            collisions: Vec::new(),
            indirect_impacts: Vec::new(),
            shots: Vec::new(),
            buildings: board.buildings.clone(),
            supply_crates: board.supply_crates.clone(),
            units: board.units.clone(),
            visible_tiles: Vec::new(),
            duration_ms: 180,
        }
    }

    #[test]
    fn city_spots_approaching_infantry_only_when_adjacent() -> TestResult<()> {
        let owner = PlayerNumber::Player2;
        let mut board = scenario(UnitKind::Infantry, "...")?;
        board.buildings = vec![Building::new(
            BuildingKind::City,
            Coordinate::new(2, 0),
            Some(owner),
        )];
        let observed =
            |board: &Scenario| observed_scenario(board, owner, &visible_tiles(board, owner));
        assert!(observed(&board).units.is_empty());
        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(1, 0));
        assert_eq!(observed(&board).units.len(), 1);
        Ok(())
    }

    #[test]
    fn surviving_hill_city_sees_two_tiles_for_its_owner() -> TestResult<()> {
        let player = PlayerNumber::Player1;
        let position = Coordinate::new(2, 2);
        let mut board = scenario(UnitKind::Infantry, "......\n..^...\n..%#..")?;
        board.units.clear();
        let mut city = Building::new(BuildingKind::City, position, Some(player));
        city.take_structural_hit();
        board.buildings = vec![city];
        let sight = visible_tiles(&board, player);
        assert!(sight.contains(&Coordinate::new(4, 2)));
        assert!(!sight.contains(&Coordinate::new(5, 2)));
        assert!(!sight.contains(&Coordinate::new(2, 0)));
        assert!(visible_tiles(&board, player.opponent()).is_empty());
        Ok(())
    }

    #[test]
    fn surviving_factories_and_refineries_see_only_their_own_square() -> TestResult<()> {
        let owner = PlayerNumber::Player1;
        let hill = Coordinate::new(1, 1);
        let mut board = scenario(UnitKind::Infantry, "...\n.%.\n...")?;
        board.units.clear();
        for kind in [BuildingKind::Factory, BuildingKind::Refinery] {
            let mut building = Building::new(kind, hill, Some(owner));
            building.take_structural_hit();
            board.buildings = vec![building];
            assert_eq!(visible_tiles(&board, owner), BTreeSet::from([hill]));
            assert!(visible_tiles(&board, owner.opponent()).is_empty());

            board.buildings.first_mut().fixture()?.sabotage();
            assert!(visible_tiles(&board, owner).is_empty());
        }
        Ok(())
    }

    #[test]
    fn destroyed_city_loses_sight_but_its_owner_sees_the_ruins() -> TestResult<()> {
        let player = PlayerNumber::Player1;
        let city = Coordinate::new(5, 0);
        let mut board = scenario(UnitKind::Infantry, ".........")?;
        board.buildings = vec![Building::new(BuildingKind::City, city, Some(player))];
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == player.opponent())
            .fixture()?;
        enemy.move_to(Coordinate::new(6, 0));
        board.units.push(enemy);

        let mut observation = PlayerObservation::new(&board, player);
        let before = recorded_frame(&board);
        board.buildings.first_mut().fixture()?.sabotage();
        let resolution = TurnResolution {
            turn_number: 1,
            reports: Vec::new(),
            events: Vec::new(),
            frames: vec![before, recorded_frame(&board)],
        };
        observation.resolve(&board, player, &resolution);
        let frames = &observation.last_resolution.as_ref().fixture()?.frames;
        let first = frames.first().fixture()?;
        assert!(first.visible_tiles.contains(&city));
        assert_eq!(first.units.len(), 2);
        let last = frames.last().fixture()?;
        assert!(!last.visible_tiles.contains(&city));
        assert_eq!(last.units.len(), 1);
        assert!(last.buildings.first().fixture()?.is_destroyed());

        let visible = visible_tiles(&board, player);
        let mut snapshot = observed_scenario(&board, player, &visible);
        observation.apply_building_memory(&mut snapshot.buildings, player, &visible);
        assert_eq!(snapshot.units.len(), 1);
        assert!(snapshot.buildings.first().fixture()?.is_destroyed());
        Ok(())
    }

    #[test]
    fn movement_collisions_require_both_projected_units() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, ".#...")?;
        let ally = board.units.first().fixture()?.unit_id();
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player2)
            .fixture()?;
        enemy.move_to(Coordinate::new(1, 0));
        let collision = MovementCollision::between(ally, enemy.unit_id());
        board.units.push(enemy);
        let mut hidden = recorded_frame(&board);
        hidden.collisions.push(collision);
        board.units.get_mut(1).fixture()?.reveal_position();
        let mut revealed = recorded_frame(&board);
        revealed.collisions.push(collision);
        let resolution = TurnResolution {
            turn_number: 1,
            reports: Vec::new(),
            events: Vec::new(),
            frames: vec![hidden, revealed],
        };
        let frames = observed_frames(&board, PlayerNumber::Player1, &resolution);
        assert!(frames.first().fixture()?.collisions.is_empty());
        assert_eq!(frames.get(1).fixture()?.collisions, vec![collision]);
        Ok(())
    }

    #[test]
    fn building_destruction_is_discovered_and_remembered_without_leaking_hidden_frames()
    -> TestResult<()> {
        for kind in [
            BuildingKind::Supply,
            BuildingKind::Fuel,
            BuildingKind::Fortress,
            BuildingKind::City,
            BuildingKind::Factory,
            BuildingKind::Refinery,
        ] {
            check_building_destruction_memory(kind)?;
        }
        Ok(())
    }

    fn check_building_destruction_memory(kind: BuildingKind) -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, "............")?;
        let position = Coordinate::new(7, 0);
        let owner = kind.requires_owner().then_some(PlayerNumber::Player2);
        board.buildings = vec![Building::new(kind, position, owner)];
        let mut observation = PlayerObservation::new(&board, PlayerNumber::Player1);
        board.buildings.first_mut().fixture()?.sabotage();
        let resolution = |board: &Scenario| TurnResolution {
            turn_number: 1,
            reports: Vec::new(),
            events: Vec::new(),
            frames: vec![TurnFrame {
                losses: Vec::new(),
                sabotages: vec![position],
                departures: Vec::new(),
                collisions: Vec::new(),
                indirect_impacts: Vec::new(),
                shots: Vec::new(),
                buildings: board.buildings.clone(),
                supply_crates: Vec::new(),
                units: board.units.clone(),
                visible_tiles: Vec::new(),
                duration_ms: 180,
            }],
        };
        observation.resolve(&board, PlayerNumber::Player1, &resolution(&board));
        let frame = observation
            .last_resolution
            .as_ref()
            .fixture()?
            .frames
            .first()
            .fixture()?;
        assert!(frame.sabotages.is_empty());
        assert!(!frame.buildings.first().fixture()?.is_destroyed());
        assert_eq!(frame.buildings.first().fixture()?.owner, owner);
        board.units.first_mut().fixture()?.move_to(position);
        observation.resolve(&board, PlayerNumber::Player1, &resolution(&board));
        let frame = observation
            .last_resolution
            .as_ref()
            .fixture()?
            .frames
            .first()
            .fixture()?;
        assert_eq!(frame.sabotages, vec![position]);
        assert!(frame.buildings.first().fixture()?.is_destroyed());
        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(0, 0));
        observation.resolve(&board, PlayerNumber::Player1, &resolution(&board));
        let frame = observation
            .last_resolution
            .as_ref()
            .fixture()?
            .frames
            .first()
            .fixture()?;
        assert!(frame.sabotages.is_empty());
        assert!(frame.buildings.first().fixture()?.is_destroyed());
        assert!(!frame.buildings.first().fixture()?.stock_visible);
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        let mut snapshot = observed_scenario(&board, PlayerNumber::Player1, &visible);
        observation.apply_building_memory(&mut snapshot.buildings, PlayerNumber::Player1, &visible);
        assert!(snapshot.buildings.first().fixture()?.is_destroyed());
        assert_eq!(snapshot.buildings.first().fixture()?.owner, owner);
        Ok(())
    }

    #[test]
    fn freight_memory_refreshes_only_in_sight_for_each_player() -> TestResult<()> {
        for kind in [ResourceKind::Supply, ResourceKind::Fuel] {
            let mut board = scenario(UnitKind::Truck, "........")?;
            let origin = Coordinate::new(0, 0);
            let unseen = Coordinate::new(7, 0);
            let freight = GroundSupplyCrate {
                position: origin,
                stock: CargoStock::new(kind, 200),
            };
            board.supply_crates = vec![
                freight.clone(),
                GroundSupplyCrate {
                    position: unseen,
                    stock: CargoStock::new(kind, 100),
                },
            ];
            let mut observation = PlayerObservation::new(&board, PlayerNumber::Player1);
            let enemy = PlayerObservation::new(&board, PlayerNumber::Player2);
            assert_eq!(observation.supply_crates, vec![freight.clone()]);
            assert!(enemy.supply_crates.is_empty());
            let frame = |board: &Scenario| TurnFrame {
                losses: Vec::new(),
                sabotages: Vec::new(),
                departures: Vec::new(),
                collisions: Vec::new(),
                units: board.units.clone(),
                buildings: board.buildings.clone(),
                supply_crates: board.supply_crates.clone(),
                visible_tiles: Vec::new(),
                shots: Vec::new(),
                indirect_impacts: Vec::new(),
                duration_ms: 180,
            };
            let resolve = |observation: &mut PlayerObservation, board: &Scenario, frames| {
                observation.resolve(
                    board,
                    PlayerNumber::Player1,
                    &TurnResolution {
                        turn_number: 1,
                        events: Vec::new(),
                        reports: Vec::new(),
                        frames,
                    },
                );
            };
            let opening = frame(&board);
            board
                .units
                .first_mut()
                .fixture()?
                .move_to(Coordinate::new(4, 0));
            // Hidden consumption preserves the old amount throughout playback.
            board.supply_crates.first_mut().fixture()?.stock.current = 50;
            resolve(&mut observation, &board, vec![opening, frame(&board)]);
            assert_eq!(observation.supply_crates, vec![freight.clone()]);
            assert!(
                observation
                    .last_resolution
                    .as_ref()
                    .fixture()?
                    .frames
                    .iter()
                    .all(|frame| frame.supply_crates == vec![freight.clone()])
            );
            // A later hidden pickup must not erase the remembered freight.
            board.supply_crates.clear();
            resolve(&mut observation, &board, vec![frame(&board)]);
            assert_eq!(observation.supply_crates, vec![freight.clone()]);
            // Revisit: the opening still remembers it, then visible absence clears it.
            let opening = frame(&board);
            board.units.first_mut().fixture()?.move_to(origin);
            resolve(&mut observation, &board, vec![opening, frame(&board)]);
            assert!(observation.supply_crates.is_empty());
            let frames = &observation.last_resolution.as_ref().fixture()?.frames;
            assert_eq!(frames.first().fixture()?.supply_crates, vec![freight]);
            assert!(frames.last().fixture()?.supply_crates.is_empty());
            // A newly observed replacement carries its new kind and stock.
            board.supply_crates.push(GroundSupplyCrate {
                position: origin,
                stock: CargoStock::new(ResourceKind::Fuel, 40),
            });
            resolve(&mut observation, &board, vec![frame(&board)]);
            assert_eq!(observation.supply_crates, board.supply_crates);
        }
        Ok(())
    }

    #[test]
    fn hidden_casualties_stay_hidden_after_sight_or_firing_reveal() -> TestResult<()> {
        for firing_reveal in [false, true] {
            let mut board = scenario(UnitKind::Infantry, "........")?;
            let mut enemy = Scenario::combined_arms_fixture()
                .fixture()?
                .units
                .into_iter()
                .find(|unit| {
                    unit.player_number() == PlayerNumber::Player2
                        && unit.kind() == UnitKind::FieldGun
                })
                .fixture()?;
            enemy.move_to(Coordinate::new(6, 0));
            let enemy_id = enemy.unit_id();
            board.units.push(enemy);
            let frame = |board: &Scenario| TurnFrame {
                losses: Vec::new(),
                sabotages: Vec::new(),
                departures: Vec::new(),
                collisions: Vec::new(),
                indirect_impacts: Vec::new(),
                units: board.units.clone(),
                buildings: board.buildings.clone(),
                supply_crates: board.supply_crates.clone(),
                shots: vec![],
                visible_tiles: vec![],
                duration_ms: 180,
            };
            let mut frames = vec![frame(&board)];
            let casualty = board.units.get(1).fixture()?.clone();
            board.units.get_mut(1).fixture()?.set_supplies_for_test(0);
            board.units.get_mut(1).fixture()?.take_damage(16);
            let mut death_frame = frame(&board);
            death_frame.losses.push(unit_loss::UnitLoss::Exhaustion(
                unit_loss::ExhaustedUnitLoss { unit: casualty },
            ));
            frames.push(death_frame);
            if firing_reveal {
                board.units.get_mut(1).fixture()?.reveal_position();
            } else {
                board
                    .units
                    .first_mut()
                    .fixture()?
                    .move_to(Coordinate::new(3, 0));
            }
            frames.push(frame(&board));
            let resolution = TurnResolution {
                reports: Vec::new(),
                turn_number: 1,
                events: vec![],
                frames,
            };
            let projected = observed_resolution(
                &board,
                PlayerNumber::Player1,
                &visible_tiles(&board, PlayerNumber::Player1),
                &resolution,
            );
            assert!(
                projected
                    .frames
                    .iter()
                    .all(|frame| { !frame.units.iter().any(|unit| unit.unit_id() == enemy_id) })
            );
            assert!(
                projected
                    .frames
                    .get(2)
                    .fixture()?
                    .visible_tiles
                    .contains(&Coordinate::new(6, 0))
            );
            assert!(projected.frames.iter().all(|frame| frame.losses.is_empty()));
            // The owner still receives the casualty, including its death frame.
            let own_frames = observed_frames(&board, PlayerNumber::Player2, &resolution);
            assert_eq!(own_frames.get(1).fixture()?.losses.len(), 1);
            assert!(
                own_frames
                    .get(1)
                    .fixture()?
                    .units
                    .iter()
                    .any(|unit| { unit.unit_id() == enemy_id && unit.destroyed() })
            );
        }
        Ok(())
    }

    struct ResourceQuery {
        board: Scenario,
        resolution: TurnResolution,
    }

    #[juniper::graphql_object]
    impl ResourceQuery {
        fn scenario(&self) -> &Scenario {
            &self.board
        }

        fn resolution(&self) -> &TurnResolution {
            &self.resolution
        }
    }

    #[test]
    fn graphql_conceals_enemy_resources_in_snapshots_and_frames() -> TestResult<()> {
        let mut board = Scenario::combined_arms_fixture().fixture()?;
        board.map = Map::from_ascii(".....").fixture()?;
        let unit_count = board.units.len();
        board.buildings = vec![
            Building::new(
                BuildingKind::Refinery,
                Coordinate::new(1, 0),
                Some(PlayerNumber::Player1),
            ),
            Building::new(
                BuildingKind::Refinery,
                Coordinate::new(2, 0),
                Some(PlayerNumber::Player2),
            ),
        ];
        for unit in &mut board.units {
            if unit.kind() == UnitKind::Truck {
                unit.supply_cargo
                    .push(CargoStock::new(ResourceKind::Fuel, 64));
            }
        }
        for unit in &mut board.units {
            let x = if unit.player_number() == PlayerNumber::Player1 {
                1
            } else {
                2
            };
            unit.move_to(Coordinate::new(x, 0));
        }
        let resolution = TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            events: vec![],
            frames: vec![TurnFrame {
                losses: Vec::new(),
                sabotages: Vec::new(),
                departures: Vec::new(),
                collisions: Vec::new(),
                indirect_impacts: Vec::new(),
                buildings: board.buildings.clone(),
                supply_crates: board.supply_crates.clone(),
                shots: Vec::new(),
                duration_ms: 0,
                units: board.units.clone(),
                visible_tiles: vec![],
            }],
        };
        for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let visible = visible_tiles(&board, player_number);
            let query = ResourceQuery {
                board: observed_scenario(&board, player_number, &visible),
                resolution: observed_resolution(&board, player_number, &visible, &resolution),
            };
            let schema = juniper::RootNode::new(
                query,
                juniper::EmptyMutation::<()>::new(),
                juniper::EmptySubscription::<()>::new(),
            );
            let (data, errors) = juniper::execute_sync(
                "{ scenario { buildings { owner stock { current maximum } } units { playerNumber kind resources { hitPoints { current maximum } supplies { current maximum upkeepPerTurn movementPerTile } fuel { current maximum } supplyCargo { kind current maximum } } } } resolution { frames { buildings { owner stock { current maximum } } units { playerNumber kind resources { hitPoints { current } supplies { current } fuel { current } supplyCargo { kind current maximum } } } } } }",
                None,
                &schema,
                &juniper::Variables::new(),
                &(),
            )?;
            assert!(errors.is_empty());
            let json = serde_json::to_value(data)?;
            let own_player_number = match player_number {
                PlayerNumber::Player1 => "PLAYER1",
                PlayerNumber::Player2 => "PLAYER2",
            };
            for snapshot in [&json["scenario"], &json["resolution"]["frames"][0]] {
                let buildings = snapshot["buildings"].as_array().fixture()?;
                assert_eq!(buildings.len(), 2);
                for refinery in buildings {
                    if refinery["owner"] == own_player_number {
                        assert_eq!(refinery["stock"]["current"], 256);
                        assert_eq!(refinery["stock"]["maximum"], 4096);
                    } else {
                        assert!(refinery["stock"].is_null());
                    }
                }
                let units = snapshot["units"].as_array().fixture()?;
                assert_eq!(units.len(), unit_count);
                for unit in units {
                    let resources = &unit["resources"];
                    let own_unit = unit["playerNumber"] == own_player_number;
                    assert_eq!(resources.is_null(), !own_unit);
                    if own_unit {
                        assert!(resources["hitPoints"].is_object());
                        assert!(resources["supplies"].is_object());
                        let vehicle = unit["kind"] == "TANK" || unit["kind"] == "TRUCK";
                        assert_eq!(resources["fuel"].is_object(), vehicle);
                        assert_eq!(resources["fuel"].is_null(), !vehicle);
                        assert_eq!(resources["hitPoints"]["current"], 16);
                        let cargo = resources["supplyCargo"].as_array().fixture()?;
                        assert_eq!(cargo.len(), usize::from(unit["kind"] == "TRUCK"));
                        for stock in cargo {
                            assert_eq!(stock["kind"], "FUEL");
                            assert_eq!(stock["current"], 64);
                        }
                    }
                }
            }
        }
        assert!(board.units.iter().all(|unit| unit.resources().is_some()));
        Ok(())
    }

    #[test]
    fn passengers_do_not_grant_sight_or_reveal_enemy_cargo() -> TestResult<()> {
        let mut board = scenario(UnitKind::Truck, ".........")?;
        let truck = board.units[0].unit_id();
        let mut passenger = Scenario::combined_arms_fixture().fixture()?.units.remove(0);
        passenger.move_to(Coordinate::new(0, 0));
        passenger.board(truck);
        board.units.push(passenger);
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(!visible.contains(&Coordinate::new(4, 0)));
        assert_eq!(
            observed_scenario(&board, PlayerNumber::Player1, &visible)
                .units
                .len(),
            2
        );
        let enemy_visible = BTreeSet::from([Coordinate::new(0, 0)]);
        assert_eq!(
            observed_scenario(&board, PlayerNumber::Player2, &enemy_visible)
                .units
                .len(),
            1
        );

        Ok(())
    }

    #[test]
    fn ranges_and_hill_bonus_follow_each_kind() -> TestResult<()> {
        for (kind, range) in [
            (UnitKind::Infantry, 3),
            (UnitKind::FieldGun, 3),
            (UnitKind::Truck, 1),
            (UnitKind::Tank, 1),
        ] {
            for (sketch, bonus) in [("........", 0), ("%.......", 1), ("^.......", 2)] {
                let board = scenario(kind, sketch)?;
                let visible = visible_tiles(&board, PlayerNumber::Player1);
                assert!(visible.contains(&Coordinate::new(range + bonus, 0)));
                assert!(!visible.contains(&Coordinate::new(range + bonus + 1, 0)));
            }
        }

        Ok(())
    }

    #[test]
    fn sight_budget_forms_a_circle_for_every_kind_and_hill_bonus() -> TestResult<()> {
        let sketch = ["............."; 13].join("\n");
        let origin = Coordinate::new(6, 6);
        for kind in [
            UnitKind::Infantry,
            UnitKind::FieldGun,
            UnitKind::Truck,
            UnitKind::Tank,
        ] {
            for bonus in [0, 1, 2] {
                let mut board = scenario(kind, &sketch)?;
                board.units[0].move_to(origin);
                if bonus > 0 {
                    board.map = Map::new(
                        13,
                        13,
                        Terrain::Plain,
                        std::collections::BTreeMap::from([(
                            origin,
                            if bonus == 2 {
                                Terrain::Mountains
                            } else {
                                Terrain::Hills
                            },
                        )]),
                    )
                    .fixture()?;
                }
                let range = sight_range(kind) + bonus;
                let visible = visible_tiles(&board, PlayerNumber::Player1);
                for y in 0..13 {
                    for x in 0..13 {
                        let dx = x - origin.x();
                        let dy = y - origin.y();
                        assert_eq!(
                            visible.contains(&Coordinate::new(x as u16, y as u16)),
                            dx * dx + dy * dy <= range * range,
                            "{kind:?}, bonus {bonus}, offset ({dx}, {dy})"
                        );
                    }
                }
            }
        }

        Ok(())
    }

    #[test]
    fn water_does_not_obstruct_sight() -> TestResult<()> {
        let map = Map::from_ascii(".:~.").fixture()?;
        assert!(clear_line(
            &map,
            Coordinate::new(0, 0),
            Coordinate::new(3, 0)
        ));
        assert!(clear_line(
            &map,
            Coordinate::new(3, 0),
            Coordinate::new(0, 0)
        ));
        Ok(())
    }

    #[test]
    fn mountains_block_ground_sight_and_grant_elevated_sight() -> TestResult<()> {
        let ground = scenario(UnitKind::Infantry, ".^.....")?;
        let visible = visible_tiles(&ground, PlayerNumber::Player1);
        assert!(visible.contains(&Coordinate::new(1, 0)));
        assert!(!visible.contains(&Coordinate::new(2, 0)));
        for sketch in ["^%.....", "^^.....", "^#....."] {
            let board = scenario(UnitKind::Infantry, sketch)?;
            let visible = visible_tiles(&board, PlayerNumber::Player1);
            assert!(visible.contains(&Coordinate::new(5, 0)));
            assert!(!visible.contains(&Coordinate::new(6, 0)));
        }
        Ok(())
    }

    #[test]
    fn mountains_block_hill_sight_for_every_kind() -> TestResult<()> {
        for kind in [
            UnitKind::Infantry,
            UnitKind::FieldGun,
            UnitKind::Truck,
            UnitKind::Tank,
        ] {
            for sketch in ["%^...", "%\n^\n.\n.\n."] {
                let board = scenario(kind, sketch)?;
                let visible = visible_tiles(&board, PlayerNumber::Player1);
                let mountain = if sketch.contains('\n') {
                    Coordinate::new(0, 1)
                } else {
                    Coordinate::new(1, 0)
                };
                let beyond = Coordinate::new((mountain.x() * 2) as u16, (mountain.y() * 2) as u16);
                assert!(visible.contains(&mountain));
                assert!(!visible.contains(&beyond));
            }
        }
        let diagonal = scenario(UnitKind::Infantry, "%...\n.^..\n....\n....")?;
        let visible = visible_tiles(&diagonal, PlayerNumber::Player1);
        assert!(visible.contains(&Coordinate::new(1, 1)));
        assert!(!visible.contains(&Coordinate::new(2, 2)));
        // A mountain touching only the ray's corner does not block sight.
        let corner = scenario(UnitKind::Infantry, "%^.\n...\n...")?;
        assert!(visible_tiles(&corner, PlayerNumber::Player1).contains(&Coordinate::new(2, 2)));
        Ok(())
    }

    #[test]
    fn forests_cast_horizontal_vertical_and_diagonal_shadows() -> TestResult<()> {
        for sketch in [
            ".#...\n.....\n.....\n.....\n.....",
            ".....\n#....\n.....\n.....\n.....",
            ".....\n.#...\n.....\n.....\n.....",
        ] {
            let board = scenario(UnitKind::Infantry, sketch)?;
            let visible = visible_tiles(&board, PlayerNumber::Player1);
            let hidden = match sketch {
                sketch if sketch.starts_with(".#") => Coordinate::new(3, 0),
                sketch if sketch.contains("\n#") => Coordinate::new(0, 3),
                _ => Coordinate::new(2, 2),
            };
            assert!(!visible.contains(&hidden));
        }

        Ok(())
    }

    #[test]
    fn hill_observers_see_over_hills_and_forests_for_every_kind() -> TestResult<()> {
        for kind in [
            UnitKind::Infantry,
            UnitKind::FieldGun,
            UnitKind::Truck,
            UnitKind::Tank,
        ] {
            for terrain in [Terrain::Hills, Terrain::Forest] {
                let origin = Coordinate::new(0, 0);
                for blocker in [
                    Coordinate::new(1, 0),
                    Coordinate::new(0, 1),
                    Coordinate::new(1, 1),
                ] {
                    let mut board = scenario(kind, &["........"; 8].join("\n"))?;
                    board.map = Map::new(
                        8,
                        8,
                        Terrain::Plain,
                        std::collections::BTreeMap::from([(blocker, terrain)]),
                    )
                    .fixture()?;
                    let target =
                        Coordinate::new((blocker.x() * 2) as u16, (blocker.y() * 2) as u16);
                    assert!(!visible_tiles(&board, PlayerNumber::Player1).contains(&target));
                    board.map = Map::new(
                        8,
                        8,
                        Terrain::Plain,
                        std::collections::BTreeMap::from([
                            (origin, Terrain::Hills),
                            (blocker, terrain),
                        ]),
                    )
                    .fixture()?;
                    let visible = visible_tiles(&board, PlayerNumber::Player1);
                    assert!(clear_line(&board.map, origin, target));
                    let range = (sight_range(kind) + 1) as u16;
                    let within_sight = target.x() * target.x() + target.y() * target.y()
                        <= i32::from(range) * i32::from(range);
                    assert_eq!(
                        visible.contains(&target),
                        within_sight,
                        "{kind:?}, {terrain:?}, {target:?}"
                    );
                    assert!(visible.contains(&Coordinate::new(range, 0)));
                    assert!(!visible.contains(&Coordinate::new(range + 1, 0)));
                }
            }
        }

        Ok(())
    }

    #[test]
    fn hill_observers_reveal_enemies_beyond_forests_but_not_inside_them() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, "%#%#...")?;
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player2)
            .fixture()?;
        enemy.move_to(Coordinate::new(4, 0));
        board.units.push(enemy);
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(visible.contains(&Coordinate::new(4, 0)));
        assert_eq!(
            observed_scenario(&board, PlayerNumber::Player1, &visible)
                .units
                .len(),
            2
        );
        board.units[1].move_to(Coordinate::new(3, 0));
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(!visible.contains(&Coordinate::new(3, 0)));
        assert_eq!(
            observed_scenario(&board, PlayerNumber::Player1, &visible)
                .units
                .len(),
            1
        );

        Ok(())
    }

    #[test]
    fn corner_touching_terrain_leaves_open_diagonals_visible() -> TestResult<()> {
        let origin = Coordinate::new(3, 3);
        for terrain in [Terrain::Forest, Terrain::Hills] {
            for dx in [-1, 1] {
                for dy in [-1, 1] {
                    let horizontal = Coordinate::new((3 + dx) as u16, 3);
                    let vertical = Coordinate::new(3, (3 + dy) as u16);
                    for blockers in [vec![horizontal], vec![vertical], vec![horizontal, vertical]] {
                        let mut board = scenario(UnitKind::Infantry, &["......."; 7].join("\n"))?;
                        board.units[0].move_to(origin);
                        board.map = Map::new(
                            7,
                            7,
                            Terrain::Plain,
                            blockers
                                .into_iter()
                                .map(|position| (position, terrain))
                                .collect(),
                        )
                        .fixture()?;
                        let visible = visible_tiles(&board, PlayerNumber::Player1);
                        for distance in [1, 2] {
                            let target = Coordinate::new(
                                (3 + distance * dx) as u16,
                                (3 + distance * dy) as u16,
                            );
                            assert!(visible.contains(&target), "{terrain:?}, {target:?}");
                            assert!(clear_line(&board.map, target, origin));
                        }
                    }
                }
            }
        }

        Ok(())
    }

    #[test]
    fn terrain_crossed_by_the_sight_line_still_blocks() -> TestResult<()> {
        for terrain in [Terrain::Forest, Terrain::Hills] {
            let map = Map::new(
                5,
                5,
                Terrain::Plain,
                std::collections::BTreeMap::from([(Coordinate::new(1, 1), terrain)]),
            )
            .fixture()?;
            let origin = Coordinate::new(0, 0);
            // Check diagonal and oblique lines that actually enter the blocker.
            for target in [
                Coordinate::new(2, 2),
                Coordinate::new(3, 2),
                Coordinate::new(2, 3),
            ] {
                assert!(!clear_line(&map, origin, target));
                assert!(!clear_line(&map, target, origin));
            }
        }

        Ok(())
    }

    #[test]
    fn hills_are_visible_and_cast_shadows_in_both_directions() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, ".%...")?;
        assert_eq!(
            visible_tiles(&board, PlayerNumber::Player1),
            BTreeSet::from([Coordinate::new(0, 0), Coordinate::new(1, 0)])
        );
        board.units[0].move_to(Coordinate::new(4, 0));
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(visible.contains(&Coordinate::new(1, 0)));
        assert!(!visible.contains(&Coordinate::new(0, 0)));
        board.units[0].move_to(Coordinate::new(1, 0));
        assert!(visible_tiles(&board, PlayerNumber::Player1).contains(&Coordinate::new(4, 0)));

        Ok(())
    }

    #[test]
    fn forest_contents_are_hidden_even_when_occupied_by_an_ally() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, ".#...")?;
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player2)
            .fixture()?;
        enemy.move_to(Coordinate::new(1, 0));
        board.units.push(enemy);
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(!visible.contains(&Coordinate::new(1, 0)));
        assert!(!visible.contains(&Coordinate::new(2, 0)));
        assert_eq!(
            observed_scenario(&board, PlayerNumber::Player1, &visible)
                .units
                .len(),
            1
        );
        board.units[0].move_to(Coordinate::new(1, 0));
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(visible.contains(&Coordinate::new(1, 0)));
        assert!(visible.contains(&Coordinate::new(2, 0)));
        assert_eq!(
            observed_scenario(&board, PlayerNumber::Player1, &visible)
                .units
                .len(),
            1
        );

        Ok(())
    }

    #[test]
    fn allies_share_sight_around_blocking_terrain() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, ".....\n.%...\n.....\n.....\n.....")?;
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(!visible.contains(&Coordinate::new(2, 2)));
        let mut ally = board.units[0].clone();
        ally.move_to(Coordinate::new(4, 4));
        board.units.push(ally);
        assert!(visible_tiles(&board, PlayerNumber::Player1).contains(&Coordinate::new(2, 2)));

        Ok(())
    }

    #[test]
    fn hidden_facing_changes_preserve_arrival_times_and_fog_departures() -> TestResult<()> {
        let board = MapDefinition::parse(
            r#"{
                "width": 7, "height": 2, "theme": "GreenForest",
                "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 1, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "East"},
                    {"id": 3, "position": {"x": 6, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"},
                    {"id": 4, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 5, "position": {"x": 1, "y": 1}, "playerNumber": "Player2", "kind": "Truck"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let visible_enemy = UnitId::parse("2").fixture()?;
        let hidden_enemy = UnitId::parse("3").fixture()?;
        let collision = MovementCollision::between(
            UnitId::parse("4").fixture()?,
            UnitId::parse("5").fixture()?,
        );
        let mut frame = recorded_frame(&board);
        frame.duration_ms = 0;
        let mut recorded = vec![frame.clone()];
        for (id, direction, duration_ms) in [
            (hidden_enemy, Direction::North, 80),
            (visible_enemy, Direction::East, 100),
            (hidden_enemy, Direction::West, 110),
            (hidden_enemy, Direction::South, 130),
        ] {
            frame.duration_ms = duration_ms;
            frame
                .units
                .iter_mut()
                .find(|unit| unit.unit_id() == id)
                .fixture()?
                .combat_facing = Some(CombatFacing::AttackMove(direction.into()));
            let mut boundary = frame.clone();
            if id == visible_enemy {
                boundary.collisions.push(collision);
            }
            recorded.push(boundary);
        }
        frame.duration_ms = 140;
        frame
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == visible_enemy)
            .fixture()?
            .move_to(Coordinate::new(2, 0));
        recorded.push(frame);
        let frames = observed_frames(
            &board,
            PlayerNumber::Player1,
            &TurnResolution {
                reports: Vec::new(),
                events: Vec::new(),
                turn_number: 1,
                frames: recorded,
            },
        );
        assert_eq!(
            frames
                .iter()
                .map(|frame| frame.duration_ms)
                .collect::<Vec<_>>(),
            [0, 180, 380]
        );
        let visible_turn = frames.get(1).fixture()?;
        assert_eq!(visible_turn.collisions, [collision]);
        assert_eq!(
            visible_turn
                .units
                .iter()
                .find(|unit| unit.unit_id() == visible_enemy)
                .and_then(Unit::combat_facing),
            Some(CombatFacing::AttackMove(Direction::East.into()))
        );
        assert_eq!(visible_turn.departures.len(), 1);
        let exit = visible_turn.departures.first().fixture()?;
        assert_eq!(exit.unit_id, visible_enemy);
        assert_eq!(exit.direction, Direction::East);
        assert!(frames.iter().all(|frame| {
            frame
                .units
                .iter()
                .all(|unit| unit.unit_id() != hidden_enemy)
        }));
        Ok(())
    }

    #[test]
    fn hidden_facing_changes_do_not_end_the_volley_sight_window() -> TestResult<()> {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 7, "height": 1, "theme": "GreenForest",
                "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 2, "position": {"x": 1, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"},
                    {"id": 3, "position": {"x": 6, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let mut opening = recorded_frame(&board);
        opening.duration_ms = 0;
        let attacker = board.units.get(1).fixture()?.clone();
        let observer = board.units.first_mut().fixture()?;
        let target = observer.clone();
        observer.take_damage(16);
        let observer_health_after = observer.hit_points();
        let mut volley = recorded_frame(&board);
        volley.duration_ms = 450;
        volley.shots.push(Shot {
            kind: CombatKind::Ambush,
            origin: attacker.board_position().fixture()?,
            destination: target.board_position().fixture()?,
            damage: 16,
            flank_bonus: false,
            ambush_bonus: Default::default(),
            attacker_health: CombatHealth {
                before: attacker.hit_points(),
                after: attacker.hit_points(),
            },
            target_health: CombatHealth {
                before: target.hit_points(),
                after: observer_health_after,
            },
            attacker,
            target,
        });
        let mut clear = recorded_frame(&board);
        clear.duration_ms = 600;
        board.units.get_mut(2).fixture()?.combat_facing =
            Some(CombatFacing::AttackMove(Direction::West.into()));
        let mut turn = recorded_frame(&board);
        turn.duration_ms = 80;
        board
            .units
            .get_mut(2)
            .fixture()?
            .move_to(Coordinate::new(5, 0));
        let frames = observed_frames(
            &board,
            PlayerNumber::Player1,
            &TurnResolution {
                reports: Vec::new(),
                events: Vec::new(),
                turn_number: 1,
                frames: vec![opening, volley, clear, turn, recorded_frame(&board)],
            },
        );
        assert_eq!(
            frames
                .iter()
                .map(|frame| frame.duration_ms)
                .collect::<Vec<_>>(),
            [0, 450, 600, 260]
        );
        assert_eq!(
            frames.first().fixture()?.visible_tiles,
            frames.get(2).fixture()?.visible_tiles
        );
        assert!(frames.last().fixture()?.visible_tiles.is_empty());
        Ok(())
    }

    #[test]
    fn departing_enemies_expose_only_the_exit_from_the_last_visible_square() -> TestResult<()> {
        let mut board = scenario(UnitKind::Truck, ".......")?;
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| {
                unit.player_number() == PlayerNumber::Player2 && unit.kind() == UnitKind::Infantry
            })
            .fixture()?;
        enemy.move_to(Coordinate::new(1, 0));
        let enemy_id = enemy.unit_id();
        board.units.push(enemy);
        let frame = |board: &Scenario| TurnFrame {
            losses: Vec::new(),
            sabotages: Vec::new(),
            departures: Vec::new(),
            collisions: Vec::new(),
            indirect_impacts: Vec::new(),
            shots: Vec::new(),
            buildings: board.buildings.clone(),
            supply_crates: Vec::new(),
            units: board.units.clone(),
            visible_tiles: Vec::new(),
            duration_ms: 180,
        };
        let opening = frame(&board);
        let mut frames = vec![opening.clone()];
        for x in [2, 3, 4] {
            board
                .units
                .get_mut(1)
                .fixture()?
                .move_to(Coordinate::new(x, 0));
            frames.push(frame(&board));
        }
        let project = |board: &Scenario, frames| {
            observed_resolution(
                board,
                PlayerNumber::Player1,
                &visible_tiles(board, PlayerNumber::Player1),
                &TurnResolution {
                    reports: Vec::new(),
                    events: Vec::new(),
                    turn_number: 1,
                    frames,
                },
            )
        };
        let projected = project(&board, frames);
        let exits = &projected.frames.first().fixture()?.departures;
        assert_eq!(exits.len(), 1);
        assert_eq!(exits.first().fixture()?.unit_id, enemy_id);
        assert_eq!(exits.first().fixture()?.direction, Direction::East);
        assert!(projected.frames.iter().skip(1).all(|frame| {
            frame.departures.is_empty() && frame.units.iter().all(|unit| unit.unit_id() != enemy_id)
        }));
        // A stationary enemy disappears because our observer moves: no departure.
        board.units = opening.units.clone();
        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(1, 0));
        board
            .units
            .get_mut(1)
            .fixture()?
            .move_to(Coordinate::new(2, 0));
        let before = frame(&board);
        board
            .units
            .first_mut()
            .fixture()?
            .move_to(Coordinate::new(0, 0));
        let lost_sight = project(&board, vec![before, frame(&board)]);
        assert!(
            lost_sight
                .frames
                .iter()
                .all(|frame| frame.departures.is_empty())
        );
        // A hidden casualty or loading transition must not become a movement exit.
        for destroyed in [false, true] {
            board.units = opening.units.clone();
            if destroyed {
                board.units.get_mut(1).fixture()?.take_damage(16);
                board
                    .units
                    .get_mut(1)
                    .fixture()?
                    .move_to(Coordinate::new(2, 0));
            } else {
                let carrier = board.units.first().fixture()?.unit_id();
                board.units.get_mut(1).fixture()?.board(carrier);
            }
            let projected = project(&board, vec![opening.clone(), frame(&board)]);
            assert!(
                projected
                    .frames
                    .iter()
                    .all(|frame| frame.departures.is_empty())
            );
        }
        Ok(())
    }

    #[test]
    fn timeline_replays_transient_sightings_without_hidden_positions() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, "........")?;
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player2)
            .fixture()?;
        enemy.move_to(Coordinate::new(5, 0));
        let enemy_id = enemy.unit_id();
        board.units.push(enemy);
        let mut frames = Vec::new();
        for x in [5, 4, 3, 4, 5] {
            board
                .units
                .get_mut(1)
                .fixture()?
                .move_to(Coordinate::new(x, 0));
            frames.push(recorded_frame(&board));
        }
        let resolution = TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            frames,
            events: vec![TurnEvent {
                rotation_direction: None,
                initial_direction: None,
                initial_sprite_facing: crate::scenario::SpriteFacing::Right,
                initial_carrier: None,
                carrier_id: None,
                kind: TurnEventKind::Move,
                unit_id: enemy_id,
                path: [5, 4, 3, 4, 5].map(|x| Coordinate::new(x, 0)).to_vec(),
            }],
        };
        let projected = observed_resolution(
            &board,
            PlayerNumber::Player1,
            &visible_tiles(&board, PlayerNumber::Player1),
            &resolution,
        );
        assert!(projected.events.is_empty());
        let sightings: Vec<_> = projected
            .frames
            .iter()
            .map(|frame| {
                frame
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == enemy_id)
                    .and_then(Unit::board_position)
            })
            .collect();
        assert_eq!(
            sightings,
            vec![None, None, Some(Coordinate::new(3, 0)), None, None]
        );

        Ok(())
    }

    #[test]
    fn summary_does_not_reveal_enemies_hidden_only_mid_turn() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, ".......")?;
        board.units[0].move_to(Coordinate::new(3, 0));
        let own_id = board.units[0].unit_id();
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player2)
            .fixture()?;
        enemy.move_to(Coordinate::new(0, 0));
        let enemy_id = enemy.unit_id();
        board.units.push(enemy);
        let mut frames = Vec::new();
        for x in [3, 4, 3] {
            board
                .units
                .first_mut()
                .fixture()?
                .move_to(Coordinate::new(x, 0));
            frames.push(recorded_frame(&board));
        }
        let event = |unit_id, kind, path| TurnEvent {
            unit_id,
            kind,
            path,
            initial_direction: None,
            initial_sprite_facing: crate::scenario::SpriteFacing::Right,
            rotation_direction: None,
            initial_carrier: None,
            carrier_id: None,
        };
        let resolution = TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            frames,
            events: vec![
                event(
                    own_id,
                    TurnEventKind::Move,
                    [3, 4, 3].map(|x| Coordinate::new(x, 0)).to_vec(),
                ),
                event(enemy_id, TurnEventKind::Hold, vec![Coordinate::new(0, 0)]),
            ],
        };
        let projected = observed_resolution(
            &board,
            PlayerNumber::Player1,
            &visible_tiles(&board, PlayerNumber::Player1),
            &resolution,
        );
        assert!(
            projected.frames[0]
                .units
                .iter()
                .any(|unit| unit.unit_id() == enemy_id)
        );
        assert!(
            !projected.frames[1]
                .units
                .iter()
                .any(|unit| unit.unit_id() == enemy_id)
        );
        assert!(
            projected.frames[2]
                .units
                .iter()
                .any(|unit| unit.unit_id() == enemy_id)
        );
        assert!(
            !projected
                .events
                .iter()
                .any(|event| event.unit_id == enemy_id)
        );

        Ok(())
    }

    #[test]
    fn resolution_omits_enemy_paths_that_cross_fog() -> TestResult<()> {
        let mut board = scenario(UnitKind::Infantry, ".......")?;
        let mut enemy = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player2)
            .fixture()?;
        enemy.move_to(Coordinate::new(2, 0));
        let enemy_id = enemy.unit_id();
        board.units.push(enemy);
        let mut frames = Vec::new();
        for x in [4, 3, 2] {
            board
                .units
                .get_mut(1)
                .fixture()?
                .move_to(Coordinate::new(x, 0));
            frames.push(recorded_frame(&board));
        }
        let resolution = TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            frames,
            events: vec![TurnEvent {
                rotation_direction: None,
                initial_direction: None,
                initial_sprite_facing: crate::scenario::SpriteFacing::Right,
                initial_carrier: None,
                carrier_id: None,
                kind: TurnEventKind::Move,
                unit_id: enemy_id,
                path: vec![
                    Coordinate::new(4, 0),
                    Coordinate::new(3, 0),
                    Coordinate::new(2, 0),
                ],
            }],
        };
        let visible = visible_tiles(&board, PlayerNumber::Player1);
        assert!(
            observed_resolution(&board, PlayerNumber::Player1, &visible, &resolution)
                .events
                .is_empty()
        );
        let mut observable = resolution;
        observable.events[0].path.remove(0);
        observable.frames.remove(0);
        assert_eq!(
            observed_resolution(&board, PlayerNumber::Player1, &visible, &observable)
                .events
                .len(),
            1
        );

        Ok(())
    }
}
