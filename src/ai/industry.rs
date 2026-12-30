//! Factory orders for the initial 05d plan. The learned planner supplies
//! the starting orders. Every change is checked against the projected board.
mod assault;
mod dispatch;
mod production;
#[cfg(test)]
mod tests;
mod transport;

use super::{
    coordinate_input, distance, hold,
    logistics::{self, Destination},
    neighbors, route,
};
use crate::{
    combat,
    factory::{self, FactoryCargoInput, FactoryOrdersInput},
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{Building, BuildingKind, Direction, Scenario, Unit, UnitId, UnitKind},
    supplies,
    turns::{AcceptedTurnPlan, CoordinateInput, UnitOrderInput},
    visibility::{self, PlayerObservation},
};
use rand::{RngExt, SeedableRng, rngs::StdRng};
use std::collections::{BTreeMap, BTreeSet};

/// The same decision seed governs tactics and production.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Profile {
    pub(super) seed: u64,
}

impl Profile {
    pub(crate) fn for_game(player: PlayerNumber, collision_seed: u64) -> Self {
        // A stable personality per game using the league's side salts.
        // Replanning a turn never advances the collision RNG.
        let seed = collision_seed.rotate_left(17)
            ^ match player {
                PlayerNumber::Player1 => 0xbad3_ce31_055c_bbef,
                PlayerNumber::Player2 => 0x7822_610b_bbc2_8fc1,
            };
        Self { seed }
    }
}

// The pressure profile scales production jitter and tactical exploration.
pub(super) const VARIATION: i32 = 71;

struct Policy {
    infantry: i32,
    reserve: i32,
    armor: i32,
    aggression: i32,
    rng: StdRng,
}

impl Policy {
    // Use the same four draws once per turn from the fixed per-game seed.
    // The personality is stable while the independent turn RNG advances.
    fn for_turn(profile: Profile, turn: i32) -> Self {
        let mut rng = StdRng::seed_from_u64(profile.seed);
        // The opening plan uses the 05d pressure policy with the same
        // draw order as the tournament. Other plans can outscore it.
        let [infantry, reserve, armor, aggression] = [63, 131, 140, 144];
        let mut change = |base: i32| base + rng.random_range(-7..=7) * VARIATION / 100;
        let turn_seed = profile.seed ^ (turn as u64).wrapping_mul(0x9e37_79b9_7f4a_7c15);
        Self {
            infantry: change(infantry),
            reserve: change(reserve),
            armor: change(armor),
            aggression: change(aggression),
            rng: StdRng::seed_from_u64(turn_seed),
        }
    }
}

#[derive(Clone, Debug, Default)]
struct Bombardment {
    shots: i32,
    last_turn: i32,
}

#[derive(Clone, Debug, Default)]
pub(crate) struct Memory {
    /// A rolling assignment. Each turn revalidates both units and reranks
    /// the proposed route before renewing the commitment.
    pub(super) assignment: Option<(UnitId, UnitId)>,
    // Orders in fog can miss. Replace estimates with observed damage on sight.
    targets: BTreeMap<Coordinate, Bombardment>,
    progress: Option<assault::Progress>,
}

impl Memory {
    fn reconcile_targets(
        &mut self,
        player: PlayerNumber,
        visible: &BTreeSet<Coordinate>,
        observation: &PlayerObservation,
    ) {
        self.targets.retain(|position, estimate| {
            if visible.contains(position) {
                return false;
            }
            let Some(projected) = &observation.last_resolution else {
                return true;
            };
            // Remembered damage includes the last visible frame's impacts.
            // Only our blind shots after that sighting are still estimates.
            let mut shots = 0;
            for frame in projected.frames.iter().rev() {
                if frame.visible_tiles.contains(position) {
                    estimate.shots = shots;
                    estimate.last_turn = projected.turn_number;
                    return shots > 0;
                }
                shots += frame
                    .indirect_impacts
                    .iter()
                    .filter(|impact| {
                        impact.player_number == player && impact.destination == *position
                    })
                    .count() as i32;
            }
            true
        });
    }
}

fn coordinate(input: &CoordinateInput) -> Coordinate {
    Coordinate::new(input.x as u16, input.y as u16)
}

fn destination(order: &UnitOrderInput) -> Option<Coordinate> {
    order.path.last().map(coordinate)
}

fn in_fuel_range(sources: &[Destination], position: Coordinate) -> bool {
    sources
        .iter()
        .any(|source| distance(source.position, position) <= source.range)
}

fn refinery_supplies_factory(board: &Scenario, player: PlayerNumber, factory: Coordinate) -> bool {
    board.buildings.iter().any(|building| {
        supplies::refinery_fuel_available(building, player).is_some()
            && factory::refinery_in_range(factory, building.position)
    })
}

/// Assess the factory's potential exits independent of temporary occupancy.
pub(super) fn has_refueling_exit(
    board: &Scenario,
    player: PlayerNumber,
    sources: &[Destination],
    factory: Coordinate,
    kind: UnitKind,
) -> bool {
    let supplied = refinery_supplies_factory(board, player, factory);
    neighbors(factory)
        .chain(std::iter::once(factory))
        .any(|exit| {
            (supplied || in_fuel_range(sources, exit)) && factory::passable(board, kind, exit)
        })
}

struct Planner<'a> {
    board: &'a Scenario,
    player: PlayerNumber,
    turn: i32,
    policy: Policy,
    memory: &'a mut Memory,
}

impl Planner<'_> {
    fn jitter(&mut self, width: i32) -> i32 {
        self.policy.rng.random_range(-width..=width) * VARIATION / 100
    }

    fn enemy_factory(&self, origin: Coordinate) -> Option<Coordinate> {
        let candidates = self.board.buildings.iter().filter(|b| {
            b.owner == Some(self.player.opponent())
                && b.kind == BuildingKind::Factory
                && !b.is_destroyed()
        });
        if let Some(wave) = self.assault_wave() {
            let mut factories: Vec<_> = candidates.map(|b| b.position).collect();
            if factories.is_empty() {
                return None;
            }
            factories.sort();
            return factories
                .get((wave + self.player.index()) % factories.len())
                .copied();
        }
        candidates
            .min_by_key(|b| {
                let suspected = self
                    .memory
                    .targets
                    .get(&b.position)
                    .is_some_and(|record| record.shots >= b.hit_points().current);
                (suspected, distance(origin, b.position), b.position)
            })
            .map(|b| b.position)
    }

    fn building_score(&self, b: &Building, origin: Coordinate) -> i32 {
        let priority = match b.kind {
            BuildingKind::Factory if self.assault_wave().is_some() => 300,
            BuildingKind::Factory => 150,
            BuildingKind::Refinery => 90,
            BuildingKind::City => 30,
            _ => 0,
        };
        let shells = self
            .memory
            .targets
            .get(&b.position)
            .map_or(0, |record| record.shots);
        priority + 15 * (b.damage + shells) - distance(origin, b.position)
    }

    fn target(
        &self,
        unit: &Unit,
        origin: Coordinate,
        orders: &[UnitOrderInput],
    ) -> Option<Coordinate> {
        let range = combat::rules(unit.kind()).indirect_range;
        self.board
            .buildings
            .iter()
            .filter(|b| {
                if b.owner != Some(self.player.opponent())
                    || b.is_destroyed()
                    || !combat::within_indirect_range(origin, b.position, range)
                    || orders.iter().any(|o| destination(o) == Some(b.position))
                    || self.board.units.iter().any(|u| {
                        u.player_number() == self.player && u.board_position() == Some(b.position)
                    })
                {
                    return false;
                }
                // Recheck long-unseen buildings in case a gun was lost
                // before firing or an attempted shot failed.
                if self.memory.targets.get(&b.position).is_some_and(|record| {
                    record.shots >= b.hit_points().current && self.turn - record.last_turn < 18
                }) {
                    return false;
                }
                b.kind != BuildingKind::City
                    || orders
                        .iter()
                        .find(|o| o.unit_id == unit.id())
                        .is_some_and(|o| o.indirect_fire.is_none())
            })
            .max_by_key(|b| self.building_score(b, origin))
            .map(|b| b.position)
    }

    fn redirect(
        &mut self,
        unit: &Unit,
        orders: &[UnitOrderInput],
        old: &UnitOrderInput,
    ) -> Result<Option<UnitOrderInput>, &'static str> {
        let Some(origin) = unit.board_position() else {
            return Ok(None);
        };
        let mut order = hold(unit, origin);
        let kind = unit.kind();
        let supply = unit.supplies().current() - unit.supplies().upkeep_per_turn();
        if super::can_sabotage(self.board, unit, origin) {
            order.sabotage = Some(true);
            return Ok(Some(order));
        }
        let rule = combat::rules(kind);
        let ready = supply >= rule.readiness_cost + rule.shot_cost;
        if combat::can_afford_indirect_fire(unit)
            && let Some(target) = self.target(unit, origin, orders)
        {
            order.indirect_fire = Some(coordinate_input(target));
            return Ok(Some(order));
        }
        let mut reserved: BTreeSet<_> = orders
            .iter()
            .filter(|o| o.unit_id != old.unit_id)
            .filter_map(destination)
            .collect();
        reserved.remove(&origin);
        if kind == UnitKind::Truck {
            if supplies::occupied_berths(self.board, unit) > 0
                || old.load_crates.is_some_and(|n| n > 0)
                || old.pickup_ground_freight.is_some()
            {
                return Ok(None);
            }
            let Some(stock) = self
                .board
                .factory_crates
                .iter()
                .filter(|s| s.count > 0 && distance(origin, s.factory) <= 4)
                .min_by_key(|s| distance(origin, s.factory))
            else {
                return Ok(None);
            };
            let path = route(self.board, unit, stock.factory, &reserved, false)?;
            if path.last() != Some(&stock.factory) {
                return Ok(None);
            }
            order.path = path.into_iter().map(coordinate_input).collect();
            order.factory_cargo = Some(FactoryCargoInput {
                crates: stock.count.min(2),
                passengers: vec![],
            });
            return Ok(Some(order));
        }
        let Some(target) = self.enemy_factory(origin) else {
            return Ok(None);
        };
        if !ready || (old.indirect_fire.is_some() && self.turn < 12) {
            return Ok(None);
        }
        let gun = kind == UnitKind::FieldGun;
        let enemy_near = self.board.units.iter().any(|u| {
            u.player_number() != self.player
                && u.board_position().is_some_and(|p| distance(p, origin) <= 4)
        });
        let distance_to_factory = distance(origin, target);
        if gun {
            let refinery_map = self
                .board
                .buildings
                .iter()
                .any(|building| building.kind == BuildingKind::Refinery);
            if supply < 104 && !refinery_map {
                return Ok(None);
            }
            if combat::within_indirect_range(origin, target, rule.indirect_range) {
                return Ok(None);
            }
        } else if self.assault_wave().is_none() {
            // Retain the tactical search at contact, except for close raids.
            if (enemy_near && distance_to_factory > 3)
                || (distance_to_factory > 2 && self.policy.aggression + self.jitter(12) < 90)
                || (distance_to_factory > 2 && supply < unit.supplies().maximum() / 4)
            {
                return Ok(None);
            }
        }
        let goal = self.approach(target, distance_to_factory);
        let mut path = route(self.board, unit, goal, &reserved, !gun)?;
        if gun
            && let Some(index) = path
                .iter()
                .position(|p| combat::within_indirect_range(*p, target, rule.indirect_range))
        {
            path.truncate(index + 1);
        }
        if path.len() < 2 {
            return Ok(None);
        }
        if !gun {
            order.attack_move = Some(true);
            order.direction = path
                .last_chunk::<2>()
                .and_then(|&[from, to]| Direction::between(from, to));
        }
        order.path = path.into_iter().map(coordinate_input).collect();
        Ok(Some(order))
    }

    fn coordinate(&mut self, orders: &mut [UnitOrderInput]) -> Result<(), &'static str> {
        // Consider replacements in the original unit order to preserve the
        // reservation priorities and the sequence of the tournament RNG.
        for index in 0..orders.len() {
            let current = orders.get(index).ok_or("the industry order is missing.")?;
            let id = UnitId::parse(&current.unit_id).ok_or("invalid industry unit id")?;
            let unit = self
                .board
                .units
                .iter()
                .find(|u| u.unit_id() == id && u.player_number() == self.player)
                .ok_or("unknown industry unit")?;
            let Some(proposal) = self.redirect(unit, orders, current)? else {
                continue;
            };
            let target = proposal.indirect_fire.as_ref().map(coordinate);
            let mut candidate = orders.to_vec();
            logistics::replace_order(&mut candidate, unit, proposal.clone())?;
            // Moving one unit can invalidate another unit's pickup or exit.
            if AcceptedTurnPlan::validate(
                self.board,
                self.player,
                candidate,
                FactoryOrdersInput::default(),
            )
            .is_err()
            {
                continue;
            }
            logistics::replace_order(orders, unit, proposal)?;
            if let Some(target) = target {
                let record = self.memory.targets.entry(target).or_default();
                record.shots += 1;
                record.last_turn = self.turn;
            }
        }
        Ok(())
    }
}

pub(crate) fn plan(
    scenario: &Scenario,
    player: PlayerNumber,
    turn: i32,
    orders: &mut [UnitOrderInput],
    profile: Profile,
    observation: &PlayerObservation,
    memory: &mut Memory,
) -> Result<FactoryOrdersInput, &'static str> {
    if !scenario
        .buildings
        .iter()
        .any(|b| b.kind == BuildingKind::Factory)
    {
        return Ok(FactoryOrdersInput::default());
    }
    let visible = visibility::visible_tiles(scenario, player);
    memory.reconcile_targets(player, &visible, observation);
    let mut board = visibility::observed_scenario(scenario, player, &visible);
    observation.apply_building_memory(&mut board.buildings, player, &visible);
    let mut planner = Planner {
        board: &board,
        player,
        turn,
        policy: Policy::for_turn(profile, turn),
        memory,
    };
    planner.observe_progress();
    planner.coordinate(orders)?;
    planner.expeditions(orders)?;
    let mut output = FactoryOrdersInput::default();
    planner.deploy(orders, &mut output)?;
    planner.buy(&mut output);
    planner.drop_supplies(orders, &mut output);
    // Preserve purchase order if a long game exhausts this seat's unit IDs.
    let mut available = scenario.available_factory_unit_ids(factory::factory_id_seat(player))?;
    output
        .purchases
        .retain(|p| p.product.unit_kind().is_none() || available.next().is_some());
    AcceptedTurnPlan::validate(scenario, player, orders.to_vec(), output.clone())?;
    Ok(output)
}

/// Candidate generation can inspect this game's progress, but only the
/// winner is allowed to change our estimate of unseen building damage.
pub(super) struct Proposals<'a>(Planner<'a>);

// Preserve this order when shortlisting deployments after the seeded shuffle.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum DeploymentPriority {
    Single,
    Wave,
    Transport,
    Other,
}

type FactoryChoice = (DeploymentPriority, FactoryOrdersInput);

impl<'a> Proposals<'a> {
    pub(super) fn new(
        board: &'a Scenario,
        player: PlayerNumber,
        profile: Profile,
        turn: i32,
        memory: &'a mut Memory,
        observation: &PlayerObservation,
        visible: &BTreeSet<Coordinate>,
    ) -> Self {
        memory.reconcile_targets(player, visible, observation);
        let mut planner = Planner {
            board,
            player,
            turn,
            policy: Policy::for_turn(profile, turn),
            memory,
        };
        planner.observe_progress();
        Self(planner)
    }

    pub(super) fn recommend(
        &mut self,
        unit: &Unit,
        orders: &[UnitOrderInput],
        current: &UnitOrderInput,
    ) -> Result<Option<UnitOrderInput>, &'static str> {
        self.0.redirect(unit, orders, current)
    }

    pub(super) fn transport(&self, orders: &mut [UnitOrderInput]) -> Result<(), &'static str> {
        self.0.expeditions(orders)
    }
}

impl Memory {
    fn record_targets(
        &mut self,
        board: &Scenario,
        player: PlayerNumber,
        turn: i32,
        orders: &[UnitOrderInput],
    ) {
        for target in orders
            .iter()
            .filter_map(|o| o.indirect_fire.as_ref().map(coordinate))
        {
            if board
                .buildings
                .iter()
                .any(|b| b.position == target && b.owner == Some(player.opponent()))
            {
                let record = self.targets.entry(target).or_default();
                record.shots += 1;
                record.last_turn = turn;
            }
        }
    }

    /// Keep progress from the initial forecast, but remember only the
    /// shots in the final submission.
    pub(super) fn retarget(
        &mut self,
        before: &Self,
        projected: &Scenario,
        player: PlayerNumber,
        turn: i32,
        observation: &PlayerObservation,
        orders: &[UnitOrderInput],
    ) {
        self.targets.clone_from(&before.targets);
        let visible = visibility::visible_tiles(projected, player);
        self.reconcile_targets(player, &visible, observation);
        self.record_targets(projected, player, turn, orders);
    }
}
