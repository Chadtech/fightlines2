//! Observed contacts, supply sources, and recent scouting from projected frames.
use super::{distance, facing};
use crate::{
    combat::{IndirectImpact, Shot},
    map::{Coordinate, Map, Terrain},
    player_number::PlayerNumber,
    scenario::{Direction, ResourceKind, Scenario, Unit, UnitId, UnitKind},
    supplies::{self, GroundFreightChange, GroundSupplyCrate, ResourceStock},
    turns::{TurnFrame, TurnResolution, Turns, UnitOrderInput},
};
use std::collections::{BTreeMap, BTreeSet};

const MAX_AGE: i32 = 8;
const SCOUTING_MEMORY_TURNS: i32 = 6;
const POSITION_MEMORY_TURNS: i32 = 3;

#[derive(Clone, Copy)]
pub(super) struct ContactPolicy {
    pub horizon: i32,
    pub weight: i64,
    pub preference: fn(&ContactOrderFacts) -> i64,
}

#[derive(Clone, Copy)]
struct Sighting {
    position: Coordinate,
    kind: UnitKind,
    turn: i32,
}

struct DepotSighting {
    stock: ResourceStock,
    damage: i32,
}

/// Evidence of our own guns' exposure from one turn of projected playback.
#[derive(Default)]
pub(super) struct GunReveals {
    turn: i32,
    firing_positions: BTreeSet<(UnitId, Coordinate)>,
    blocked_entries: BTreeSet<(UnitId, Coordinate)>,
}

impl GunReveals {
    pub(super) fn from_projection(player: PlayerNumber, projected: &TurnResolution) -> Self {
        let own_gun_position = |unit: &Unit| {
            if unit.player_number() != player || unit.kind() != UnitKind::FieldGun {
                return None;
            }
            Some((unit.unit_id(), unit.board_position()?))
        };
        let mut firing_positions = BTreeSet::new();
        let mut blocked_entries = BTreeSet::new();
        for frame in &projected.frames {
            let shooters = frame.shots.iter().filter_map(Shot::revealed_attacker);
            let building_hits = frame
                .indirect_impacts
                .iter()
                .filter_map(IndirectImpact::gun_revealed_by_building_hit);
            firing_positions.extend(shooters.chain(building_hits).filter_map(own_gun_position));

            // An approach marks the mover's failed step into the other
            // participant's settled square. Either or both steps can fail.
            let blocker = |id| {
                frame
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == id)
                    .and_then(own_gun_position)
            };
            for collision in &frame.collisions {
                if collision.first_approach.is_some() {
                    blocked_entries.extend(blocker(collision.second_unit_id));
                }
                if collision.second_approach.is_some() {
                    blocked_entries.extend(blocker(collision.first_unit_id));
                }
            }
        }
        Self {
            turn: projected.turn_number,
            firing_positions,
            blocked_entries,
        }
    }

    pub(super) fn active(&self, gun: &Unit, map: &Map, turn: i32) -> bool {
        let Some(tile) = gun.board_position() else {
            return false;
        };
        let position = (gun.unit_id(), tile);
        let forest_contact =
            self.blocked_entries.contains(&position) && map.tile_at(tile) == Some(Terrain::Forest);
        turn - self.turn == 1 && (forest_contact || self.firing_positions.contains(&position))
    }
}

#[derive(Default)]
pub(crate) struct EnemyMemory {
    sightings: BTreeMap<UnitId, Sighting>,
    depots: BTreeMap<Coordinate, DepotSighting>,
    supply_crates: BTreeMap<Coordinate, GroundSupplyCrate>,
    scouted: BTreeMap<Coordinate, i32>,
    own_positions: BTreeMap<(UnitId, Coordinate), i32>,
    pub(super) gun_reveals: GunReveals,
}

impl EnemyMemory {
    pub(crate) fn observe_resolved_turn(
        &mut self,
        player: PlayerNumber,
        turns: &Turns,
        projected: &TurnResolution,
    ) {
        self.gun_reveals = GunReveals::from_projection(player, projected);
        self.observe(player, projected.turn_number, &projected.frames);
        let Some(settled) = projected.frames.last() else {
            return;
        };
        // Visible ground stock after settlement supersedes our own handling.
        for change in turns.ground_freight_changes(projected.turn_number, player) {
            match change {
                GroundFreightChange::DroppedSupply(crate_)
                    if !settled.visible_tiles.contains(&crate_.position) =>
                {
                    self.supply_crates.remove(&crate_.position);
                    if crate_.stock.current > 0 {
                        self.supply_crates.insert(crate_.position, crate_.clone());
                    }
                }
                GroundFreightChange::PickedUp(position)
                    if !settled.visible_tiles.contains(position) =>
                {
                    self.supply_crates.remove(position);
                }
                GroundFreightChange::DroppedSupply(_) | GroundFreightChange::PickedUp(_) => {}
            }
        }
        // An eligible unit still short after settlement proves that any source
        // in its replenishment range ran dry or was already absent.
        for unit in settled.units.iter().filter(|unit| {
            unit.player_number() == player
                && unit.is_alive()
                && unit.supplies().current() + unit.supplies().upkeep_per_turn()
                    < unit.supplies().maximum()
        }) {
            if let Some(position) = unit.board_position() {
                self.supply_crates
                    .retain(|source, _| !supplies::adjacent(*source, position));
            }
        }
    }

    pub(crate) fn observe(&mut self, player: PlayerNumber, turn: i32, frames: &[TurnFrame]) {
        self.sightings
            .retain(|_, sighting| turn - sighting.turn < MAX_AGE);
        self.scouted
            .retain(|_, seen| turn - *seen < SCOUTING_MEMORY_TURNS);
        self.own_positions
            .retain(|_, held| turn - *held < POSITION_MEMORY_TURNS);
        // Only settled positions count as revisits. Passing through a tile is
        // still useful scouting and does not discourage stopping there later.
        if let Some(settled) = frames.last() {
            for unit in settled
                .units
                .iter()
                .filter(|unit| unit.player_number() == player && unit.kind() == UnitKind::Infantry)
            {
                if let Some(position) = unit.board_position() {
                    self.own_positions.insert((unit.unit_id(), position), turn);
                }
            }
        }
        let mut confirmed_losses = BTreeSet::new();
        for frame in frames {
            self.scouted
                .extend(frame.visible_tiles.iter().map(|tile| (*tile, turn)));
            self.supply_crates
                .retain(|position, _| !frame.visible_tiles.contains(position));
            self.supply_crates.extend(
                frame
                    .supply_crates
                    .iter()
                    .filter(|crate_| {
                        crate_.stock.kind == ResourceKind::Supply
                            && crate_.stock.current > 0
                            && frame.visible_tiles.contains(&crate_.position)
                    })
                    .map(|crate_| (crate_.position, crate_.clone())),
            );
            for depot in frame.buildings.iter().filter(|building| {
                building.stock_visible && building.kind.resource_kind().is_some()
            }) {
                self.depots.insert(
                    depot.position,
                    DepotSighting {
                        stock: depot.stock.clone(),
                        damage: depot.damage,
                    },
                );
            }
            for loss in &frame.losses {
                let id = loss.unit().unit_id();
                confirmed_losses.insert(id);
                self.sightings.remove(&id);
            }
            for enemy in frame
                .units
                .iter()
                .filter(|unit| unit.player_number() != player)
            {
                if !confirmed_losses.contains(&enemy.unit_id())
                    && let Some(position) = enemy.board_position()
                {
                    self.sightings.insert(
                        enemy.unit_id(),
                        Sighting {
                            position,
                            kind: enemy.kind(),
                            turn,
                        },
                    );
                }
            }
        }
    }

    /// Previously seen or dropped sources that lie outside current sight.
    /// Their existence and stock are uncertain until seen again.
    pub(super) fn remembered_supply_crates(
        &self,
        visible: &BTreeSet<Coordinate>,
    ) -> impl Iterator<Item = &GroundSupplyCrate> {
        self.supply_crates
            .values()
            .filter(|crate_| !visible.contains(&crate_.position))
    }

    pub(super) fn recently_scouted(&self, tile: Coordinate, turn: i32) -> bool {
        self.scouted
            .get(&tile)
            .is_some_and(|seen| (1..=SCOUTING_MEMORY_TURNS).contains(&(turn - seen)))
    }

    pub(super) fn recently_held(&self, id: UnitId, tile: Coordinate, turn: i32) -> bool {
        self.own_positions
            .get(&(id, tile))
            .is_some_and(|held| (1..=POSITION_MEMORY_TURNS).contains(&(turn - held)))
    }

    /// Mark last-seen empty depots on the forecast board. Current sightings
    /// take precedence, and other hidden depots keep their default stock.
    pub(super) fn apply_empty_depots(&self, observed: &mut Scenario) {
        for depot in observed
            .buildings
            .iter_mut()
            .filter(|depot| !depot.stock_visible && depot.kind.resource_kind().is_some())
        {
            if let Some(seen) = self.depots.get(&depot.position)
                && seen.stock.current == 0
            {
                depot.stock = seen.stock.clone();
                depot.stock_visible = true;
                depot.damage = seen.damage;
            }
        }
    }

    pub(super) fn contacts(
        &self,
        observed: &Scenario,
        turn: i32,
        policy: ContactPolicy,
    ) -> Vec<Contact> {
        let horizon = policy.horizon;
        self.sightings
            .iter()
            .filter_map(|(id, sighting)| {
                let age = turn - sighting.turn;
                if age < 1
                    || age > horizon
                    || sighting.kind == UnitKind::Truck
                    || observed.units.iter().any(|unit| unit.unit_id() == *id)
                {
                    return None;
                }
                Some(Contact {
                    position: sighting.position,
                    strength: policy.weight * i64::from(horizon + 1 - age) / i64::from(horizon),
                    age,
                    preference: policy.preference,
                })
            })
            .collect()
    }
}

#[derive(Clone, Copy)]
pub(super) struct Contact {
    pub position: Coordinate,
    strength: i64,
    age: i32,
    preference: fn(&ContactOrderFacts) -> i64,
}

impl Contact {
    pub fn near(contacts: &[Self], unit: &Unit, origin: Coordinate) -> Option<Self> {
        if unit.kind() == UnitKind::Truck {
            return None;
        }
        contacts
            .iter()
            .copied()
            .filter(|contact| distance(origin, contact.position) <= 6)
            .min_by_key(|contact| {
                (
                    distance(origin, contact.position),
                    -contact.strength,
                    contact.position,
                )
            })
    }

    pub fn watches(self, origin: Coordinate, direction: Direction) -> bool {
        (1..=4).contains(&distance(origin, self.position))
            && facing(origin, self.position) == direction
    }

    pub fn readiness(self, order: &UnitOrderInput) -> i64 {
        if order.attack_move != Some(true) {
            return 0;
        }
        let near = order.path.iter().skip(1).any(|tile| {
            distance(Coordinate::new(tile.x as u16, tile.y as u16), self.position) <= 2
        });
        self.strength * i64::from(near)
    }
}

pub(super) struct ContactOrderFacts {
    pub(super) age: i32,
    pub(super) distance_before: i32,
    pub(super) distance_after: i32,
    pub(super) progress: i32,
    pub(super) cover_after: bool,
    pub(super) attack_move: bool,
    pub(super) ambush: bool,
    pub(super) faces_sighting: bool,
    pub(super) moves: bool,
    pub(super) low_supplies: bool,
    pub(super) supported: bool,
}

impl Contact {
    pub fn order_preference(
        self,
        observed: &Scenario,
        unit: &Unit,
        origin: Coordinate,
        order: &UnitOrderInput,
    ) -> i64 {
        let Some(end) = order.path.last() else {
            return 0;
        };
        let end = Coordinate::new(end.x as u16, end.y as u16);
        let cover = |position| {
            observed
                .map
                .tile_at(position)
                .is_some_and(|terrain| terrain == Terrain::Forest || terrain == Terrain::Hills)
        };
        let distance_before = distance(origin, self.position);
        let distance_after = distance(end, self.position);
        let supplies = unit.supplies();
        let supported = observed.units.iter().any(|ally| {
            ally.player_number() == unit.player_number()
                && ally.unit_id() != unit.unit_id()
                && ally.kind() != UnitKind::Truck
                && ally.board_position().is_some_and(|p| distance(p, end) <= 2)
        });
        let facts = ContactOrderFacts {
            age: self.age,
            distance_before,
            distance_after,
            progress: distance_before - distance_after,
            cover_after: cover(end),
            attack_move: order.attack_move == Some(true),
            ambush: order.ambush == Some(true),
            faces_sighting: distance_after > 0
                && order.direction == Some(facing(end, self.position)),
            moves: order.path.len() > 1,
            low_supplies: supplies.current() * 2 < supplies.maximum(),
            supported,
        };
        let bias = (self.preference)(&facts);
        bias.clamp(-220, 220) * self.strength / 64
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        ai::resource_target,
        map_definition::MapDefinition,
        supplies::CargoStock,
        test_support::{FixtureValue, TestResult},
        unit_loss::{ExhaustedUnitLoss, UnitLoss},
        visibility,
    };

    const CONTACT_POLICY: ContactPolicy = ContactPolicy {
        horizon: 6,
        weight: 96,
        preference: |_| 0,
    };

    fn frame(units: Vec<Unit>, losses: Vec<UnitLoss>) -> TurnFrame {
        TurnFrame {
            units,
            losses,
            sabotages: Vec::new(),
            departures: Vec::new(),
            collisions: Vec::new(),
            indirect_impacts: Vec::new(),
            shots: Vec::new(),
            buildings: Vec::new(),
            supply_crates: Vec::new(),
            visible_tiles: Vec::new(),
            duration_ms: 0,
        }
    }

    #[test]
    fn crate_memory_keeps_last_seen_stock_until_visible_absence() {
        let player = PlayerNumber::Player1;
        let position = Coordinate::new(1, 2);
        let visible = BTreeSet::from([position]);
        let hidden = BTreeSet::new();
        let crate_ = GroundSupplyCrate {
            position,
            stock: CargoStock::new(ResourceKind::Supply, 51),
        };
        let mut seen = frame(Vec::new(), Vec::new());
        seen.visible_tiles.push(position);
        seen.supply_crates.push(crate_.clone());
        let mut unseen = frame(Vec::new(), Vec::new());
        unseen.supply_crates.push(GroundSupplyCrate {
            position,
            stock: CargoStock::new(ResourceKind::Supply, 9),
        });

        let mut memory = EnemyMemory::default();
        memory.observe(player, 18, std::slice::from_ref(&seen));
        assert!(memory.remembered_supply_crates(&visible).next().is_none());
        memory.observe(player, 94, &[unseen]);
        assert_eq!(
            memory.remembered_supply_crates(&hidden).next(),
            Some(&crate_)
        );

        seen.supply_crates.clear();
        memory.observe(player, 95, &[seen]);
        assert!(memory.remembered_supply_crates(&hidden).next().is_none());
    }

    #[test]
    fn own_unit_short_after_replenishment_rules_out_a_hidden_crate() -> TestResult {
        let player = PlayerNumber::Player1;
        let unit = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.player_number() == player && unit.kind() == UnitKind::Infantry)
            .fixture()?;
        let source = Coordinate::new(1, 2);
        let mut seen = frame(Vec::new(), Vec::new());
        seen.visible_tiles.push(source);
        seen.supply_crates.push(GroundSupplyCrate {
            position: source,
            stock: CargoStock::new(ResourceKind::Supply, 51),
        });
        let mut memory = EnemyMemory::default();
        memory.observe(player, 1, &[seen]);

        let settle = |memory: &mut EnemyMemory, turn, position, deficit| {
            let mut unit = unit.clone();
            let supplied = unit.supplies().maximum() - unit.supplies().upkeep_per_turn();
            unit.move_to(position);
            unit.set_supplies_for_test(supplied - deficit);
            memory.observe_resolved_turn(
                player,
                &Turns::default(),
                &TurnResolution {
                    turn_number: turn,
                    events: Vec::new(),
                    reports: Vec::new(),
                    frames: vec![frame(vec![unit], Vec::new())],
                },
            );
        };
        let hidden = BTreeSet::new();
        settle(&mut memory, 2, Coordinate::new(3, 2), 1);
        assert!(memory.remembered_supply_crates(&hidden).next().is_some());
        settle(&mut memory, 3, Coordinate::new(2, 2), 0);
        assert!(memory.remembered_supply_crates(&hidden).next().is_some());
        settle(&mut memory, 4, Coordinate::new(2, 2), 1);
        assert!(memory.remembered_supply_crates(&hidden).next().is_none());
        Ok(())
    }

    #[test]
    fn keeps_recent_scouted_tiles_and_own_infantry_stops() -> TestResult {
        let scenario = MapDefinition::parse(r#"{
            "width": 8, "height": 3, "theme": "GreenForest",
            "features": [], "depots": [],
            "units": [
                {"id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 4, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let player = PlayerNumber::Player1;
        let friendly = scenario.units.first().fixture()?;
        let other = scenario.units.last().fixture()?;
        let stop = friendly.board_position().fixture()?;
        let glimpse = Coordinate::new(0, 0);
        let mut passing = frame(Vec::new(), Vec::new());
        passing.visible_tiles.push(glimpse);
        let settled = frame(scenario.units.clone(), Vec::new());

        let mut memory = EnemyMemory::default();
        memory.observe(player, 2, &[passing, settled]);
        assert!(memory.recently_scouted(glimpse, 3));
        assert!(!memory.recently_scouted(Coordinate::new(7, 0), 3));
        assert!(memory.recently_held(friendly.unit_id(), stop, 3));
        assert!(!memory.recently_held(other.unit_id(), other.board_position().fixture()?, 3));

        memory.observe(player, 2 + POSITION_MEMORY_TURNS, &[]);
        assert!(!memory.recently_held(friendly.unit_id(), stop, 3 + POSITION_MEMORY_TURNS));
        assert!(memory.recently_scouted(glimpse, 2 + SCOUTING_MEMORY_TURNS));
        memory.observe(player, 2 + SCOUTING_MEMORY_TURNS, &[]);
        assert!(!memory.recently_scouted(glimpse, 3 + SCOUTING_MEMORY_TURNS));
        Ok(())
    }

    #[test]
    fn depot_memory_distinguishes_visible_remembered_and_unknown_stock() -> TestResult {
        let mut scenario = MapDefinition::parse(
            r#"{
            "width": 8, "height": 3, "theme": "GreenForest",
            "features": [],
            "depots": [
                {"position": {"x": 1, "y": 1}, "kind": "Supply"},
                {"position": {"x": 4, "y": 1}, "kind": "Fuel"},
                {"position": {"x": 7, "y": 1}, "kind": "Supply"}
            ],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 7, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let player = PlayerNumber::Player1;
        let empty = Coordinate::new(1, 1);
        let partial = Coordinate::new(4, 1);
        scenario.buildings.first_mut().fixture()?.stock.current = 0;
        scenario.buildings.get_mut(1).fixture()?.stock.current = 1500;
        // Projected frames retain raw hidden stock internally. The tracker
        // must gate all observations on visibility.
        scenario.buildings.last_mut().fixture()?.stock.current = 1;
        let seen =
            visibility::observed_scenario(&scenario, player, &BTreeSet::from([empty, partial]));
        let mut playback = frame(Vec::new(), Vec::new());
        playback.buildings = seen.buildings;
        let mut memory = EnemyMemory::default();
        memory.observe(player, 3, &[playback]);

        // Fuel was spent while out of sight. Only the public fallback and
        // remembered amount may affect the AI forecast.
        scenario.buildings.get_mut(1).fixture()?.stock.current = 50;
        let mut fogged = visibility::observed_scenario(&scenario, player, &BTreeSet::new());
        for depot in &mut fogged.buildings {
            depot.stock = ResourceStock::depot(depot.kind.resource_kind().fixture()?);
        }
        let mut hungry = scenario.units.first().fixture()?.clone();
        hungry.set_supplies_for_test(25);
        let origin = hungry.board_position().fixture()?;
        assert_eq!(resource_target(&fogged, &hungry, origin), Some(empty));
        memory.apply_empty_depots(&mut fogged);
        let depot = fogged.buildings.first().fixture()?;
        assert!(depot.stock_visible);
        assert_eq!(depot.stock.current, 0);
        assert_eq!(fogged.buildings.get(1).fixture()?.stock.current, 4096);
        assert_eq!(fogged.buildings.last().fixture()?.stock.current, 768);
        assert_eq!(
            resource_target(&fogged, &hungry, origin),
            Some(Coordinate::new(7, 1))
        );

        let mut visible_again =
            visibility::observed_scenario(&scenario, player, &BTreeSet::from([partial]));
        memory.apply_empty_depots(&mut visible_again);
        assert_eq!(visible_again.buildings.get(1).fixture()?.stock.current, 50);
        Ok(())
    }

    #[test]
    fn retains_last_observed_tile_without_tracking_hidden_movement_or_confirmed_losses()
    -> TestResult {
        let scenario = MapDefinition::parse(r#"{
            "width": 8, "height": 3, "theme": "GreenForest",
            "features": [], "depots": [],
            "units": [
                {"id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 4, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let player = PlayerNumber::Player1;
        let enemy = scenario
            .units
            .iter()
            .find(|unit| unit.player_number() != player)
            .fixture()?;
        let last_seen = enemy.board_position().fixture()?;
        let mut observed = scenario.clone();
        observed.units.retain(|unit| unit.player_number() == player);

        let mut memory = EnemyMemory::default();
        memory.observe(
            player,
            1,
            &[
                frame(scenario.units.clone(), Vec::new()),
                frame(observed.units.clone(), Vec::new()),
            ],
        );
        let contacts = memory.contacts(&observed, 2, CONTACT_POLICY);
        assert_eq!(contacts.first().fixture()?.position, last_seen);
        assert!(memory.contacts(&scenario, 2, CONTACT_POLICY).is_empty());
        assert!(memory.contacts(&observed, 8, CONTACT_POLICY).is_empty());

        memory.observe(
            player,
            2,
            &[
                frame(
                    scenario.units.clone(),
                    vec![UnitLoss::Exhaustion(ExhaustedUnitLoss {
                        unit: enemy.clone(),
                    })],
                ),
                frame(scenario.units.clone(), Vec::new()),
            ],
        );
        assert!(memory.contacts(&observed, 3, CONTACT_POLICY).is_empty());
        Ok(())
    }
}
