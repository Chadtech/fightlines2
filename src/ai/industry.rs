//! Industrial decisions of tournament entrants 05h and 05b. The learned planner supplies
//! the starting orders. Every change is checked against the projected board.
mod checkpoint_05b;
mod production;
#[cfg(test)]
mod tests;
mod transport;

use super::{coordinate_input, distance, hold, logistics, route};
use crate::{
    combat,
    factory::{self, FactoryCargoInput, FactoryOrdersInput},
    map::Coordinate,
    player::IndustryCheckpoint,
    player_number::PlayerNumber,
    scenario::{Building, BuildingKind, Direction, Scenario, Unit, UnitId, UnitKind},
    supplies,
    turns::{AcceptedTurnPlan, CoordinateInput, UnitOrderInput},
    visibility::{self, PlayerObservation},
};
use rand::{RngExt, SeedableRng, rngs::StdRng};
use std::collections::{BTreeMap, BTreeSet};

/// The same tournament entry and decision seed govern tactics and production.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) struct Profile {
    pub(super) checkpoint: IndustryCheckpoint,
    pub(super) seed: u64,
}

impl Profile {
    pub(crate) fn for_game(
        checkpoint: IndustryCheckpoint,
        player: PlayerNumber,
        collision_seed: u64,
    ) -> Self {
        // A stable personality per game using the league's side salts.
        // Replanning a turn never advances the collision RNG.
        let seed = collision_seed.rotate_left(17)
            ^ match player {
                PlayerNumber::Player1 => 0xbad3_ce31_055c_bbef,
                PlayerNumber::Player2 => 0x7822_610b_bbc2_8fc1,
            };
        Self { checkpoint, seed }
    }

    // Percentage of the original tactical and purchasing variation.
    pub(super) fn variation(self) -> i32 {
        match self.checkpoint {
            IndustryCheckpoint::Checkpoint05h => 110,
            IndustryCheckpoint::Checkpoint05b => 88,
        }
    }
}

struct Policy {
    profile: Profile,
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
        let mut change = |base: i32| base + rng.random_range(-7..=7) * profile.variation() / 100;
        let turn_seed = profile.seed ^ (turn as u64).wrapping_mul(0x9e37_79b9_7f4a_7c15);
        match profile.checkpoint {
            IndustryCheckpoint::Checkpoint05h => Self {
                profile,
                infantry: change(127),
                reserve: change(100),
                armor: change(82),
                aggression: change(115),
                rng: StdRng::seed_from_u64(turn_seed),
            },
            IndustryCheckpoint::Checkpoint05b => Self {
                profile,
                infantry: change(106),
                reserve: change(118),
                armor: change(124),
                aggression: change(119),
                rng: StdRng::seed_from_u64(turn_seed),
            },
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
    // Orders in fog can miss. Replace estimates with observed damage on sight.
    targets: BTreeMap<Coordinate, Bombardment>,
    progress: Option<checkpoint_05b::Progress>,
}

fn coordinate(input: &CoordinateInput) -> Coordinate {
    Coordinate::new(input.x as u16, input.y as u16)
}

fn destination(order: &UnitOrderInput) -> Option<Coordinate> {
    order.path.last().map(coordinate)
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
        self.policy.rng.random_range(-width..=width) * self.policy.profile.variation() / 100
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
                // Use a single shell on refineries. Recheck long-unseen factories in
                // case a gun was lost before firing or an attempted shot failed.
                let needed = if b.kind == BuildingKind::Refinery {
                    1
                } else {
                    b.hit_points().current
                };
                if self.memory.targets.get(&b.position).is_some_and(|record| {
                    record.shots >= needed && self.turn - record.last_turn < 18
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
        if kind == UnitKind::Infantry
            && supply >= 0
            && self.board.buildings.iter().any(|b| {
                b.position == origin && b.owner == Some(self.player.opponent()) && !b.is_destroyed()
            })
        {
            order.sabotage = Some(true);
            return Ok(Some(order));
        }
        let rule = combat::rules(kind);
        let ready = supply >= rule.readiness_cost + rule.shot_cost;
        if kind == UnitKind::FieldGun
            && ready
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
            if supply < 104 && self.board.fuel_reserve(self.player).is_none() {
                return Ok(None);
            }
            if combat::within_indirect_range(origin, target, rule.indirect_range) {
                return Ok(None);
            }
        } else if self.assault_wave().is_none() {
            // Retain Hard's tactical search at contact, except for close raids.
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
        for b in &self.board.buildings {
            if b.stock_visible {
                self.memory.targets.remove(&b.position);
            }
        }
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
    let mut board = visibility::observed_scenario(scenario, player, &visible);
    observation.apply_building_memory(&mut board.buildings);
    let mut planner = Planner {
        board: &board,
        player,
        turn,
        policy: Policy::for_turn(profile, turn),
        memory,
    };
    if profile.checkpoint == IndustryCheckpoint::Checkpoint05b {
        planner.observe_progress();
    }
    planner.coordinate(orders)?;
    planner.expeditions(orders)?;
    let mut output = FactoryOrdersInput::default();
    planner.deploy(orders, &mut output)?;
    if profile.checkpoint == IndustryCheckpoint::Checkpoint05b {
        planner.drop_supplies(orders, &mut output);
    }
    planner.buy(&mut output);
    if profile.checkpoint == IndustryCheckpoint::Checkpoint05b {
        // Preserve purchase order if a long game exhausts this seat's unit IDs.
        let mut available =
            scenario.available_factory_unit_ids(factory::factory_id_seat(player))?;
        output
            .purchases
            .retain(|p| p.product.unit_kind().is_none() || available.next().is_some());
    }
    AcceptedTurnPlan::validate(scenario, player, orders.to_vec(), output.clone())?;
    Ok(output)
}
