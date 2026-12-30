//! Stationary directional combat. Outcomes are resolved at shared movement and transport boundaries.
pub mod chart;

use crate::{
    map::{Coordinate, Terrain},
    player_number::PlayerNumber,
    scenario::{
        BuildingHp, BuildingKind, Direction, Entrenchment, HitPoints, Scenario, Unit, UnitId,
        UnitKind,
    },
    turns::TurnFrame,
    unit_loss,
    unit_order::{OrderAction, UnitOrder, UnitOrderKind},
    visibility,
};
use juniper::{GraphQLEnum, GraphQLObject, graphql_object};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Copy, Debug, GraphQLEnum)]
pub enum AmbushShape {
    Line,
    Cross,
}

#[derive(Clone, Copy, Debug, GraphQLObject)]
pub struct CombatRules {
    pub range: i32,
    /// Euclidean tile radius; zero disables indirect fire.
    pub indirect_range: i32,
    pub shape: AmbushShape,
    /// Full-health weapon power before matchup and situational factors.
    pub damage: i32,
    pub dig_in_cost: i32,
    pub readiness_cost: i32,
    pub shot_cost: i32,
    pub indirect_shot_cost: i32,
}

pub fn rules(kind: UnitKind) -> CombatRules {
    let (range, damage) = match kind {
        UnitKind::Infantry => (1, 4),
        UnitKind::Tank => (2, 8),
        UnitKind::FieldGun => (3, 12),
        UnitKind::Truck => (0, 0),
    };
    CombatRules {
        range,
        indirect_range: if kind == UnitKind::FieldGun { 9 } else { 0 },
        shape: match kind {
            UnitKind::FieldGun => AmbushShape::Cross,
            UnitKind::Infantry | UnitKind::Tank | UnitKind::Truck => AmbushShape::Line,
        },
        damage,
        dig_in_cost: if kind == UnitKind::Infantry { 4 } else { 0 },
        readiness_cost: match kind {
            UnitKind::Infantry => 4,
            UnitKind::Tank | UnitKind::FieldGun | UnitKind::Truck => 8,
        },
        indirect_shot_cost: if kind == UnitKind::FieldGun { 96 } else { 0 },
        shot_cost: match kind {
            UnitKind::Infantry => 4,
            UnitKind::FieldGun => 16,
            UnitKind::Tank => 24,
            UnitKind::Truck => 8,
        },
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum CombatKind {
    Ambush,
    AttackMove,
    IndirectFire,
}

/// The exact multipliers used by the authoritative damage calculation.
#[derive(Clone, Debug, GraphQLObject)]
pub struct DamageFactors {
    pub base_power: i32,
    pub relative_health: f64,
    pub matchup: f64,
    pub readiness: f64,
    pub defender_facing: f64,
    pub attacker_aim: f64,
    pub cover: f64,
    pub ambush: f64,
    pub entrenchment: f64,
    pub fortification: f64,
}

#[derive(Clone, Debug, GraphQLObject)]
pub struct DamageCalculation {
    pub damage: i32,
    pub factors: DamageFactors,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum)]
pub enum DefenseReadiness {
    Ready,
    Unready,
    Exposed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum)]
pub enum WeaponReadiness {
    CanFire,
    AlreadyFired,
    InsufficientSupplies,
    NotOrdered,
    Aboard,
    Destroyed,
    Unarmed,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLObject)]
pub struct CombatState {
    pub order: UnitOrderKind,
    pub defense: DefenseReadiness,
    pub weapon: WeaponReadiness,
}

fn shot_cost(kind: UnitKind, order: UnitOrderKind) -> i32 {
    if order == UnitOrderKind::IndirectFire {
        rules(kind).indirect_shot_cost
    } else {
        rules(kind).shot_cost
    }
}

fn weapon_readiness(unit: &Unit, order: UnitOrderKind, fired: bool) -> WeaponReadiness {
    if !unit.is_alive() {
        WeaponReadiness::Destroyed
    } else if unit.board_position().is_none() {
        WeaponReadiness::Aboard
    } else if rules(unit.kind()).range == 0 {
        WeaponReadiness::Unarmed
    } else if fired && order != UnitOrderKind::AttackMove {
        WeaponReadiness::AlreadyFired
    } else if unit.supplies().current()
        < unit.supplies().upkeep_per_turn() + shot_cost(unit.kind(), order)
    {
        WeaponReadiness::InsufficientSupplies
    } else {
        WeaponReadiness::CanFire
    }
}

/// The same readiness decision drives damage and recorded-turn inspection.
pub fn combat_state(unit: &Unit, order: UnitOrderKind, fired: bool) -> CombatState {
    let availability = weapon_readiness(unit, order, fired);
    let defense = match unit.kind() {
        UnitKind::Truck | UnitKind::FieldGun => DefenseReadiness::Exposed,
        UnitKind::Infantry | UnitKind::Tank => {
            let prepared = match order {
                UnitOrderKind::Ambush | UnitOrderKind::StandGround => true,
                UnitOrderKind::AttackMove => availability == WeaponReadiness::CanFire || fired,
                _ => false,
            };
            if prepared && unit.board_position().is_some() && unit.is_alive() {
                DefenseReadiness::Ready
            } else {
                DefenseReadiness::Unready
            }
        }
    };
    let weapon = match order {
        UnitOrderKind::Ambush | UnitOrderKind::AttackMove | UnitOrderKind::IndirectFire => {
            availability
        }
        _ if availability == WeaponReadiness::CanFire
            || availability == WeaponReadiness::InsufficientSupplies =>
        {
            WeaponReadiness::NotOrdered
        }
        _ => availability,
    };
    CombatState {
        order,
        defense,
        weapon,
    }
}

#[derive(Clone, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct Shot {
    pub kind: CombatKind,
    pub origin: Coordinate,
    pub destination: Coordinate,
    pub damage: i32,
    /// A ready defender was struck from its flank or rear. Older recordings omit this cue.
    #[serde(default)]
    pub flank_bonus: bool,
    #[serde(default)]
    pub ambush_bonus: AmbushBonus,
    pub attacker: Unit,
    pub target: Unit,
    pub attacker_health: CombatHealth,
    pub target_health: CombatHealth,
}

impl Shot {
    pub(crate) fn revealed_attacker(&self) -> Option<&Unit> {
        let health = self.target_health;
        let enemy = self.attacker.player_number() != self.target.player_number();
        let damaged_enemy = enemy && health.after.current() < health.before.current();
        (self.kind != CombatKind::IndirectFire || damaged_enemy).then_some(&self.attacker)
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum AmbushBonus {
    #[default]
    None,
    Ambush,
    SuperAmbush,
}

impl AmbushBonus {
    fn multiplier(self) -> f64 {
        match self {
            Self::None => 1.0,
            Self::Ambush => 1.125,
            Self::SuperAmbush => 5.0,
        }
    }
}

/// Encounter portraits are separate from battlefield sightings and never expose resources.
fn theater_participant(unit: &Unit) -> Unit {
    let mut participant = unit.clone();
    participant.conceal_resources();
    participant
}

#[derive(Clone, Copy, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct CombatHealth {
    pub before: HitPoints,
    pub after: HitPoints,
}

impl CombatHealth {
    pub(crate) fn is_lethal(self) -> bool {
        self.before.current() > 0 && self.after.current() == 0
    }
}

/// Positions and targets are settled at contact. Health can change before firing.
#[derive(Clone, Copy)]
struct DirectContact {
    shooter: UnitId,
    target: UnitId,
    origin: Coordinate,
    destination: Coordinate,
}

impl DirectContact {
    fn priority(&self) -> (i32, UnitId) {
        let distance = (self.destination.x() - self.origin.x()).abs()
            + (self.destination.y() - self.origin.y()).abs();
        (distance, self.target)
    }
}

#[derive(Clone)]
struct Engagement {
    shooter: UnitId,
    target: UnitId,
    shot: Shot,
}

/// Serialize simultaneous damage into pair displays without changing combat outcomes.
/// Reciprocal shots share one transition; later pairs start at the preceding pair's health.
fn theater_shots(board: &Scenario, engagements: &[Engagement]) -> Vec<Shot> {
    let mut participants = board.units.clone();
    let mut pending: Vec<_> = engagements.iter().collect();
    let mut shots = Vec::new();
    while let Some(first) = next_theater_pair(&pending) {
        let (pair, rest): (Vec<_>, Vec<_>) = pending.into_iter().partition(|engagement| {
            (engagement.shooter == first.shooter && engagement.target == first.target)
                || (engagement.shooter == first.target && engagement.target == first.shooter)
        });
        pending = rest;
        let mut pair_shots: Vec<_> = pair
            .iter()
            .map(|engagement| engagement.shot.clone())
            .collect();
        for shot in &mut pair_shots {
            for unit in &participants {
                if unit.unit_id() == shot.attacker.unit_id() {
                    shot.attacker_health.before = unit.hit_points();
                }
                if unit.unit_id() == shot.target.unit_id() {
                    shot.target_health.before = unit.hit_points();
                }
            }
        }
        for engagement in pair {
            if let Some(unit) = participants
                .iter_mut()
                .find(|unit| unit.unit_id() == engagement.target)
            {
                unit.take_damage(engagement.shot.damage);
            }
        }
        for shot in &mut pair_shots {
            for unit in &participants {
                if unit.unit_id() == shot.attacker.unit_id() {
                    shot.attacker_health.after = unit.hit_points();
                }
                if unit.unit_id() == shot.target.unit_id() {
                    shot.target_health.after = unit.hit_points();
                }
            }
        }
        shots.extend(pair_shots);
    }
    shots
}

/// Show a shooter's outgoing pair before another pair can kill it. Reciprocal
/// shots are already one pair. Cycles retain stable order because no pair can
/// precede all of its incoming fire in a simultaneous cycle.
fn next_theater_pair<'a>(pending: &[&'a Engagement]) -> Option<&'a Engagement> {
    pending
        .iter()
        .copied()
        .find(|candidate| {
            !pending
                .iter()
                .any(|other| other.shooter == candidate.target && other.target != candidate.shooter)
        })
        .or_else(|| pending.first().copied())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum)]
pub enum AttackAspect {
    Front,
    Flank,
    Rear,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdvanceFacing {
    x: i32,
    y: i32,
}

/// The observable front of a ready attack mover or unit standing ground.
/// Counts neither ammunition nor how far the advance continues.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum CombatFacing {
    AttackMove(AdvanceFacing),
    StandGround(Direction),
}

#[graphql_object]
impl CombatFacing {
    fn attack_move(&self) -> bool {
        match self {
            Self::AttackMove(_) => true,
            Self::StandGround(_) => false,
        }
    }

    fn directions(&self) -> Vec<Direction> {
        match self {
            Self::StandGround(direction) => vec![*direction],
            Self::AttackMove(heading) => {
                let horizontal = match heading.x.signum() {
                    -1 => Some(Direction::West),
                    1 => Some(Direction::East),
                    _ => None,
                };
                let vertical = match heading.y.signum() {
                    -1 => Some(Direction::North),
                    1 => Some(Direction::South),
                    _ => None,
                };
                vertical.into_iter().chain(horizontal).collect()
            }
        }
    }
}

impl From<Direction> for AdvanceFacing {
    fn from(direction: Direction) -> Self {
        let (x, y) = match direction {
            Direction::North => (0, -1),
            Direction::East => (1, 0),
            Direction::South => (0, 1),
            Direction::West => (-1, 0),
        };
        Self { x, y }
    }
}

impl AdvanceFacing {
    fn diagonal(first: Self, second: Self) -> Option<Self> {
        (first.x * second.x + first.y * second.y == 0).then_some(Self {
            x: first.x + second.x,
            y: first.y + second.y,
        })
    }

    pub fn around_corner(
        previous: Coordinate,
        corner: Coordinate,
        next: Coordinate,
    ) -> Option<Self> {
        Self::diagonal(
            Direction::between(previous, corner)?.into(),
            Direction::between(corner, next)?.into(),
        )
    }

    /// Extend a staircase heading across its edges. Movement resolution
    /// adds the timed transitions through individual corners.
    pub fn along_route(path: &[Coordinate]) -> Vec<Self> {
        let steps: Vec<_> = path
            .windows(2)
            .map(|edge| Self {
                x: edge[1].x() - edge[0].x(),
                y: edge[1].y() - edge[0].y(),
            })
            .collect();
        let mut facings = Vec::with_capacity(steps.len());
        while let Some(&first) = steps.get(facings.len()) {
            let remaining = &steps[facings.len()..];
            if let [_, second, third, ..] = remaining
                && first == *third
                && let Some(diagonal) = Self::diagonal(first, *second)
            {
                let length = remaining
                    .iter()
                    .enumerate()
                    .take_while(|(index, edge)| {
                        **edge == if index % 2 == 0 { first } else { *second }
                    })
                    .count();
                facings.resize(facings.len() + length, diagonal);
            } else {
                facings.push(first);
            }
        }
        facings
    }

    fn bearing(self, from: Coordinate, to: Coordinate) -> Bearing {
        let dx = to.x() - from.x();
        let dy = to.y() - from.y();
        let forward = self.x * dx + self.y * dy;
        let sideways = (self.x * dy - self.y * dx).abs();
        let aspect = if forward > 0 && forward >= sideways {
            AttackAspect::Front
        } else if forward < 0 && -forward >= sideways {
            AttackAspect::Rear
        } else {
            AttackAspect::Flank
        };
        let exposure = if self.x != 0 && self.y != 0 {
            f64::from(sideways).atan2(f64::from(forward)) / std::f64::consts::PI
        } else {
            aspect_exposure(aspect)
        };
        Bearing { aspect, exposure }
    }
}

struct Bearing {
    aspect: AttackAspect,
    /// Fraction of the angle from directly ahead to directly behind.
    exposure: f64,
}

fn aspect_exposure(aspect: AttackAspect) -> f64 {
    match aspect {
        AttackAspect::Front => 0.0,
        AttackAspect::Flank => 0.5,
        AttackAspect::Rear => 1.0,
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct IndirectImpact {
    #[serde(default, rename = "depot")]
    pub building: Option<BuildingImpact>,
    pub attacker: Option<IndirectFireAttacker>,
    pub player_number: PlayerNumber,
    pub destination: Coordinate,
    pub target: Option<IndirectFireTarget>,
}

impl IndirectImpact {
    pub(crate) fn gun_revealed_by_building_hit(&self) -> Option<&Unit> {
        let building = self.building.as_ref()?;
        let attacker = self.attacker.as_ref()?;
        (building.owner == Some(self.player_number.opponent())).then_some(&attacker.unit)
    }
}

#[graphql_object]
impl IndirectImpact {
    fn building(&self) -> Option<&BuildingImpact> {
        self.building.as_ref()
    }
    fn attacker(&self) -> Option<&IndirectFireAttacker> {
        self.attacker.as_ref()
    }

    fn player_number(&self) -> PlayerNumber {
        self.player_number
    }

    fn destination(&self) -> Coordinate {
        self.destination
    }

    fn target(&self) -> Option<&IndirectFireTarget> {
        self.target.as_ref()
    }
}

#[derive(Clone, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct BuildingImpact {
    pub kind: BuildingKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub owner: Option<PlayerNumber>,
    pub before: BuildingHp,
    pub after: BuildingHp,
}

#[derive(Clone, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct IndirectFireAttacker {
    pub unit: Unit,
    pub health: HitPoints,
}

#[derive(Clone, Debug, GraphQLObject, Serialize, Deserialize)]
pub struct IndirectFireTarget {
    pub unit: Unit,
    pub health: CombatHealth,
}

pub fn can_afford_indirect_fire(unit: &Unit) -> bool {
    let rule = rules(unit.kind());
    unit.kind() == UnitKind::FieldGun
        && unit.supplies().current()
            >= unit.supplies().upkeep_per_turn() + rule.readiness_cost + rule.indirect_shot_cost
}

pub fn within_indirect_range(origin: Coordinate, target: Coordinate, range: i32) -> bool {
    let dx = i64::from(target.x() - origin.x());
    let dy = i64::from(target.y() - origin.y());
    range > 0 && dx * dx + dy * dy <= i64::from(range).pow(2)
}

#[derive(Clone, Copy)]
struct ShellLaunch {
    shooter: UnitId,
    origin: Coordinate,
    destination: Coordinate,
}

/// Preparation independent of movement, also used for synthetic combat calculations.
#[derive(Clone, Copy, Debug)]
enum CombatAction {
    Unprepared,
    DigIn,
    Ambush(Direction),
    StandGround(Direction),
    AttackMove,
    IndirectFire(Coordinate),
}

struct CombatPlan {
    unit_id: UnitId,
    action: CombatAction,
}

#[derive(Clone, Copy)]
enum AttackMoveFacing {
    UnitDirection,
    Route(AdvanceFacing),
}

/// A simultaneous claim is a fight over the next square, even if the
/// winner ends up beside the other claimant after movement settles.
#[derive(Clone, Copy)]
pub struct AttackContact {
    pub shooter: UnitId,
    pub target: UnitId,
    pub contested_square: Option<Coordinate>,
}

impl AttackContact {
    pub fn frontal(shooter: UnitId, target: UnitId) -> Self {
        Self {
            shooter,
            target,
            contested_square: None,
        }
    }
}

#[derive(Clone)]
pub struct Combat {
    indirect_targets: BTreeMap<UnitId, Coordinate>,
    ambushers: BTreeSet<UnitId>,
    standing_ground: BTreeSet<UnitId>,
    fired: BTreeSet<UnitId>,
    firing_reveals: BTreeSet<UnitId>,
    attack_moves: BTreeMap<UnitId, AttackMoveFacing>,
    deferred_targets: BTreeMap<UnitId, BTreeSet<UnitId>>,
}

impl Combat {
    pub fn prepare(board: &mut Scenario, orders: &[UnitOrder]) -> Self {
        let plans: Vec<_> = orders
            .iter()
            .map(|order| CombatPlan {
                unit_id: order.unit_id,
                action: match order.action {
                    OrderAction::DigIn(_) => CombatAction::DigIn,
                    OrderAction::Ambush { direction, .. } => CombatAction::Ambush(direction),
                    OrderAction::StandGround { direction, .. } => {
                        CombatAction::StandGround(direction)
                    }
                    OrderAction::AttackMove { .. } => CombatAction::AttackMove,
                    OrderAction::IndirectFire { target, .. } => CombatAction::IndirectFire(target),
                    OrderAction::Hold(_)
                    | OrderAction::Move(_)
                    | OrderAction::Sabotage(_)
                    | OrderAction::Transport(_) => CombatAction::Unprepared,
                },
            })
            .collect();
        Self::prepare_plans(board, &plans)
    }

    /// Combat setup also serves synthetic chart matchups without inventing movement orders.
    fn prepare_plans(board: &mut Scenario, plans: &[CombatPlan]) -> Self {
        let mut combat = Self {
            indirect_targets: BTreeMap::new(),
            ambushers: BTreeSet::new(),
            standing_ground: BTreeSet::new(),
            fired: BTreeSet::new(),
            firing_reveals: BTreeSet::new(),
            attack_moves: BTreeMap::new(),
            deferred_targets: BTreeMap::new(),
        };
        for plan in plans {
            let Some(unit) = board
                .units
                .iter_mut()
                .find(|unit| unit.unit_id() == plan.unit_id)
            else {
                continue;
            };
            let cost = match plan.action {
                CombatAction::Unprepared => 0,
                CombatAction::DigIn => rules(unit.kind()).dig_in_cost,
                CombatAction::Ambush(_)
                | CombatAction::StandGround(_)
                | CombatAction::AttackMove
                | CombatAction::IndirectFire(_) => rules(unit.kind()).readiness_cost,
            };
            unit.spend_supplies(cost);
            match plan.action {
                CombatAction::Unprepared | CombatAction::DigIn => {}
                CombatAction::Ambush(direction) => {
                    unit.rotate(direction);
                    combat.ambushers.insert(plan.unit_id);
                }
                CombatAction::StandGround(direction) => {
                    unit.rotate(direction);
                    combat.standing_ground.insert(plan.unit_id);
                }
                CombatAction::AttackMove => {
                    combat
                        .attack_moves
                        .insert(plan.unit_id, AttackMoveFacing::UnitDirection);
                }
                CombatAction::IndirectFire(target) => {
                    combat.indirect_targets.insert(plan.unit_id, target);
                }
            }
        }
        for shooter in board
            .units
            .iter()
            .filter(|unit| combat.ambushers.contains(&unit.unit_id()))
        {
            let targets = board
                .units
                .iter()
                .filter(|target| combat.ambush_contact(board, shooter, target).is_some())
                .map(Unit::unit_id)
                .collect();
            combat.deferred_targets.insert(shooter.unit_id(), targets);
        }
        combat
    }

    /// Activate a dismounted unit without resetting anyone's spent shots or targets.
    pub fn activate(&mut self, board: &mut Scenario, orders: &[UnitOrder]) {
        let additional = Self::prepare(board, orders);
        self.ambushers.extend(additional.ambushers);
        self.standing_ground.extend(additional.standing_ground);
        self.attack_moves.extend(additional.attack_moves);
        self.indirect_targets.extend(additional.indirect_targets);
    }

    pub fn has_firing_reveal(&self, id: UnitId) -> bool {
        self.firing_reveals.contains(&id)
    }

    fn order_kind(&self, id: UnitId) -> UnitOrderKind {
        if self.standing_ground.contains(&id) {
            UnitOrderKind::StandGround
        } else if self.ambushers.contains(&id) {
            UnitOrderKind::Ambush
        } else if self.attack_moves.contains_key(&id) {
            UnitOrderKind::AttackMove
        } else if self.indirect_targets.contains_key(&id) {
            UnitOrderKind::IndirectFire
        } else {
            UnitOrderKind::Hold
        }
    }

    fn state(&self, unit: &Unit) -> CombatState {
        let id = unit.unit_id();
        combat_state(unit, self.order_kind(id), self.fired.contains(&id))
    }

    fn can_fire(&self, unit: &Unit) -> bool {
        self.state(unit).weapon == WeaponReadiness::CanFire
    }

    fn defensively_ready(&self, target: &Unit) -> bool {
        self.state(target).defense == DefenseReadiness::Ready
    }

    pub fn set_advance_facing(&mut self, id: UnitId, facing: Option<AdvanceFacing>) {
        if let Some(state) = self.attack_moves.get_mut(&id) {
            *state = match facing {
                Some(heading) => AttackMoveFacing::Route(heading),
                None => AttackMoveFacing::UnitDirection,
            };
        }
    }

    pub fn complete_attack_move(&mut self, mover: &mut Unit, facing: Option<Direction>) {
        // Older orders keep the route's heading, including diagonal advances.
        if let Some(direction) = facing {
            mover.rotate(direction);
            self.set_advance_facing(mover.unit_id(), None);
        }
    }

    pub fn can_answer_collision(&self, resident: &Unit, incoming: &Unit) -> bool {
        self.attack_moves.contains_key(&resident.unit_id())
            && self.can_fire(resident)
            && self.bearing(resident, incoming).aspect == AttackAspect::Front
    }

    fn heading(&self, unit: &Unit) -> Option<AdvanceFacing> {
        match self.attack_moves.get(&unit.unit_id()) {
            Some(AttackMoveFacing::Route(heading)) => Some(*heading),
            Some(AttackMoveFacing::UnitDirection) | None => {
                unit.direction().map(AdvanceFacing::from)
            }
        }
    }

    /// Record the same front that combat uses at this movement boundary.
    pub fn presentation_facing(&self, unit: &Unit) -> Option<CombatFacing> {
        let id = unit.unit_id();
        let facing = if self.attack_moves.contains_key(&id) {
            self.heading(unit).map(CombatFacing::AttackMove)
        } else if self.standing_ground.contains(&id) {
            unit.direction().map(CombatFacing::StandGround)
        } else {
            None
        };
        facing.filter(|_| self.defensively_ready(unit))
    }

    pub fn frame_units(&self, units: &[Unit]) -> Vec<Unit> {
        units
            .iter()
            .map(|unit| {
                let mut snapshot = unit.clone();
                snapshot.combat_facing = self.presentation_facing(unit);
                snapshot
            })
            .collect()
    }

    fn bearing(&self, unit: &Unit, opponent: &Unit) -> Bearing {
        match (
            self.heading(unit),
            unit.board_position(),
            opponent.board_position(),
        ) {
            (Some(facing), Some(from), Some(to)) => facing.bearing(from, to),
            _ => Bearing {
                aspect: AttackAspect::Front,
                exposure: 0.0,
            },
        }
    }

    fn flank_bonus(&self, shooter: &Unit, target: &Unit, kind: CombatKind) -> bool {
        kind != CombatKind::IndirectFire
            && self.defensively_ready(target)
            && match self.bearing(target, shooter).aspect {
                AttackAspect::Front => false,
                AttackAspect::Flank | AttackAspect::Rear => true,
            }
    }

    fn ambush_bonus(&self, shooter: &Unit, target: &Unit, kind: CombatKind) -> AmbushBonus {
        if kind != CombatKind::Ambush {
            AmbushBonus::None
        } else if shooter.kind() == UnitKind::Infantry
            && target.kind() == UnitKind::Tank
            && self.flank_bonus(shooter, target, kind)
        {
            AmbushBonus::SuperAmbush
        } else if self.attack_moves.contains_key(&target.unit_id()) {
            AmbushBonus::Ambush
        } else {
            AmbushBonus::None
        }
    }

    /// Resolve against the pre-volley board so reciprocal fire is simultaneous.
    fn damage(&self, board: &Scenario, shooter: &Unit, target: &Unit, kind: CombatKind) -> i32 {
        self.damage_calculation(board, shooter, target, kind).damage
    }

    fn damage_calculation(
        &self,
        board: &Scenario,
        shooter: &Unit,
        target: &Unit,
        kind: CombatKind,
    ) -> DamageCalculation {
        let factors = self.damage_factors(board, shooter, target, kind);
        let damage = Self::apply_damage(&factors, shooter, target, 1.0);
        DamageCalculation { damage, factors }
    }

    fn damage_factors(
        &self,
        board: &Scenario,
        shooter: &Unit,
        target: &Unit,
        kind: CombatKind,
    ) -> DamageFactors {
        // Only a health disadvantage reduces firepower; equally wounded units
        // retain full power against each other without a bonus for healthier attackers.
        let strength = (f64::from(shooter.hit_points().current())
            / f64::from(target.hit_points().current().max(1)))
        .min(1.0);
        // A prepared gun can fire, but its exposed crew cannot gain defensive readiness.
        let defensively_ready = self.defensively_ready(target);
        let matchup = match (shooter.kind(), target.kind()) {
            (UnitKind::Truck, _) => 0.0,
            (_, UnitKind::Truck) => 3.5,
            (UnitKind::Infantry, UnitKind::Infantry) => 1.75,
            (UnitKind::Infantry, UnitKind::Tank) if defensively_ready => 0.25,
            (UnitKind::Infantry, UnitKind::Tank) => 2.0,
            (UnitKind::Infantry, UnitKind::FieldGun) => 3.0,
            (UnitKind::Tank, UnitKind::Infantry) => 2.5,
            (UnitKind::Tank, UnitKind::FieldGun) => 2.0,
            (UnitKind::FieldGun, _) => 1.5,
            _ => 1.0,
        };
        let readiness = if defensively_ready { 1.0 } else { 2.0 };
        let facing = if defensively_ready && kind != CombatKind::IndirectFire {
            1.0 + self.bearing(target, shooter).exposure
        } else {
            1.0
        };
        let aim = if kind == CombatKind::IndirectFire {
            1.0
        } else {
            1.0 - 0.3 * self.bearing(shooter, target).exposure
        };
        let target_position = target.board_position();
        let terrain_cover = match target_position.and_then(|tile| board.map.tile_at(tile)) {
            Some(Terrain::Hills | Terrain::Forest) => 0.85,
            Some(
                Terrain::Plain
                | Terrain::Mountains
                | Terrain::Water
                | Terrain::Beach
                | Terrain::Road(_),
            )
            | None => 1.0,
        };
        let ambush = self.ambush_bonus(shooter, target, kind).multiplier();
        let entrenchment = if target.entrenchment() == Entrenchment::Entrenched {
            match shooter.kind() {
                UnitKind::Infantry => 0.15,
                UnitKind::FieldGun => 0.06,
                UnitKind::Tank => 0.75,
                UnitKind::Truck => 1.0,
            }
        } else {
            1.0
        };
        let occupied_building = board
            .buildings
            .iter()
            .find(|building| Some(building.position) == target_position);
        // City cover reduces raw damage, while fortress protection applies after the cap.
        let in_friendly_city = occupied_building
            .is_some_and(|building| building.is_friendly_city(target.player_number()));
        let city_cover = if in_friendly_city { 0.75 } else { 1.0 };
        let fortified = occupied_building.is_some_and(|building| {
            building.kind == BuildingKind::Fortress && !building.is_destroyed()
        });
        let fortification = if fortified { 0.25 } else { 1.0 };
        DamageFactors {
            base_power: rules(shooter.kind()).damage,
            relative_health: strength.powi(2),
            matchup,
            readiness,
            defender_facing: facing,
            attacker_aim: aim,
            cover: terrain_cover * city_cover,
            ambush,
            entrenchment,
            fortification,
        }
    }

    fn apply_damage(
        factors: &DamageFactors,
        shooter: &Unit,
        target: &Unit,
        exchange_multiplier: f64,
    ) -> i32 {
        let raw_damage = f64::from(factors.base_power)
            * factors.relative_health
            * factors.matchup
            * factors.readiness
            * factors.defender_facing
            * factors.attacker_aim
            * factors.cover
            * factors.ambush
            * exchange_multiplier;
        let maximum_damage = f64::from(target.hit_points().maximum());
        // Tank hits receive trench protection after the cap, so excess weapon
        // power cannot erase the reduction. Other weapons retain their existing balance.
        let entrenched_damage = match shooter.kind() {
            UnitKind::Tank => raw_damage.min(maximum_damage) * factors.entrenchment,
            _ => (raw_damage * factors.entrenchment).min(maximum_damage),
        };
        // Fortress cover also protects against hits that exceed the ordinary cap.
        let bounded_damage = entrenched_damage * factors.fortification;
        // Round once, after every factor. A living armed shooter still inflicts a hit.
        if shooter.is_alive() && shooter.kind() != UnitKind::Truck {
            (bounded_damage.round() as i32).clamp(1, target.hit_points().maximum())
        } else {
            0
        }
    }

    fn ambush_contact(
        &self,
        board: &Scenario,
        shooter: &Unit,
        target: &Unit,
    ) -> Option<DirectContact> {
        let contact = self.ambush_candidate(shooter, target)?;
        // Compute shared sight only for enemies the ambusher can cover.
        let visible = visibility::visible_tiles(board, shooter.player_number());
        visibility::unit_observable(&board.map, &visible, target).then_some(contact)
    }

    fn ambush_candidate(&self, shooter: &Unit, target: &Unit) -> Option<DirectContact> {
        let origin = shooter.board_position()?;
        let destination = target.board_position()?;
        let dx = destination.x() - origin.x();
        let dy = destination.y() - origin.y();
        let (forward, sideways) = match shooter.direction()? {
            Direction::North => (-dy, dx),
            Direction::East => (dx, dy),
            Direction::South => (dy, dx),
            Direction::West => (-dx, dy),
        };
        let rule = rules(shooter.kind());
        let in_line = sideways == 0 && forward > 0 && forward <= rule.range;
        let in_cross_arm = match rule.shape {
            AmbushShape::Line => false,
            AmbushShape::Cross => forward == (rule.range + 1) / 2 && sideways.abs() == 1,
        };
        if !self.can_fire(shooter)
            || !target.is_alive()
            || shooter.player_number() == target.player_number()
            || !(in_line || in_cross_arm)
        {
            return None;
        }
        Some(DirectContact {
            shooter: shooter.unit_id(),
            target: target.unit_id(),
            origin,
            destination,
        })
    }

    fn direct_engagement(
        &self,
        board: &Scenario,
        contact: DirectContact,
        kind: CombatKind,
    ) -> Option<Engagement> {
        let living = |id| {
            board
                .units
                .iter()
                .find(|unit| unit.unit_id() == id && unit.is_alive())
        };
        let shooter = living(contact.shooter)?;
        let target = living(contact.target)?;
        Some(Engagement {
            shooter: contact.shooter,
            target: contact.target,
            shot: Shot {
                kind,
                origin: contact.origin,
                destination: contact.destination,
                damage: self.damage(board, shooter, target, kind),
                flank_bonus: self.flank_bonus(shooter, target, kind),
                ambush_bonus: self.ambush_bonus(shooter, target, kind),
                attacker: theater_participant(shooter),
                target: theater_participant(target),
                attacker_health: CombatHealth {
                    before: shooter.hit_points(),
                    after: shooter.hit_points(),
                },
                target_health: CombatHealth {
                    before: target.hit_points(),
                    after: target.hit_points(),
                },
            },
        })
    }

    /// A shot across a contested square must not turn the mover away from
    /// its advance or its chosen final facing for subsequent encounters.
    fn fire(&mut self, board: &mut Scenario, launch: ShellLaunch) {
        self.fired.insert(launch.shooter);
        if let Some(unit) = board
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == launch.shooter)
        {
            unit.spend_supplies(shot_cost(unit.kind(), self.order_kind(launch.shooter)));
            if self.has_firing_reveal(launch.shooter) {
                unit.reveal_position();
            }
            let turns_to_shot = match self.attack_moves.get(&launch.shooter) {
                None => true,
                Some(AttackMoveFacing::UnitDirection) => false,
                Some(AttackMoveFacing::Route(heading)) => {
                    heading.bearing(launch.origin, launch.destination).aspect == AttackAspect::Front
                }
            };
            if turns_to_shot
                && let Some(direction) = Direction::between(launch.origin, launch.destination)
            {
                unit.rotate(direction);
            }
        }
    }

    fn volley(
        &mut self,
        board: &mut Scenario,
        engagements: &[Engagement],
        frames: &mut Vec<TurnFrame>,
    ) {
        if engagements.is_empty() {
            return;
        }
        let shots = theater_shots(board, engagements);
        let losses = unit_loss::combat(&shots, &board.units);
        // Each damaging shell reveals its gun, even when several share a target.
        self.firing_reveals.extend(
            shots
                .iter()
                .filter_map(Shot::revealed_attacker)
                .map(Unit::unit_id),
        );
        let mut damage = BTreeMap::<UnitId, i32>::new();
        for engagement in engagements {
            self.fire(
                board,
                ShellLaunch {
                    shooter: engagement.shooter,
                    origin: engagement.shot.origin,
                    destination: engagement.shot.destination,
                },
            );
            *damage.entry(engagement.target).or_default() += engagement.shot.damage;
        }
        for unit in &mut board.units {
            if let Some(damage) = damage.get(&unit.unit_id()) {
                unit.take_damage(*damage);
            }
        }
        let dead_carriers: BTreeSet<_> = board
            .units
            .iter()
            .filter(|unit| !unit.is_alive())
            .map(Unit::unit_id)
            .collect();
        for unit in &mut board.units {
            if unit
                .carrier_id()
                .is_some_and(|id| dead_carriers.contains(&id))
            {
                unit.take_damage(16);
            }
        }
        frames.push(TurnFrame {
            losses,
            sabotages: Vec::new(),
            departures: Vec::new(),
            collisions: Vec::new(),
            indirect_impacts: Vec::new(),
            buildings: board.buildings.clone(),
            supply_crates: board.supply_crates.clone(),
            units: self.frame_units(&board.units),
            visible_tiles: Vec::new(),
            duration_ms: 450,
            shots,
        });
        let has_bombardment = engagements
            .iter()
            .any(|engagement| engagement.shot.kind == CombatKind::IndirectFire);
        let casualty_pause = !dead_carriers.is_empty() || has_bombardment;
        // Clear shots while preserving enough time to read the exchange and death marker.
        frames.push(TurnFrame {
            losses: Vec::new(),
            sabotages: Vec::new(),
            departures: Vec::new(),
            collisions: Vec::new(),
            indirect_impacts: Vec::new(),
            buildings: board.buildings.clone(),
            supply_crates: board.supply_crates.clone(),
            units: self.frame_units(&board.units),
            visible_tiles: Vec::new(),
            duration_ms: if casualty_pause { 1400 } else { 600 },
            shots: Vec::new(),
        });
    }

    pub fn engage(
        &mut self,
        board: &mut Scenario,
        stopped: &mut BTreeSet<UnitId>,
        frames: &mut Vec<TurnFrame>,
    ) {
        self.engage_contacts(board, stopped, frames, &[], &BTreeSet::new(), |_| None);
    }

    fn attack_move_contact(
        &self,
        board: &Scenario,
        contact: AttackContact,
    ) -> Option<DirectContact> {
        let shooter = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == contact.shooter)?;
        let target = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == contact.target)?;
        let origin = shooter.board_position()?;
        let destination = target.board_position()?;
        // Allied traffic can retract a participant's step before combat.
        Direction::between(origin, destination)?;
        let won_contest = contact.contested_square == Some(origin);
        if !self.can_fire(shooter)
            || (!won_contest && self.bearing(shooter, target).aspect != AttackAspect::Front)
            || !target.is_alive()
            || shooter.player_number() == target.player_number()
        {
            return None;
        }
        Some(DirectContact {
            shooter: contact.shooter,
            target: contact.target,
            origin,
            destination,
        })
    }

    /// Apply the reduction before the damage cap and rounding. Only the shots
    /// actually selected for the same reciprocal attack-move exchange qualify.
    fn reduce_frontal_exchanges(&self, board: &Scenario, opening: &mut [Engagement]) {
        if opening.len() < 2 {
            return;
        }
        let targets: BTreeMap<_, _> = opening
            .iter()
            .map(|engagement| (engagement.shooter, engagement.target))
            .collect();
        for engagement in opening {
            if targets.get(&engagement.target) != Some(&engagement.shooter) {
                continue;
            }
            let Some(shooter) = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == engagement.shooter)
            else {
                continue;
            };
            let Some(target) = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == engagement.target)
            else {
                continue;
            };
            if self.bearing(shooter, target).aspect == AttackAspect::Front
                && self.bearing(target, shooter).aspect == AttackAspect::Front
            {
                let factors = self.damage_factors(board, shooter, target, CombatKind::AttackMove);
                engagement.shot.damage = Self::apply_damage(&factors, shooter, target, 0.5);
            }
        }
    }

    /// An ambushing field gun fires first against an opposing tank ambush.
    fn field_gun_interceptions(&self, board: &Scenario) -> Vec<Engagement> {
        board
            .units
            .iter()
            .filter(|gun| {
                gun.kind() == UnitKind::FieldGun && self.ambushers.contains(&gun.unit_id())
            })
            .filter_map(|gun| {
                board
                    .units
                    .iter()
                    .filter(|tank| {
                        tank.kind() == UnitKind::Tank
                            && self.ambushers.contains(&tank.unit_id())
                            && !self
                                .deferred_targets
                                .get(&gun.unit_id())
                                .is_some_and(|targets| targets.contains(&tank.unit_id()))
                            && self.ambush_contact(board, tank, gun).is_some()
                    })
                    .filter_map(|tank| self.ambush_contact(board, gun, tank))
                    .min_by_key(DirectContact::priority)
            })
            .filter_map(|contact| self.direct_engagement(board, contact, CombatKind::Ambush))
            .collect()
    }

    /// Check movement arrivals and physical encounters against the settled board.
    pub fn engage_contacts(
        &mut self,
        board: &mut Scenario,
        stopped: &mut BTreeSet<UnitId>,
        frames: &mut Vec<TurnFrame>,
        contacts: &[AttackContact],
        arrived: &BTreeSet<UnitId>,
        next_attack_step: impl Fn(UnitId) -> Option<Coordinate>,
    ) {
        let interceptions = self.field_gun_interceptions(board);
        self.volley(board, &interceptions, frames);
        let mut attacks = BTreeMap::new();
        for &contact in contacts {
            if !attacks.contains_key(&contact.shooter)
                && let Some(attack) = self.attack_move_contact(board, contact)
            {
                attacks.insert(contact.shooter, attack);
            }
        }
        let eligible: Vec<_> = board
            .units
            .iter()
            .filter(|unit| self.ambushers.contains(&unit.unit_id()))
            .flat_map(|shooter| {
                board
                    .units
                    .iter()
                    .filter_map(|target| {
                        // An attempted attack can trigger an ambush through concealment.
                        // Only firing reveals the attacker in playback.
                        if attacks.contains_key(&target.unit_id()) {
                            self.ambush_candidate(shooter, target)
                        } else {
                            self.ambush_contact(board, shooter, target)
                        }
                    })
                    .collect::<Vec<_>>()
            })
            .collect();
        // An initial target can leave on its first step. A covered arrival or a
        // direct attack exposes it now, even if it never left the firing area.
        for (shooter, targets) in &mut self.deferred_targets {
            targets.retain(|target| {
                !arrived.contains(target)
                    && !attacks.contains_key(target)
                    && eligible.iter().any(|engagement| {
                        engagement.shooter == *shooter && engagement.target == *target
                    })
            });
        }
        let ambushes: Vec<_> = self
            .ambushers
            .iter()
            .filter_map(|shooter| {
                eligible
                    .iter()
                    .copied()
                    .filter(|contact| {
                        contact.shooter == *shooter
                            && !self
                                .deferred_targets
                                .get(shooter)
                                .is_some_and(|targets| targets.contains(&contact.target))
                    })
                    .min_by_key(DirectContact::priority)
            })
            .collect();
        for ambush in &ambushes {
            let mover = ambush.target;
            // Resolve the charge at the cleared approach square. A mover still
            // passing through an ally must settle its position before contact.
            if !stopped.contains(&mover)
                && !attacks.contains_key(&mover)
                && next_attack_step(mover) == Some(ambush.origin)
                && !board.units.iter().any(|unit| {
                    unit.unit_id() != mover
                        && unit.is_alive()
                        && unit.board_position() == Some(ambush.destination)
                })
                && let Some(reply) =
                    self.attack_move_contact(board, AttackContact::frontal(mover, ambush.shooter))
            {
                attacks.insert(mover, reply);
            }
        }

        // Choose every reply before checking mutual fire, even when several
        // ambushers cover the same approach.
        stopped.extend(ambushes.iter().map(|ambush| ambush.target));
        let (covering, simultaneous): (Vec<_>, Vec<_>) = ambushes.into_iter().partition(|ambush| {
            attacks
                .get(&ambush.target)
                .is_some_and(|attack| attack.target != ambush.shooter)
        });
        let first: Vec<_> = covering
            .into_iter()
            .filter_map(|contact| self.direct_engagement(board, contact, CombatKind::Ambush))
            .collect();
        self.volley(board, &first, frames);

        // Only surviving pairs fire, using health after the covering shots.
        let mut exchange: Vec<_> = attacks
            .into_values()
            .filter_map(|contact| self.direct_engagement(board, contact, CombatKind::AttackMove))
            .collect();
        self.reduce_frontal_exchanges(board, &mut exchange);
        exchange.extend(
            simultaneous
                .into_iter()
                .filter_map(|contact| self.direct_engagement(board, contact, CombatKind::Ambush)),
        );
        exchange.sort_by_key(|engagement| (engagement.shooter, engagement.target));
        stopped.extend(exchange.iter().map(|engagement| engagement.target));
        self.volley(board, &exchange, frames);
        stopped.extend(
            board
                .units
                .iter()
                .filter(|unit| !unit.is_alive())
                .map(Unit::unit_id),
        );
    }

    /// After movement and transport, initial contacts still in the line are vulnerable.
    pub fn finish(
        &mut self,
        board: &mut Scenario,
        stopped: &mut BTreeSet<UnitId>,
        frames: &mut Vec<TurnFrame>,
    ) {
        self.deferred_targets.clear();
        self.engage(board, stopped, frames);
        self.bombard(board, frames);
    }

    /// All surviving guns fire together after transport. Empty tiles still spend ammunition.
    fn bombard(&mut self, board: &mut Scenario, frames: &mut Vec<TurnFrame>) {
        let mut engagements = Vec::new();
        let mut misses = Vec::new();
        let mut impacts = Vec::new();
        for (id, destination) in &self.indirect_targets {
            let Some(shooter) = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == *id && self.can_fire(unit))
            else {
                continue;
            };
            let Some(origin) = shooter.board_position() else {
                continue;
            };
            impacts.push(IndirectImpact {
                building: None,
                attacker: Some(IndirectFireAttacker {
                    unit: theater_participant(shooter),
                    health: shooter.hit_points(),
                }),
                player_number: shooter.player_number(),
                destination: *destination,
                target: None,
            });
            if let Some(target) = board
                .units
                .iter()
                .find(|unit| unit.is_alive() && unit.board_position() == Some(*destination))
            {
                engagements.push(Engagement {
                    shooter: *id,
                    target: target.unit_id(),
                    shot: Shot {
                        kind: CombatKind::IndirectFire,
                        origin,
                        destination: *destination,
                        damage: self.damage(board, shooter, target, CombatKind::IndirectFire),
                        flank_bonus: self.flank_bonus(shooter, target, CombatKind::IndirectFire),
                        ambush_bonus: AmbushBonus::None,
                        attacker: theater_participant(shooter),
                        target: theater_participant(target),
                        attacker_health: CombatHealth {
                            before: shooter.hit_points(),
                            after: shooter.hit_points(),
                        },
                        target_health: CombatHealth {
                            before: target.hit_points(),
                            after: target.hit_points(),
                        },
                    },
                });
            } else {
                misses.push(ShellLaunch {
                    shooter: *id,
                    origin,
                    destination: *destination,
                });
            }
        }
        // A shell hits infrastructure independently of any unit sharing its tile.
        // Freight is deliberately unaffected, and a destroyed building has no blast radius.
        for impact in &mut impacts {
            if let Some(building) = board.buildings.iter_mut().find(|building| {
                building.position == impact.destination && !building.is_destroyed()
            }) {
                let before = building.hit_points();
                building.take_structural_hit();
                impact.building = Some(BuildingImpact {
                    kind: building.kind,
                    owner: building.owner,
                    before,
                    after: building.hit_points(),
                });
                if let Some(gun) = impact.gun_revealed_by_building_hit() {
                    self.firing_reveals.insert(gun.unit_id());
                }
            }
        }
        for launch in &misses {
            self.fire(board, *launch);
        }
        let volley_frame = frames.len();
        self.volley(board, &engagements, frames);
        if engagements.is_empty() && !misses.is_empty() {
            frames.push(TurnFrame {
                losses: Vec::new(),
                sabotages: Vec::new(),
                departures: Vec::new(),
                collisions: Vec::new(),
                indirect_impacts: Vec::new(),
                buildings: board.buildings.clone(),
                supply_crates: board.supply_crates.clone(),
                units: self.frame_units(&board.units),
                visible_tiles: Vec::new(),
                duration_ms: 450,
                shots: Vec::new(),
            });
            frames.push(TurnFrame {
                losses: Vec::new(),
                sabotages: Vec::new(),
                departures: Vec::new(),
                collisions: Vec::new(),
                indirect_impacts: Vec::new(),
                buildings: board.buildings.clone(),
                supply_crates: board.supply_crates.clone(),
                units: self.frame_units(&board.units),
                visible_tiles: Vec::new(),
                duration_ms: 1400,
                shots: Vec::new(),
            });
        }
        if let Some(frame) = frames.get_mut(volley_frame) {
            for impact in &mut impacts {
                impact.target = frame
                    .shots
                    .iter()
                    .find(|shot| {
                        shot.destination == impact.destination
                            && impact.attacker.as_ref().is_some_and(|attacker| {
                                attacker.unit.unit_id() == shot.attacker.unit_id()
                            })
                    })
                    .map(|shot| IndirectFireTarget {
                        unit: shot.target.clone(),
                        health: shot.target_health,
                    });
            }
            frame.indirect_impacts = impacts;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map::{Map, Terrain},
        movement_resolution,
        player_number::PlayerNumber,
        scenario::Building,
        test_support::{FixtureValue, TestResult},
        turns::TurnResolution,
    };

    /// Combat tests can prepare a stationary participant as an attack mover without
    /// fabricating a structurally invalid accepted movement order.
    #[derive(Clone)]
    struct CombatFixture {
        unit_id: UnitId,
        path: Vec<Coordinate>,
        action: CombatAction,
    }

    fn prepare_fixture(board: &mut Scenario, fixtures: &[CombatFixture]) -> Combat {
        let plans: Vec<_> = fixtures
            .iter()
            .map(|fixture| CombatPlan {
                unit_id: fixture.unit_id,
                action: fixture.action,
            })
            .collect();
        Combat::prepare_plans(board, &plans)
    }

    fn resolve_fixture_movement(
        scenario: &Scenario,
        fixtures: &[CombatFixture],
        turn: i32,
    ) -> TestResult<movement_resolution::MovementResolution> {
        use crate::unit_order::{ArrivalFacing, Journey, Route};
        let orders = fixtures
            .iter()
            .map(|fixture| {
                let position = *fixture.path.first().ok_or("combat fixture has no origin")?;
                let action = match fixture.action {
                    CombatAction::Unprepared => {
                        return UnitOrder::movement(fixture.unit_id, fixture.path.clone());
                    }
                    CombatAction::DigIn => OrderAction::DigIn(position),
                    CombatAction::Ambush(direction) => OrderAction::Ambush {
                        position,
                        direction,
                    },
                    CombatAction::StandGround(direction) => OrderAction::StandGround {
                        position,
                        direction,
                    },
                    CombatAction::AttackMove => OrderAction::AttackMove {
                        journey: Journey::Moving(Route::new(fixture.path.clone())?),
                        facing: ArrivalFacing::AlongRoute,
                    },
                    CombatAction::IndirectFire(target) => {
                        OrderAction::IndirectFire { position, target }
                    }
                };
                Ok(UnitOrder {
                    unit_id: fixture.unit_id,
                    action,
                })
            })
            .collect::<Result<Vec<_>, &'static str>>()?;
        Ok(movement_resolution::resolve(scenario, &orders, turn)?)
    }

    fn fixture(
        kind: UnitKind,
        enemy_kind: UnitKind,
        enemy: Coordinate,
    ) -> TestResult<(Scenario, Vec<CombatFixture>)> {
        let mut scenario = Scenario::armored_combat_fixture().fixture()?;
        let shooter = scenario
            .units
            .iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player1 && unit.kind() == kind)
            .cloned()
            .fixture()?;
        let target = scenario
            .units
            .iter()
            .find(|unit| unit.player_number() == PlayerNumber::Player2 && unit.kind() == enemy_kind)
            .cloned()
            .fixture()?;
        scenario.units = vec![shooter, target];
        scenario.map = Map::new(9, 9, Terrain::Plain, BTreeMap::new()).fixture()?;
        scenario.units[0].move_to(Coordinate::new(3, 3));
        scenario.units[1].move_to(enemy);
        let orders = scenario
            .units
            .iter()
            .enumerate()
            .map(|(index, unit)| CombatFixture {
                unit_id: unit.unit_id(),
                action: if index == 0 {
                    CombatAction::Ambush(Direction::East)
                } else {
                    CombatAction::Unprepared
                },
                path: vec![if index == 0 {
                    Coordinate::new(3, 3)
                } else {
                    enemy
                }],
            })
            .collect();
        Ok((scenario, orders))
    }

    fn resolve_completed_movement(
        scenario: &Scenario,
        orders: &[CombatFixture],
        turn: i32,
    ) -> TestResult<movement_resolution::MovementResolution> {
        let mut result = resolve_fixture_movement(scenario, orders, turn)?;
        result
            .combat
            .finish(&mut result.board, &mut result.stopped, &mut result.frames);
        Ok(result)
    }

    fn shots(result: &movement_resolution::MovementResolution) -> Vec<&Shot> {
        result
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .collect()
    }

    #[test]
    fn full_strength_ready_tanks_destroy_ready_infantry_with_negligible_losses() -> TestResult<()> {
        for terrain in [Terrain::Plain, Terrain::Hills] {
            for attack_move in [false, true] {
                let (mut board, mut orders) =
                    fixture(UnitKind::Tank, UnitKind::Infantry, Coordinate::new(4, 3))?;
                board.map = Map::new(9, 9, terrain, BTreeMap::new()).fixture()?;
                let infantry = orders.get_mut(1).fixture()?;
                if attack_move {
                    infantry.action = CombatAction::AttackMove;
                    infantry.path.push(Coordinate::new(3, 3));
                } else {
                    infantry.action = CombatAction::Ambush(Direction::West);
                }
                let result = resolve_completed_movement(&board, &orders, 1)?;
                let units = &result.frames.last().fixture()?.units;
                assert_eq!(units.first().fixture()?.hit_points().current(), 15);
                assert_eq!(units.get(1).fixture()?.hit_points().current(), 0);
                let hits = shots(&result);
                assert_eq!(hits.len(), 2);
                let infantry_hit = hits
                    .iter()
                    .find(|shot| shot.attacker.kind() == UnitKind::Infantry)
                    .fixture()?;
                assert_eq!(infantry_hit.damage, 1);
                let tank_hit = hits
                    .iter()
                    .find(|shot| shot.attacker.kind() == UnitKind::Tank)
                    .fixture()?;
                assert_eq!(tank_hit.damage, 16);
            }
        }
        Ok(())
    }

    #[test]
    fn friendly_city_cover_reduces_attack_move_damage_before_the_cap() -> TestResult<()> {
        let position = Coordinate::new(4, 3);
        for (attacker, defender, expected) in [
            (UnitKind::Infantry, UnitKind::Infantry, 5),
            (UnitKind::Tank, UnitKind::Tank, 6),
            (UnitKind::Tank, UnitKind::Infantry, 15),
            (UnitKind::Infantry, UnitKind::FieldGun, 16),
            (UnitKind::Infantry, UnitKind::Truck, 16),
        ] {
            let (mut board, mut orders) = fixture(attacker, defender, position)?;
            board.buildings = vec![Building::new(
                BuildingKind::City,
                position,
                Some(PlayerNumber::Player2),
            )];
            let advance = orders.first_mut().fixture()?;
            advance.action = CombatAction::AttackMove;
            advance.path.push(position);
            if defender != UnitKind::Truck {
                orders.get_mut(1).fixture()?.action = CombatAction::StandGround(Direction::West);
            }
            let result = resolve_completed_movement(&board, &orders, 1)?;
            let hits = shots(&result);
            let hit = hits.first().fixture()?;
            assert_eq!(hit.damage, expected, "{attacker:?} against {defender:?}");
            assert_eq!(hit.target_health.after.current(), 16 - expected);
        }
        Ok(())
    }

    #[test]
    fn only_friendly_occupants_receive_city_cover_in_addition_to_terrain() -> TestResult<()> {
        let position = Coordinate::new(4, 3);
        let (mut board, orders) = fixture(UnitKind::Infantry, UnitKind::Infantry, position)?;
        board.map = Map::new(9, 9, Terrain::Hills, BTreeMap::new()).fixture()?;
        let owner = PlayerNumber::Player2;
        for (tile, player, expected) in [
            (position, owner, 9),
            (position, owner.opponent(), 12),
            (Coordinate::new(4, 4), owner, 12),
        ] {
            board.buildings = vec![Building::new(BuildingKind::City, tile, Some(player))];
            let result = resolve_completed_movement(&board, &orders, 1)?;
            assert_eq!(shots(&result).first().fixture()?.damage, expected);
        }
        Ok(())
    }

    #[test]
    fn city_cover_lasts_through_the_volley_that_destroys_the_city() -> TestResult<()> {
        let position = Coordinate::new(4, 3);
        let (mut board, mut orders) = fixture(UnitKind::FieldGun, UnitKind::Infantry, position)?;
        let mut city = Building::new(BuildingKind::City, position, Some(PlayerNumber::Player2));
        city.take_structural_hit();
        city.take_structural_hit();
        board.buildings = vec![city];
        orders.first_mut().fixture()?.action = CombatAction::IndirectFire(position);
        orders.get_mut(1).fixture()?.action = CombatAction::StandGround(Direction::West);

        let first = resolve_completed_movement(&board, &orders, 1)?;
        assert!(first.board.buildings.first().fixture()?.is_destroyed());
        assert_eq!(shots(&first).first().fixture()?.damage, 14);
        assert_eq!(
            first.board.units.get(1).fixture()?.hit_points().current(),
            2
        );

        let second = resolve_completed_movement(&first.board, &orders, 2)?;
        assert_eq!(shots(&second).first().fixture()?.damage, 16);
        Ok(())
    }

    #[test]
    fn intact_fortresses_protect_each_occupant_from_every_attack_kind() -> TestResult<()> {
        for target_kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::FieldGun,
            UnitKind::Truck,
        ] {
            for attack in [
                CombatKind::Ambush,
                CombatKind::AttackMove,
                CombatKind::IndirectFire,
            ] {
                let position = Coordinate::new(4, 3);
                let (mut board, orders) = fixture(UnitKind::FieldGun, target_kind, position)?;
                board.buildings.clear();
                let combat = prepare_fixture(&mut board, &orders);
                let damage = |board: &Scenario| -> TestResult<i32> {
                    Ok(combat.damage(
                        board,
                        board.units.first().fixture()?,
                        board.units.get(1).fixture()?,
                        attack,
                    ))
                };
                let exposed = damage(&board)?;
                board
                    .buildings
                    .push(Building::new(BuildingKind::Fortress, position, None));
                assert_eq!(damage(&board)?, 4, "{target_kind:?} {attack:?}");
                board.buildings.first_mut().fixture()?.position = Coordinate::new(4, 4);
                assert_eq!(
                    damage(&board)?,
                    exposed,
                    "adjacent units receive no protection"
                );
                board.buildings.first_mut().fixture()?.position = position;
                board.buildings.first_mut().fixture()?.sabotage();
                assert_eq!(
                    damage(&board)?,
                    exposed,
                    "destroyed fortresses provide no protection"
                );
            }
        }
        Ok(())
    }

    #[test]
    fn a_fortress_protects_during_its_last_shell_hit_but_not_the_next_volley() -> TestResult<()> {
        let position = Coordinate::new(4, 3);
        let (mut board, mut orders) = fixture(UnitKind::FieldGun, UnitKind::Infantry, position)?;
        board.buildings = vec![Building {
            damage: 7,
            ..Building::new(BuildingKind::Fortress, position, None)
        }];
        orders.first_mut().fixture()?.action = CombatAction::IndirectFire(position);
        let mut frames = Vec::new();
        prepare_fixture(&mut board, &orders).bombard(&mut board, &mut frames);
        assert!(board.buildings.first().fixture()?.is_destroyed());
        assert_eq!(board.units.get(1).fixture()?.hit_points().current(), 12);
        assert_eq!(
            frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .next()
                .fixture()?
                .damage,
            4
        );
        let impact = frames
            .iter()
            .flat_map(|frame| &frame.indirect_impacts)
            .next()
            .fixture()?
            .building
            .as_ref()
            .fixture()?;
        assert_eq!(impact.before.current, 1);
        assert_eq!(impact.after.current, 0);
        frames.clear();
        prepare_fixture(&mut board, &orders).bombard(&mut board, &mut frames);
        assert_eq!(
            frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .next()
                .fixture()?
                .damage,
            16
        );
        assert!(!board.units.get(1).fixture()?.is_alive());
        Ok(())
    }

    #[test]
    fn fortress_cover_stacks_with_entrenchment_and_keeps_the_minimum_hit() -> TestResult<()> {
        let position = Coordinate::new(4, 3);
        let (mut board, orders) = fixture(UnitKind::Infantry, UnitKind::Infantry, position)?;
        board.buildings = vec![Building::new(BuildingKind::Fortress, position, None)];
        let combat = prepare_fixture(&mut board, &orders);
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            4
        );
        board.units.get_mut(1).fixture()?.dig_in();
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            1
        );
        board.buildings.first_mut().fixture()?.sabotage();
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            2
        );
        Ok(())
    }

    #[test]
    fn infantry_matchup_rewards_attacks_on_unready_infantry() -> TestResult<()> {
        for (terrain, defense, health, expected) in [
            (Terrain::Plain, CombatAction::Unprepared, 16, 14),
            (Terrain::Hills, CombatAction::Unprepared, 16, 12),
            (Terrain::Forest, CombatAction::Unprepared, 16, 12),
            (
                Terrain::Plain,
                CombatAction::StandGround(Direction::West),
                16,
                7,
            ),
            (
                Terrain::Hills,
                CombatAction::StandGround(Direction::West),
                16,
                6,
            ),
            (
                Terrain::Forest,
                CombatAction::StandGround(Direction::West),
                16,
                6,
            ),
            (Terrain::Plain, CombatAction::Unprepared, 8, 4),
            (
                Terrain::Plain,
                CombatAction::StandGround(Direction::West),
                8,
                2,
            ),
        ] {
            let (mut board, mut orders) = fixture(
                UnitKind::Infantry,
                UnitKind::Infantry,
                Coordinate::new(4, 3),
            )?;
            board.map = Map::new(9, 9, terrain, BTreeMap::new()).fixture()?;
            board.units.first_mut().fixture()?.rotate(Direction::East);
            board.units.first_mut().fixture()?.take_damage(16 - health);
            board.units.get_mut(1).fixture()?.rotate(Direction::West);
            orders[0].action = CombatAction::Unprepared;
            orders[0].action = CombatAction::AttackMove;
            orders[1].action = defense;
            let attacker = board.units.first().fixture()?.unit_id();
            let defender = board.units.get(1).fixture()?.unit_id();
            let mut combat = prepare_fixture(&mut board, &orders);
            let mut frames = Vec::new();
            combat.engage_contacts(
                &mut board,
                &mut BTreeSet::new(),
                &mut frames,
                &[AttackContact::frontal(attacker, defender)],
                &BTreeSet::new(),
                |_| None,
            );
            let shots: Vec<_> = frames.iter().flat_map(|frame| &frame.shots).collect();
            assert_eq!(shots.len(), 1);
            assert_eq!(shots.first().fixture()?.damage, expected);
            assert_eq!(
                board.units.get(1).fixture()?.hit_points().current(),
                16 - expected
            );
        }
        Ok(())
    }

    #[test]
    fn entrenchment_protects_against_every_weapon() -> TestResult<()> {
        for (kind, combat_kind, expected) in [
            (UnitKind::Infantry, CombatKind::AttackMove, 1),
            (UnitKind::FieldGun, CombatKind::Ambush, 1),
            (UnitKind::FieldGun, CombatKind::IndirectFire, 1),
            (UnitKind::Tank, CombatKind::AttackMove, 12),
        ] {
            let (mut board, mut orders) = fixture(kind, UnitKind::Infantry, Coordinate::new(4, 3))?;
            board.units.get_mut(1).fixture()?.rotate(Direction::West);
            board.units.get_mut(1).fixture()?.dig_in();
            orders.get_mut(1).fixture()?.action = CombatAction::StandGround(Direction::West);
            let combat = prepare_fixture(&mut board, &orders);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    combat_kind
                ),
                expected
            );
        }
        Ok(())
    }

    #[test]
    fn tank_trench_protection_applies_after_the_cap_and_before_rounding() -> TestResult<()> {
        for attack in [CombatKind::AttackMove, CombatKind::Ambush] {
            for defense in [
                CombatAction::Unprepared,
                CombatAction::StandGround(Direction::West),
                CombatAction::StandGround(Direction::North),
                CombatAction::StandGround(Direction::East),
                CombatAction::AttackMove,
            ] {
                for terrain in [Terrain::Plain, Terrain::Hills, Terrain::Forest] {
                    for (fortress, expected) in [(false, 12), (true, 3)] {
                        let position = Coordinate::new(4, 3);
                        let (mut board, mut orders) =
                            fixture(UnitKind::Tank, UnitKind::Infantry, position)?;
                        board.map = Map::new(9, 9, terrain, BTreeMap::new()).fixture()?;
                        board.units.get_mut(1).fixture()?.dig_in();
                        orders.get_mut(1).fixture()?.action = defense;
                        board.buildings = if fortress {
                            vec![Building::new(BuildingKind::Fortress, position, None)]
                        } else {
                            Vec::new()
                        };
                        let combat = prepare_fixture(&mut board, &orders);
                        let calculation = combat.damage_calculation(
                            &board,
                            board.units.first().fixture()?,
                            board.units.get(1).fixture()?,
                            attack,
                        );
                        assert_eq!(calculation.factors.entrenchment, 0.75);
                        assert_eq!(calculation.damage, expected);
                    }
                }
            }
        }
        // Below the cap, a half-health tank's 5-damage hit becomes 3.75,
        // rounded once to 4. Very weak hits still deal the minimum 1 HP.
        for (health, expected) in [(8, 4), (1, 1)] {
            let (mut board, mut orders) =
                fixture(UnitKind::Tank, UnitKind::Infantry, Coordinate::new(4, 3))?;
            board.units.first_mut().fixture()?.take_damage(16 - health);
            let target = board.units.get_mut(1).fixture()?;
            target.rotate(Direction::West);
            target.dig_in();
            orders.get_mut(1).fixture()?.action = CombatAction::StandGround(Direction::West);
            let combat = prepare_fixture(&mut board, &orders);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::AttackMove,
                ),
                expected,
            );
        }
        Ok(())
    }

    #[test]
    fn full_health_entrenched_infantry_survive_a_tank_volley() -> TestResult<()> {
        let (mut board, mut orders) =
            fixture(UnitKind::Tank, UnitKind::Infantry, Coordinate::new(4, 3))?;
        board.units.get_mut(1).fixture()?.dig_in();
        orders.get_mut(1).fixture()?.action = CombatAction::Ambush(Direction::West);
        let result = resolve_completed_movement(&board, &orders, 1)?;
        assert_eq!(
            result.board.units.first().fixture()?.hit_points().current(),
            15
        );
        assert_eq!(
            result.board.units.get(1).fixture()?.hit_points().current(),
            4
        );
        let hits = shots(&result);
        let tank_hit = hits
            .iter()
            .find(|shot| shot.attacker.kind() == UnitKind::Tank)
            .fixture()?;
        assert_eq!(tank_hit.damage, 12);
        Ok(())
    }

    #[test]
    fn entrenched_infantry_win_a_comparable_infantry_exchange() -> TestResult<()> {
        let (mut board, mut orders) = fixture(
            UnitKind::Infantry,
            UnitKind::Infantry,
            Coordinate::new(4, 3),
        )?;
        board.units.first_mut().fixture()?.rotate(Direction::East);
        board.units.get_mut(1).fixture()?.dig_in();
        orders.get_mut(1).fixture()?.action = CombatAction::Ambush(Direction::West);
        let resolved = resolve_completed_movement(&board, &orders, 1)?;
        let units = &resolved.frames.last().fixture()?.units;
        assert_eq!(units.first().fixture()?.hit_points().current(), 9);
        assert_eq!(units.get(1).fixture()?.hit_points().current(), 15);
        Ok(())
    }

    #[test]
    fn only_successfully_traveled_movement_removes_entrenchment() -> TestResult<()> {
        let (mut board, mut orders) = fixture(
            UnitKind::Infantry,
            UnitKind::Infantry,
            Coordinate::new(4, 3),
        )?;
        board.units.first_mut().fixture()?.dig_in();
        let id = board.units.first().fixture()?.unit_id();
        orders.first_mut().fixture()?.action = CombatAction::Unprepared;
        orders
            .first_mut()
            .fixture()?
            .path
            .push(Coordinate::new(4, 3));
        let blocked = resolve_fixture_movement(&board, &orders, 1)?;
        assert!(blocked.stopped.contains(&id));
        assert_eq!(
            blocked
                .frames
                .last()
                .fixture()?
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?
                .entrenchment(),
            Entrenchment::Entrenched
        );
        orders.first_mut().fixture()?.path = vec![Coordinate::new(3, 3), Coordinate::new(3, 4)];
        let moved = resolve_fixture_movement(&board, &orders, 1)?;
        assert_eq!(
            moved
                .frames
                .last()
                .fixture()?
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .fixture()?
                .entrenchment(),
            Entrenchment::Exposed
        );
        Ok(())
    }

    #[test]
    fn digging_in_is_vulnerable_and_never_initiates_fire() -> TestResult<()> {
        let (mut board, mut orders) = fixture(
            UnitKind::Infantry,
            UnitKind::Infantry,
            Coordinate::new(4, 3),
        )?;
        orders.get_mut(1).fixture()?.action = CombatAction::DigIn;
        let mut combat = prepare_fixture(&mut board, &orders);
        assert_eq!(
            board.units.get(1).fixture()?.entrenchment(),
            Entrenchment::Exposed
        );
        assert_eq!(board.units.get(1).fixture()?.supplies().current(), 188);
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::AttackMove
            ),
            14
        );
        let mut frames = Vec::new();
        combat.finish(&mut board, &mut BTreeSet::new(), &mut frames);
        assert!(!combat.has_firing_reveal(board.units.get(1).fixture()?.unit_id()));
        Ok(())
    }

    #[test]
    fn infantry_examples_show_readiness_cover_flanking_and_health() -> TestResult<()> {
        let (mut board, mut orders) =
            fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 3))?;
        let combat = prepare_fixture(&mut board, &orders);
        for (direction, expected) in [
            (Direction::West, 16),
            (Direction::North, 16),
            (Direction::East, 16),
        ] {
            board.units.get_mut(1).fixture()?.rotate(direction);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::AttackMove
                ),
                expected
            );
        }
        board.units.get_mut(1).fixture()?.rotate(Direction::West);
        board.map = Map::new(9, 9, Terrain::Hills, BTreeMap::new()).fixture()?;
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::AttackMove
            ),
            14
        );
        board.map = Map::new(9, 9, Terrain::Plain, BTreeMap::new()).fixture()?;
        for (loss, expected) in [(4, 9), (4, 4), (4, 1)] {
            board.units.first_mut().fixture()?.take_damage(loss);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::AttackMove
                ),
                expected
            );
        }
        orders.get_mut(1).fixture()?.action = CombatAction::Ambush(Direction::West);
        let (mut board, _) = fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 3))?;
        let combat = prepare_fixture(&mut board, &orders);
        board.map = Map::new(9, 9, Terrain::Hills, BTreeMap::new()).fixture()?;
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::AttackMove
            ),
            1
        );
        let (mut board, orders) =
            fixture(UnitKind::Infantry, UnitKind::Truck, Coordinate::new(4, 3))?;
        let combat = prepare_fixture(&mut board, &orders);
        board.map = Map::new(9, 9, Terrain::Hills, BTreeMap::new()).fixture()?;
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::AttackMove
            ),
            16
        );
        board.map = Map::new(9, 9, Terrain::Plain, BTreeMap::new()).fixture()?;
        board.units.first_mut().fixture()?.take_damage(8);
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::AttackMove
            ),
            7
        );
        Ok(())
    }

    #[test]
    fn ready_gun_also_preempts_an_opposing_tank_ambush() -> TestResult<()> {
        let (board, mut orders) =
            fixture(UnitKind::FieldGun, UnitKind::Tank, Coordinate::new(4, 3))?;
        orders.get_mut(1).fixture()?.action = CombatAction::Ambush(Direction::West);
        let result = resolve_completed_movement(&board, &orders, 1)?;
        let shots = shots(&result);
        assert_eq!(shots.len(), 1);
        assert_eq!(shots.first().fixture()?.attacker.kind(), UnitKind::FieldGun);
        assert_eq!(shots.first().fixture()?.target_health.after.current(), 0);
        assert_eq!(shots.first().fixture()?.attacker_health.after.current(), 16);
        Ok(())
    }

    #[test]
    fn stationary_gun_return_fire_can_share_a_volley_with_an_unrelated_exchange() -> TestResult<()>
    {
        let (mut board, mut orders) =
            fixture(UnitKind::FieldGun, UnitKind::Tank, Coordinate::new(4, 3))?;
        board.units.first_mut().fixture()?.take_damage(8);
        orders.get_mut(1).fixture()?.action = CombatAction::Ambush(Direction::West);
        let (other, mut other_orders) = fixture(
            UnitKind::Infantry,
            UnitKind::Infantry,
            Coordinate::new(4, 3),
        )?;
        other_orders.get_mut(1).fixture()?.action = CombatAction::Ambush(Direction::West);
        for ((mut unit, mut order), position) in other
            .units
            .into_iter()
            .zip(other_orders)
            .zip([Coordinate::new(3, 6), Coordinate::new(4, 6)])
        {
            unit.move_to(position);
            order.path = vec![position];
            board.units.push(unit);
            orders.push(order);
        }
        let result = resolve_completed_movement(&board, &orders, 1)?;
        let volleys: Vec<_> = result
            .frames
            .iter()
            .filter(|frame| !frame.shots.is_empty())
            .collect();
        assert_eq!(volleys.len(), 2);
        let opening = volleys.first().fixture()?;
        let returning = volleys.get(1).fixture()?;
        assert_eq!(opening.shots.len(), 1);
        assert_eq!(returning.shots.len(), 3);
        let gun_shot = opening.shots.first().fixture()?;
        let tank_shot = returning
            .shots
            .iter()
            .find(|shot| shot.attacker.kind() == UnitKind::Tank)
            .fixture()?;
        assert_eq!(gun_shot.damage, 5);
        assert_eq!(tank_shot.attacker_health.before.current(), 11);
        assert_eq!(tank_shot.damage, 16);
        assert_eq!(tank_shot.target_health.after.current(), 0);
        for unit in &returning.units {
            let initial = board
                .units
                .iter()
                .find(|initial| initial.unit_id() == unit.unit_id())
                .fixture()?;
            assert_eq!(unit.board_position(), initial.board_position());
            assert_eq!(
                unit.supplies().current(),
                initial.supplies().current()
                    - rules(unit.kind()).readiness_cost
                    - rules(unit.kind()).shot_cost
            );
        }
        for shot in shots(&result) {
            assert!(shot.attacker.resources().is_none());
            assert!(shot.target.resources().is_none());
        }
        Ok(())
    }

    #[test]
    fn tank_charging_an_adjacent_ready_gun_fires_in_the_same_volley() -> TestResult<()> {
        let (board, mut orders) =
            fixture(UnitKind::FieldGun, UnitKind::Tank, Coordinate::new(4, 3))?;
        orders.get_mut(1).fixture()?.action = CombatAction::AttackMove;
        orders
            .get_mut(1)
            .fixture()?
            .path
            .push(Coordinate::new(3, 3));
        let result = resolve_completed_movement(&board, &orders, 1)?;
        let volley = result
            .frames
            .iter()
            .find(|frame| !frame.shots.is_empty())
            .fixture()?;
        assert_eq!(volley.shots.len(), 2);
        let ambush = volley
            .shots
            .iter()
            .find(|shot| shot.kind == CombatKind::Ambush)
            .fixture()?;
        assert_eq!(ambush.target_health.after.current(), 0);
        assert_eq!(ambush.attacker_health.after.current(), 0);
        assert_eq!(shots(&result).len(), 2);
        orders.reverse();
        let reversed = resolve_completed_movement(&board, &orders, 1)?;
        assert_eq!(result.paths, reversed.paths);
        assert_eq!(shots(&reversed).len(), 2);
        Ok(())
    }

    #[test]
    fn infantry_charging_from_inside_a_field_guns_ambush_is_hit_on_arrival() -> TestResult<()> {
        let (board, mut orders) = fixture(
            UnitKind::FieldGun,
            UnitKind::Infantry,
            Coordinate::new(6, 3),
        )?;
        let infantry = orders.get_mut(1).fixture()?;
        infantry.action = CombatAction::AttackMove;
        let covered = Coordinate::new(5, 3);
        infantry.path.extend([covered, Coordinate::new(4, 3)]);
        let result = resolve_fixture_movement(&board, &orders, 1)?;
        let hits = shots(&result);
        assert_eq!(hits.len(), 1);
        let hit = hits.first().fixture()?;
        assert_eq!(hit.kind, CombatKind::Ambush);
        assert_eq!(hit.destination, covered);
        assert_eq!(hit.target_health.after.current(), 0);
        assert_eq!(hit.attacker_health.after.current(), 16);
        Ok(())
    }

    #[test]
    fn stale_attack_contacts_require_cardinal_adjacency() -> TestResult<()> {
        for defender in [UnitKind::Infantry, UnitKind::FieldGun] {
            for position in [Coordinate::new(5, 3), Coordinate::new(4, 4)] {
                let (mut board, mut orders) = fixture(defender, UnitKind::Tank, position)?;
                orders.first_mut().fixture()?.action = CombatAction::Ambush(Direction::East);
                orders.get_mut(1).fixture()?.action = CombatAction::AttackMove;
                let tank_id = board.units.get(1).fixture()?.unit_id();
                let defender_id = board.units.first().fixture()?.unit_id();
                let mut combat = prepare_fixture(&mut board, &orders);
                let prepared = board.units.clone();
                let mut frames = Vec::new();
                combat.engage_contacts(
                    &mut board,
                    &mut BTreeSet::new(),
                    &mut frames,
                    &[AttackContact::frontal(tank_id, defender_id)],
                    &BTreeSet::new(),
                    |_| None,
                );
                assert!(frames.iter().all(|frame| frame.shots.is_empty()));
                assert_eq!(board.units, prepared);
            }
        }
        Ok(())
    }

    #[test]
    fn tank_and_field_gun_contact_depends_on_the_guns_readiness_and_firing_area() -> TestResult<()>
    {
        for (facing, ready, gun_fires) in [
            (Direction::East, true, true),
            (Direction::North, true, false),
            (Direction::West, true, false),
            (Direction::East, false, false),
        ] {
            let (mut board, mut orders) =
                fixture(UnitKind::FieldGun, UnitKind::Tank, Coordinate::new(4, 3))?;
            orders.first_mut().fixture()?.action = if ready {
                CombatAction::Ambush(facing)
            } else {
                CombatAction::Unprepared
            };
            orders.get_mut(1).fixture()?.action = CombatAction::AttackMove;
            let tank_id = board.units.get(1).fixture()?.unit_id();
            let gun_id = board.units.first().fixture()?.unit_id();
            let mut combat = prepare_fixture(&mut board, &orders);
            let mut frames = Vec::new();
            combat.engage_contacts(
                &mut board,
                &mut BTreeSet::new(),
                &mut frames,
                &[AttackContact::frontal(tank_id, gun_id)],
                &BTreeSet::new(),
                |_| None,
            );
            let shots: Vec<_> = frames.iter().flat_map(|frame| &frame.shots).collect();
            assert_eq!(shots.len(), if gun_fires { 2 } else { 1 });
            assert!(shots.iter().any(|shot| shot.kind == CombatKind::AttackMove));
            assert_eq!(
                board.units.get(1).fixture()?.hit_points().current(),
                if gun_fires { 0 } else { 16 }
            );
            assert_eq!(board.units.first().fixture()?.hit_points().current(), 0);
        }
        Ok(())
    }

    #[test]
    fn wounded_or_spent_field_guns_do_not_guarantee_victory_over_tanks() -> TestResult<()> {
        let (mut board, mut orders) =
            fixture(UnitKind::FieldGun, UnitKind::Tank, Coordinate::new(4, 3))?;
        board.units.first_mut().fixture()?.take_damage(8);
        orders.get_mut(1).fixture()?.action = CombatAction::AttackMove;
        let gun_id = board.units.first().fixture()?.unit_id();
        let tank_id = board.units.get(1).fixture()?.unit_id();
        let mut combat = prepare_fixture(&mut board, &orders);
        let mut frames = Vec::new();
        combat.engage_contacts(
            &mut board,
            &mut BTreeSet::new(),
            &mut frames,
            &[AttackContact::frontal(tank_id, gun_id)],
            &BTreeSet::new(),
            |_| None,
        );
        let shots = &frames.first().fixture()?.shots;
        assert_eq!(shots.len(), 2);
        let ambush = shots
            .iter()
            .find(|shot| shot.kind == CombatKind::Ambush)
            .fixture()?;
        assert_eq!(ambush.damage, 5);
        let charge = shots
            .iter()
            .find(|shot| shot.kind == CombatKind::AttackMove)
            .fixture()?;
        assert_eq!(charge.attacker_health.before.current(), 16);
        assert_eq!(charge.damage, 16);
        assert_eq!(board.units.first().fixture()?.hit_points().current(), 0);
        assert_eq!(board.units.get(1).fixture()?.hit_points().current(), 11);

        let (mut board, mut orders) =
            fixture(UnitKind::FieldGun, UnitKind::Tank, Coordinate::new(4, 3))?;
        orders.get_mut(1).fixture()?.action = CombatAction::AttackMove;
        let gun_id = board.units.first().fixture()?.unit_id();
        let tank_id = board.units.get(1).fixture()?.unit_id();
        let mut combat = prepare_fixture(&mut board, &orders);
        combat.fired.insert(gun_id);
        let mut frames = Vec::new();
        combat.engage_contacts(
            &mut board,
            &mut BTreeSet::new(),
            &mut frames,
            &[AttackContact::frontal(tank_id, gun_id)],
            &BTreeSet::new(),
            |_| None,
        );
        assert_eq!(frames.iter().flat_map(|frame| &frame.shots).count(), 1);
        assert_eq!(board.units.first().fixture()?.hit_points().current(), 0);
        Ok(())
    }

    #[test]
    fn infantry_contact_damage_against_field_guns_ignores_defensive_readiness() -> TestResult<()> {
        for terrain in [Terrain::Plain, Terrain::Hills, Terrain::Forest] {
            for defense in [
                CombatAction::Unprepared,
                CombatAction::StandGround(Direction::West),
                CombatAction::Ambush(Direction::West),
            ] {
                let (mut board, mut orders) = fixture(
                    UnitKind::Infantry,
                    UnitKind::FieldGun,
                    Coordinate::new(4, 3),
                )?;
                board.map = Map::new(9, 9, terrain, BTreeMap::new()).fixture()?;
                board.units.first_mut().fixture()?.rotate(Direction::East);
                board.units.get_mut(1).fixture()?.rotate(Direction::West);
                orders[0].action = CombatAction::Unprepared;
                orders[0].action = CombatAction::AttackMove;
                orders[1].action = defense;
                let mut combat = prepare_fixture(&mut board, &orders);
                let infantry_id = board.units.first().fixture()?.unit_id();
                let gun_id = board.units.get(1).fixture()?.unit_id();
                let mut frames = Vec::new();
                combat.engage_contacts(
                    &mut board,
                    &mut BTreeSet::new(),
                    &mut frames,
                    &[AttackContact::frontal(infantry_id, gun_id)],
                    &BTreeSet::new(),
                    |_| None,
                );
                let hit = frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .find(|shot| shot.attacker.unit_id() == infantry_id)
                    .fixture()?;
                let expected = 16;
                assert_eq!(hit.damage, expected);
                assert_eq!(hit.target_health.after.current(), 16 - expected);
                assert_eq!(board.units.get(1).fixture()?.is_alive(), expected < 16);
            }
        }
        Ok(())
    }

    #[test]
    fn field_gun_preparation_never_reduces_incoming_damage_from_any_direction() -> TestResult<()> {
        for facing in [Direction::West, Direction::North, Direction::East] {
            for defense in [
                CombatAction::Unprepared,
                CombatAction::StandGround(facing),
                CombatAction::Ambush(facing),
                CombatAction::IndirectFire(Coordinate::new(3, 3)),
            ] {
                let (mut board, mut orders) = fixture(
                    UnitKind::Infantry,
                    UnitKind::FieldGun,
                    Coordinate::new(4, 3),
                )?;
                board.units.first_mut().fixture()?.take_damage(8);
                board.units.get_mut(1).fixture()?.rotate(facing);
                orders[1].action = defense;
                let combat = prepare_fixture(&mut board, &orders);
                // Below the damage cap so a defensive reduction cannot be hidden.
                assert_eq!(
                    combat.damage(
                        &board,
                        board.units.first().fixture()?,
                        board.units.get(1).fixture()?,
                        CombatKind::AttackMove,
                    ),
                    6
                );
            }
        }
        Ok(())
    }

    #[test]
    fn infantry_field_gun_damage_table_includes_health_and_cover() -> TestResult<()> {
        for (health, open_damage, covered_damage) in [
            (16, 16, 16),
            (15, 16, 16),
            (14, 16, 16),
            (13, 16, 13),
            (12, 14, 11),
            (11, 11, 10),
            (10, 9, 8),
            (9, 8, 6),
            (8, 6, 5),
            (7, 5, 4),
            (6, 3, 3),
            (5, 2, 2),
            (4, 2, 1),
            (3, 1, 1),
            (2, 1, 1),
            (1, 1, 1),
        ] {
            for (terrain, expected) in [
                (Terrain::Plain, open_damage),
                (Terrain::Hills, covered_damage),
                (Terrain::Forest, covered_damage),
            ] {
                let (mut board, mut orders) = fixture(
                    UnitKind::Infantry,
                    UnitKind::FieldGun,
                    Coordinate::new(4, 3),
                )?;
                board.map = Map::new(9, 9, terrain, BTreeMap::new()).fixture()?;
                board.units.first_mut().fixture()?.take_damage(16 - health);
                orders[1].action = CombatAction::Ambush(Direction::West);
                let combat = prepare_fixture(&mut board, &orders);
                for kind in [CombatKind::Ambush, CombatKind::AttackMove] {
                    assert_eq!(
                        combat.damage(
                            &board,
                            board.units.first().fixture()?,
                            board.units.get(1).fixture()?,
                            kind,
                        ),
                        expected
                    );
                }
            }
        }
        Ok(())
    }

    #[test]
    fn weapon_matchups_punish_trucks_unready_tanks_and_exposed_infantry() -> TestResult<()> {
        for (attacker, defender, expected) in [
            (UnitKind::Infantry, UnitKind::Truck, 16),
            (UnitKind::Tank, UnitKind::Truck, 16),
            (UnitKind::FieldGun, UnitKind::Truck, 16),
            (UnitKind::Infantry, UnitKind::Tank, 16),
            (UnitKind::Tank, UnitKind::Infantry, 16),
            (UnitKind::Tank, UnitKind::FieldGun, 16),
            (UnitKind::FieldGun, UnitKind::Infantry, 16),
            (UnitKind::FieldGun, UnitKind::Tank, 16),
            (UnitKind::FieldGun, UnitKind::FieldGun, 16),
        ] {
            let (mut board, orders) = fixture(attacker, defender, Coordinate::new(4, 3))?;
            let combat = prepare_fixture(&mut board, &orders);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::Ambush
                ),
                expected
            );
        }
        let (mut board, mut orders) =
            fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 3))?;
        orders[1].action = CombatAction::Ambush(Direction::West);
        let combat = prepare_fixture(&mut board, &orders);
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            1
        );
        Ok(())
    }

    #[test]
    fn health_disadvantage_reduces_firepower_quadratically() -> TestResult<()> {
        for (lost_health, expected) in [(0, 16), (4, 9), (8, 4), (12, 1), (16, 0)] {
            let (mut board, orders) =
                fixture(UnitKind::Tank, UnitKind::Tank, Coordinate::new(4, 3))?;
            board.units.first_mut().fixture()?.take_damage(lost_health);
            let combat = prepare_fixture(&mut board, &orders);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::Ambush
                ),
                expected
            );
        }
        Ok(())
    }

    #[test]
    fn damage_scales_with_relative_health_for_every_attack_kind() -> TestResult<()> {
        for kind in [
            CombatKind::Ambush,
            CombatKind::AttackMove,
            CombatKind::IndirectFire,
        ] {
            for (attacker_hp, target_hp, expected) in [
                (16, 16, 15),
                (8, 8, 15),
                (5, 5, 15),
                (5, 2, 15),
                (5, 10, 4),
                (4, 8, 4),
                (8, 16, 4),
                (2, 8, 1),
                (1, 16, 1),
                (0, 5, 0),
            ] {
                let (mut board, mut orders) =
                    fixture(UnitKind::FieldGun, UnitKind::Tank, Coordinate::new(4, 3))?;
                board.map = Map::new(9, 9, Terrain::Hills, BTreeMap::new()).fixture()?;
                orders.get_mut(1).fixture()?.action = CombatAction::StandGround(Direction::West);
                board
                    .units
                    .first_mut()
                    .fixture()?
                    .take_damage(16 - attacker_hp);
                board
                    .units
                    .get_mut(1)
                    .fixture()?
                    .take_damage(16 - target_hp);
                let combat = prepare_fixture(&mut board, &orders);
                assert_eq!(
                    combat.damage(
                        &board,
                        board.units.first().fixture()?,
                        board.units.get(1).fixture()?,
                        kind,
                    ),
                    expected,
                    "{kind:?}: {attacker_hp} HP against {target_hp} HP",
                );
            }
        }
        Ok(())
    }

    #[test]
    fn equally_wounded_tanks_ambush_at_full_power_simultaneously() -> TestResult<()> {
        for health in [16, 8, 5, 1] {
            let (mut board, mut orders) =
                fixture(UnitKind::Tank, UnitKind::Tank, Coordinate::new(4, 3))?;
            for unit in &mut board.units {
                unit.take_damage(16 - health);
            }
            orders.get_mut(1).fixture()?.action = CombatAction::Ambush(Direction::West);
            let result = resolve_completed_movement(&board, &orders, 1)?;
            let shots = shots(&result);
            assert_eq!(shots.len(), 2);
            for shot in shots {
                assert_eq!(shot.damage, 8);
                assert_eq!(shot.attacker_health.before.current(), health);
                assert_eq!(shot.attacker_health.after.current(), (health - 8).max(0));
                assert_eq!(shot.target_health.after.current(), (health - 8).max(0));
            }
        }
        Ok(())
    }

    #[test]
    fn facing_and_terrain_modify_damage_without_granting_visibility() -> TestResult<()> {
        let (mut board, orders) = fixture(UnitKind::Tank, UnitKind::Tank, Coordinate::new(4, 3))?;
        let combat = prepare_fixture(&mut board, &orders);
        for (direction, expected) in [
            (Direction::West, 16),
            (Direction::North, 16),
            (Direction::East, 16),
        ] {
            board.units.get_mut(1).fixture()?.rotate(direction);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::Ambush
                ),
                expected
            );
        }
        let mut combat = combat;
        combat
            .ambushers
            .insert(board.units.get(1).fixture()?.unit_id());
        for (direction, expected) in [
            (Direction::West, 8),
            (Direction::North, 12),
            (Direction::East, 16),
        ] {
            board.units.get_mut(1).fixture()?.rotate(direction);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::Ambush
                ),
                expected
            );
        }
        combat
            .ambushers
            .remove(&board.units.get(1).fixture()?.unit_id());
        board.units.get_mut(1).fixture()?.rotate(Direction::West);
        for (direction, expected) in [
            (Direction::East, 16),
            (Direction::North, 14),
            (Direction::West, 11),
        ] {
            board.units.first_mut().fixture()?.rotate(direction);
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::AttackMove
                ),
                expected
            );
        }
        board.units.first_mut().fixture()?.rotate(Direction::East);
        for terrain in [Terrain::Hills, Terrain::Forest] {
            board.map = Map::new(
                9,
                9,
                Terrain::Plain,
                BTreeMap::from([(Coordinate::new(4, 3), terrain)]),
            )
            .fixture()?;
            assert_eq!(
                combat.damage(
                    &board,
                    board.units.first().fixture()?,
                    board.units.get(1).fixture()?,
                    CombatKind::AttackMove
                ),
                14
            );
        }
        Ok(())
    }

    #[test]
    fn direct_fire_uses_readiness_and_facing_damage_factors() -> TestResult<()> {
        for target_kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::FieldGun,
            UnitKind::Truck,
        ] {
            for prepared in [false, true] {
                let (mut board, mut orders) =
                    fixture(UnitKind::Tank, target_kind, Coordinate::new(4, 3))?;
                // Keep hits below the cap so each multiplier remains observable.
                board.units.first_mut().fixture()?.take_damage(8);
                if prepared {
                    orders.get_mut(1).fixture()?.action =
                        CombatAction::StandGround(Direction::West);
                }
                let combat = prepare_fixture(&mut board, &orders);
                let expected_damage = match (target_kind, prepared) {
                    (UnitKind::Infantry, true) => [5, 8, 10],
                    (UnitKind::Infantry, false) => [10, 10, 10],
                    (UnitKind::Tank, true) => [2, 3, 4],
                    (UnitKind::Tank, false) => [4, 4, 4],
                    (UnitKind::FieldGun, _) => [8, 8, 8],
                    (UnitKind::Truck, _) => [14, 14, 14],
                };
                for (direction, expected) in [Direction::West, Direction::North, Direction::East]
                    .into_iter()
                    .zip(expected_damage)
                {
                    board.units.get_mut(1).fixture()?.rotate(direction);
                    for kind in [CombatKind::Ambush, CombatKind::AttackMove] {
                        assert_eq!(
                            combat.damage(
                                &board,
                                board.units.first().fixture()?,
                                board.units.get(1).fixture()?,
                                kind,
                            ),
                            expected,
                            "{target_kind:?}, prepared={prepared}, {direction:?}, {kind:?}",
                        );
                    }
                }
            }
        }
        Ok(())
    }

    #[test]
    fn indirect_fire_ignores_both_facings_and_never_records_a_flank_bonus() -> TestResult<()> {
        let directions = [
            Direction::North,
            Direction::East,
            Direction::South,
            Direction::West,
        ];
        for target_kind in [UnitKind::Infantry, UnitKind::Tank] {
            for prepared in [false, true] {
                for (terrain, ready_damage, unready_damage) in [
                    (Terrain::Plain, 5, 9),
                    (Terrain::Hills, 4, 8),
                    (Terrain::Forest, 4, 8),
                ] {
                    for shooter_direction in directions {
                        for target_direction in directions {
                            let position = Coordinate::new(4, 3);
                            let (mut board, mut orders) =
                                fixture(UnitKind::FieldGun, target_kind, position)?;
                            board.map = Map::new(9, 9, terrain, BTreeMap::new()).fixture()?;
                            // Wound the gun so facing bonuses would not be hidden by the cap.
                            board.units.first_mut().fixture()?.take_damage(8);
                            board.units.first_mut().fixture()?.rotate(shooter_direction);
                            board.units.get_mut(1).fixture()?.rotate(target_direction);
                            orders.first_mut().fixture()?.action =
                                CombatAction::IndirectFire(position);
                            if prepared {
                                orders.get_mut(1).fixture()?.action =
                                    CombatAction::StandGround(target_direction);
                            }
                            let mut frames = Vec::new();
                            prepare_fixture(&mut board, &orders).bombard(&mut board, &mut frames);
                            let hits: Vec<_> =
                                frames.iter().flat_map(|frame| &frame.shots).collect();
                            assert_eq!(hits.len(), 1);
                            let hit = hits.first().fixture()?;
                            let expected = if prepared {
                                ready_damage
                            } else {
                                unready_damage
                            };
                            assert_eq!(hit.kind, CombatKind::IndirectFire);
                            assert_eq!(
                                hit.damage, expected,
                                "{target_kind:?}, prepared={prepared}, {terrain:?}, {shooter_direction:?}, {target_direction:?}"
                            );
                            assert_eq!(hit.target_health.after.current(), 16 - expected);
                            assert!(!hit.flank_bonus);
                        }
                    }
                }
            }
        }
        Ok(())
    }

    #[test]
    fn shot_flank_bonus_requires_ready_defense_and_a_side_or_rear_hit() -> TestResult<()> {
        for kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::FieldGun,
            UnitKind::Truck,
        ] {
            for (action, prepared) in [
                (CombatAction::Unprepared, false),
                (CombatAction::AttackMove, true),
                (CombatAction::Ambush(Direction::West), true),
                (CombatAction::StandGround(Direction::West), true),
            ] {
                let (mut board, mut orders) =
                    fixture(UnitKind::Infantry, kind, Coordinate::new(4, 3))?;
                let target_order = orders.get_mut(1).fixture()?;
                target_order.action = action;
                let mut combat = prepare_fixture(&mut board, &orders);
                // Attack movers retain their defense after spending their shot.
                if let CombatAction::AttackMove = action {
                    combat.fired.insert(board.units.get(1).fixture()?.unit_id());
                }
                for direction in [Direction::West, Direction::North, Direction::East] {
                    board.units.get_mut(1).fixture()?.rotate(direction);
                    let shooter = board.units.first().fixture()?;
                    let target = board.units.get(1).fixture()?;
                    let contact = combat.ambush_contact(&board, shooter, target).fixture()?;
                    let engagement = combat
                        .direct_engagement(&board, contact, CombatKind::Ambush)
                        .fixture()?;
                    let can_defend = match kind {
                        UnitKind::Infantry | UnitKind::Tank => true,
                        UnitKind::FieldGun | UnitKind::Truck => false,
                    };
                    assert_eq!(
                        engagement.shot.flank_bonus,
                        prepared && can_defend && direction != Direction::West,
                        "{kind:?}, {action:?}, {direction:?}"
                    );
                }
            }
        }
        Ok(())
    }

    #[test]
    fn shot_flank_bonus_round_trips_and_older_shots_default_to_no_cue() -> TestResult<()> {
        let (mut board, mut orders) =
            fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 3))?;
        orders.get_mut(1).fixture()?.action = CombatAction::StandGround(Direction::North);
        let combat = prepare_fixture(&mut board, &orders);
        let contact = combat
            .ambush_contact(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
            )
            .fixture()?;
        let shot = combat
            .direct_engagement(&board, contact, CombatKind::Ambush)
            .fixture()?
            .shot;
        let mut recorded = serde_json::to_value(&shot)?;
        let decoded = serde_json::from_value::<Shot>(recorded.clone())?;
        assert!(decoded.flank_bonus);
        assert_eq!(decoded.ambush_bonus, AmbushBonus::SuperAmbush);
        recorded.as_object_mut().fixture()?.remove("flank_bonus");
        recorded.as_object_mut().fixture()?.remove("ambush_bonus");
        let legacy = serde_json::from_value::<Shot>(recorded)?;
        assert!(!legacy.flank_bonus);
        assert_eq!(legacy.ambush_bonus, AmbushBonus::None);
        Ok(())
    }

    #[test]
    fn infantry_ambushes_hurt_ready_tanks_only_from_the_flank_or_rear() -> TestResult<()> {
        for action in [
            CombatAction::AttackMove,
            CombatAction::Ambush(Direction::West),
            CombatAction::StandGround(Direction::West),
        ] {
            let (mut board, mut orders) =
                fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 3))?;
            let tank_order = orders.get_mut(1).fixture()?;
            tank_order.action = action;
            let combat = prepare_fixture(&mut board, &orders);
            for (direction, ambush_damage, contact_damage) in [
                (Direction::West, 1, 1),
                (Direction::North, 8, 2),
                (Direction::East, 10, 2),
            ] {
                board.units.get_mut(1).fixture()?.rotate(direction);
                let infantry = board.units.first().fixture()?;
                let tank = board.units.get(1).fixture()?;
                assert_eq!(
                    combat.damage(&board, infantry, tank, CombatKind::Ambush),
                    ambush_damage
                );
                assert_eq!(
                    combat.damage(&board, infantry, tank, CombatKind::AttackMove),
                    contact_damage
                );
            }
        }
        Ok(())
    }

    #[test]
    fn infantry_flank_ambushes_retain_cover_health_and_readiness_factors() -> TestResult<()> {
        for (terrain, health_loss, expected) in [
            (Terrain::Plain, 0, 8),
            (Terrain::Hills, 0, 6),
            (Terrain::Forest, 0, 6),
            (Terrain::Plain, 8, 2),
        ] {
            let (mut board, mut orders) =
                fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 3))?;
            orders.get_mut(1).fixture()?.action = CombatAction::AttackMove;
            board.map = Map::new(9, 9, terrain, BTreeMap::new()).fixture()?;
            board.units.first_mut().fixture()?.take_damage(health_loss);
            let mut combat = prepare_fixture(&mut board, &orders);
            board.units.get_mut(1).fixture()?.rotate(Direction::North);
            let infantry = board.units.first().fixture()?;
            let tank = board.units.get(1).fixture()?;
            assert_eq!(
                combat.damage(&board, infantry, tank, CombatKind::Ambush),
                expected
            );
            // Spending its shot does not remove an attack mover's defensive readiness.
            combat.fired.insert(tank.unit_id());
            assert_eq!(
                combat.damage(&board, infantry, tank, CombatKind::Ambush),
                expected
            );
        }

        let (mut board, mut orders) =
            fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 3))?;
        orders.get_mut(1).fixture()?.action = CombatAction::AttackMove;
        let combat = prepare_fixture(&mut board, &orders);
        let tank = board.units.get_mut(1).fixture()?;
        tank.rotate(Direction::North);
        let firing_supplies = tank.supplies().current() - tank.supplies().upkeep_per_turn();
        tank.spend_supplies(firing_supplies);
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            16
        );
        Ok(())
    }

    #[test]
    fn ambushers_have_a_small_bonus_against_battle_ready_attack_movers() -> TestResult<()> {
        let (mut board, mut orders) =
            fixture(UnitKind::Tank, UnitKind::Tank, Coordinate::new(4, 3))?;
        orders[1].action = CombatAction::AttackMove;
        let mut combat = prepare_fixture(&mut board, &orders);
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            9
        );
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::AttackMove
            ),
            8
        );
        combat.fired.insert(board.units.get(1).fixture()?.unit_id());
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            9
        );
        // An attack order without firing supplies cannot provide battle readiness.
        combat.fired.clear();
        board.units.get_mut(1).fixture()?.spend_supplies(124);
        assert_eq!(
            combat.damage(
                &board,
                board.units.first().fixture()?,
                board.units.get(1).fixture()?,
                CombatKind::Ambush
            ),
            16
        );
        Ok(())
    }

    #[test]
    fn directional_ranges_include_forward_squares_and_field_gun_cross_arms() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
            for (position, expected) in [
                (Coordinate::new(4, 3), true),
                (Coordinate::new(5, 3), kind != UnitKind::Infantry),
                (Coordinate::new(6, 3), kind == UnitKind::FieldGun),
                (Coordinate::new(7, 3), false),
                (Coordinate::new(5, 2), kind == UnitKind::FieldGun),
                (Coordinate::new(5, 4), kind == UnitKind::FieldGun),
                (Coordinate::new(6, 4), false),
                (Coordinate::new(3, 4), false),
                (Coordinate::new(2, 3), false),
                (Coordinate::new(4, 4), false),
            ] {
                let (mut scenario, orders) = fixture(kind, UnitKind::Truck, position)?;
                if kind == UnitKind::Tank {
                    // An allied observer supplies sight beyond a tank's own one-tile radius.
                    let mut observer = Scenario::combined_arms_fixture()
                        .fixture()?
                        .units
                        .into_iter()
                        .find(|unit| {
                            unit.kind() == UnitKind::Infantry
                                && unit.player_number() == PlayerNumber::Player1
                        })
                        .fixture()?;
                    observer.move_to(Coordinate::new(3, 2));
                    scenario.units.push(observer);
                }
                let result = resolve_completed_movement(&scenario, &orders, 1)?;
                assert_eq!(
                    !shots(&result).is_empty(),
                    expected,
                    "{kind:?} at {position:?}"
                );
                let final_unit = result.frames.last().fixture()?.units.first().fixture()?;
                assert_eq!(
                    final_unit.supplies().current(),
                    scenario.units[0].supplies().current()
                        - rules(kind).readiness_cost
                        - if expected { rules(kind).shot_cost } else { 0 }
                );
            }
        }
        Ok(())
    }

    #[test]
    fn field_gun_cross_rotates_with_facing() -> TestResult<()> {
        for direction in [
            Direction::North,
            Direction::East,
            Direction::South,
            Direction::West,
        ] {
            for (forward, sideways, expected) in [
                (1i32, 0i32, true),
                (2, 0, true),
                (3, 0, true),
                (2, -1, true),
                (2, 1, true),
                (1, 1, false),
                (3, 1, false),
                (2, 2, false),
                (0, 1, false),
                (-1, 0, false),
                (4, 0, false),
            ] {
                let (dx, dy) = match direction {
                    Direction::North => (sideways, -forward),
                    Direction::East => (forward, sideways),
                    Direction::South => (sideways, forward),
                    Direction::West => (-forward, sideways),
                };
                let position = Coordinate::new(u16::try_from(4 + dx)?, u16::try_from(4 + dy)?);
                let (mut scenario, mut orders) =
                    fixture(UnitKind::FieldGun, UnitKind::Truck, position)?;
                scenario.units[0].move_to(Coordinate::new(4, 4));
                orders[0].path = vec![Coordinate::new(4, 4)];
                orders[0].action = CombatAction::Ambush(direction);
                let result = resolve_completed_movement(&scenario, &orders, 1)?;
                assert_eq!(
                    !shots(&result).is_empty(),
                    expected,
                    "{direction:?} at {position:?}"
                );
            }
        }
        Ok(())
    }

    #[test]
    fn initial_contacts_trigger_on_covered_arrival_or_at_turn_end() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
            let origin = Coordinate::new(4, 3);
            let covered = Coordinate::new(5, 3);
            let mut cases = vec![
                (Vec::new(), None, true),
                (
                    vec![Coordinate::new(4, 2), Coordinate::new(4, 1)],
                    None,
                    false,
                ),
            ];
            if kind != UnitKind::Infantry {
                cases.push((vec![covered, Coordinate::new(5, 2)], Some(covered), true));
            }
            for (route, arrival_hit, expected_shot) in cases {
                let (mut scenario, mut orders) = fixture(kind, UnitKind::Truck, origin)?;
                if kind == UnitKind::Tank {
                    // The covered arrival is beyond the tank's own sight.
                    let mut observer = Scenario::combined_arms_fixture()
                        .fixture()?
                        .units
                        .into_iter()
                        .find(|unit| {
                            unit.kind() == UnitKind::Truck
                                && unit.player_number() == PlayerNumber::Player1
                        })
                        .fixture()?;
                    let position = Coordinate::new(6, 3);
                    observer.move_to(position);
                    orders.push(CombatFixture {
                        unit_id: observer.unit_id(),
                        action: CombatAction::Unprepared,
                        path: vec![position],
                    });
                    scenario.units.push(observer);
                }
                let target = orders.get_mut(1).fixture()?;
                target.path.extend(route);
                let mut result = resolve_fixture_movement(&scenario, &orders, 1)?;
                let hits = shots(&result);
                assert_eq!(hits.len(), usize::from(arrival_hit.is_some()), "{kind:?}");
                if let Some(destination) = arrival_hit {
                    assert_eq!(hits.first().fixture()?.destination, destination);
                }
                let target = orders.get(1).fixture()?;
                let expected_path = if arrival_hit.is_some() {
                    &target.path[..2]
                } else {
                    &target.path
                };
                assert_eq!(result.paths.get(&target.unit_id).fixture()?, expected_path);
                result
                    .combat
                    .finish(&mut result.board, &mut result.stopped, &mut result.frames);
                assert_eq!(shots(&result).len(), usize::from(expected_shot), "{kind:?}");
            }
        }
        Ok(())
    }

    #[test]
    fn initial_contact_leaving_and_reentering_triggers_before_its_route_finishes() -> TestResult<()>
    {
        let (scenario, mut orders) =
            fixture(UnitKind::FieldGun, UnitKind::Truck, Coordinate::new(4, 3))?;
        orders[1].path.extend([
            Coordinate::new(4, 2),
            Coordinate::new(5, 2),
            Coordinate::new(5, 3),
            Coordinate::new(6, 3),
        ]);
        let result = resolve_fixture_movement(&scenario, &orders, 1)?;
        assert_eq!(shots(&result).len(), 1);
        assert_eq!(shots(&result)[0].destination, Coordinate::new(5, 2));
        assert_eq!(result.paths.get(&orders[1].unit_id).fixture()?.len(), 3);
        Ok(())
    }

    #[test]
    fn newcomer_triggers_even_with_a_nearer_initial_contact_and_consumes_the_only_shot()
    -> TestResult<()> {
        let (mut scenario, mut orders) =
            fixture(UnitKind::FieldGun, UnitKind::Truck, Coordinate::new(4, 3))?;
        let mut newcomer = Scenario::armored_combat_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| {
                unit.player_number() == PlayerNumber::Player2
                    && unit.kind() == UnitKind::Truck
                    && unit.unit_id() != scenario.units[1].unit_id()
            })
            .fixture()?;
        newcomer.move_to(Coordinate::new(5, 1));
        orders.push(CombatFixture {
            unit_id: newcomer.unit_id(),
            action: CombatAction::Unprepared,
            path: vec![
                Coordinate::new(5, 1),
                Coordinate::new(5, 2),
                Coordinate::new(5, 3),
            ],
        });
        scenario.units.push(newcomer);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        assert_eq!(shots(&result).len(), 1);
        assert_eq!(shots(&result)[0].destination, Coordinate::new(5, 2));
        assert_eq!(result.paths.get(&orders[2].unit_id).fixture()?.len(), 2);
        assert_eq!(
            result.frames.last().fixture()?.units[1]
                .hit_points()
                .current(),
            16
        );
        Ok(())
    }

    #[test]
    fn ambush_catches_a_crossing_unit_and_charges_only_successful_movement() -> TestResult<()> {
        let (scenario, mut orders) = fixture(
            UnitKind::Infantry,
            UnitKind::Infantry,
            Coordinate::new(4, 2),
        )?;
        orders[1]
            .path
            .extend([Coordinate::new(4, 3), Coordinate::new(4, 4)]);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        assert_eq!(result.paths.get(&orders[1].unit_id).fixture()?.len(), 2);
        assert_eq!(shots(&result).len(), 1);
        let units = &result.frames.last().fixture()?.units;
        assert_eq!(units[0].hit_points().current(), 16);
        assert_eq!(units[1].hit_points().current(), 2);
        assert_eq!(units[0].supplies().current(), 184);
        assert_eq!(units[1].supplies().current(), 179);
        assert!(
            result
                .frames
                .iter()
                .position(|frame| !frame.shots.is_empty())
                .fixture()?
                > 1
        );
        Ok(())
    }

    #[test]
    fn direct_attack_move_and_ambush_share_a_volley_on_adjacent_arrival() -> TestResult<()> {
        let (scenario, mut orders) =
            fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(5, 3))?;
        let tank = orders.get_mut(1).fixture()?;
        let tank_id = tank.unit_id;
        tank.action = CombatAction::AttackMove;
        let approach = Coordinate::new(4, 3);
        tank.path.extend([approach, Coordinate::new(3, 3)]);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        let volleys: Vec<_> = result
            .frames
            .iter()
            .filter(|frame| !frame.shots.is_empty())
            .collect();
        assert_eq!(volleys.len(), 1);
        let shots = &volleys.first().fixture()?.shots;
        assert_eq!(shots.len(), 2);
        let ambush = shots
            .iter()
            .find(|shot| shot.kind == CombatKind::Ambush)
            .fixture()?;
        assert_eq!(ambush.damage, 1);
        assert_eq!(ambush.ambush_bonus, AmbushBonus::Ambush);
        assert_eq!(ambush.target_health.after.current(), 15);
        let charge = shots
            .iter()
            .find(|shot| shot.kind == CombatKind::AttackMove)
            .fixture()?;
        assert_eq!(charge.origin, approach);
        assert_eq!(charge.ambush_bonus, AmbushBonus::None);
        assert_eq!(charge.attacker_health.before.current(), 16);
        assert_eq!(charge.target_health.after.current(), 0);
        assert_eq!(
            result.paths.get(&tank_id).fixture()?.last(),
            Some(&approach)
        );
        assert!(result.stopped.contains(&tank_id));
        Ok(())
    }

    #[test]
    fn staircase_heading_protects_both_forward_edges_from_the_first_arrival() -> TestResult<()> {
        let arrival = Coordinate::new(4, 4);
        for route in [
            [(3, 4), (4, 4), (4, 3), (5, 3)],
            [(4, 5), (4, 4), (5, 4), (5, 3)],
        ] {
            let path: Vec<_> = route
                .into_iter()
                .map(|(x, y)| Coordinate::new(x, y))
                .collect();
            for (shooter, direction, damage, flank_bonus) in [
                ((6, 4), Direction::West, 11, false),
                ((4, 2), Direction::South, 11, false),
                ((2, 4), Direction::East, 16, true),
                ((4, 6), Direction::North, 16, true),
            ] {
                let (mut scenario, mut orders) =
                    fixture(UnitKind::Tank, UnitKind::Tank, *path.first().fixture()?)?;
                let origin = Coordinate::new(shooter.0, shooter.1);
                scenario.map = Map::new(
                    9,
                    9,
                    Terrain::Plain,
                    BTreeMap::from([(origin, Terrain::Hills)]),
                )
                .fixture()?;
                scenario.units.first_mut().fixture()?.move_to(origin);
                let ambush = orders.first_mut().fixture()?;
                ambush.path = vec![origin];
                ambush.action = CombatAction::Ambush(direction);
                let mover = orders.get_mut(1).fixture()?;
                mover.path = path.clone();
                mover.action = CombatAction::AttackMove;

                let result = resolve_completed_movement(&scenario, &orders, 1)?;
                let hits = shots(&result);
                assert_eq!(hits.len(), 1);
                let hit = hits.first().fixture()?;
                assert_eq!(hit.destination, arrival);
                assert_eq!(hit.damage, damage);
                assert_eq!(hit.flank_bonus, flank_bonus);
                assert_eq!(hit.ambush_bonus, AmbushBonus::Ambush);
            }
        }
        Ok(())
    }

    #[test]
    fn north_to_west_corner_protects_both_forward_edges_at_the_turn() -> TestResult<()> {
        let start = Coordinate::new(4, 5);
        let corner = Coordinate::new(4, 4);
        let exit = Coordinate::new(3, 4);
        let west = Coordinate::new(2, 4);
        let (mut scenario, mut orders) = fixture(UnitKind::Tank, UnitKind::Tank, start)?;
        let mover = orders.get_mut(1).fixture()?;
        let mover_id = mover.unit_id;
        mover.action = CombatAction::AttackMove;
        mover.path = vec![start, corner, exit, west];
        let guard = orders.first_mut().fixture()?;
        guard.action = CombatAction::Unprepared;
        let result = resolve_fixture_movement(&scenario, &orders, 1)?;
        let front_at = |frame: &TurnFrame, position| {
            frame
                .units
                .iter()
                .find(|unit| unit.unit_id() == mover_id && unit.board_position() == Some(position))
                .and_then(Unit::combat_facing)
                .map(|facing| facing.directions())
        };
        for (position, expected) in [
            (
                start,
                vec![
                    vec![Direction::North],
                    vec![Direction::North, Direction::West],
                ],
            ),
            (
                corner,
                vec![
                    vec![Direction::North, Direction::West],
                    vec![Direction::West],
                ],
            ),
            (exit, vec![vec![Direction::West]]),
            (west, vec![vec![Direction::West]]),
        ] {
            let fronts: Vec<_> = result
                .frames
                .iter()
                .filter_map(|frame| front_at(frame, position))
                .collect();
            assert_eq!(fronts, expected);
        }

        orders.get_mut(1).fixture()?.path.pop();
        for (origin, direction, damage, flank_bonus) in [
            (Coordinate::new(4, 2), Direction::South, 11, false),
            (Coordinate::new(2, 4), Direction::East, 11, false),
            (Coordinate::new(4, 6), Direction::North, 16, true),
            (Coordinate::new(6, 4), Direction::West, 16, true),
        ] {
            scenario.map = Map::new(
                9,
                9,
                Terrain::Plain,
                BTreeMap::from([(origin, Terrain::Hills)]),
            )
            .fixture()?;
            scenario.units.first_mut().fixture()?.move_to(origin);
            let guard = orders.first_mut().fixture()?;
            guard.path = vec![origin];
            guard.action = CombatAction::Ambush(direction);
            let result = resolve_fixture_movement(&scenario, &orders, 1)?;
            let (before, hit_frame) = result
                .frames
                .iter()
                .zip(result.frames.iter().skip(1))
                .find(|(_, after)| after.shots.iter().any(|shot| shot.destination == corner))
                .fixture()?;
            assert_eq!(
                front_at(before, corner),
                Some(vec![Direction::North, Direction::West])
            );
            let hit = hit_frame
                .shots
                .iter()
                .find(|shot| shot.destination == corner)
                .fixture()?;
            assert_eq!(hit.damage, damage);
            assert_eq!(hit.flank_bonus, flank_bonus);
        }
        Ok(())
    }

    #[test]
    fn two_step_corner_records_three_equal_phases_before_final_facing() -> TestResult<()> {
        use crate::unit_order::{ArrivalFacing, Journey, Route};

        let start = Coordinate::new(4, 4);
        let corner = Coordinate::new(5, 4);
        let destination = Coordinate::new(5, 5);
        let target = Coordinate::new(6, 5);
        let (mut scenario, fixtures) = fixture(UnitKind::Infantry, UnitKind::Infantry, start)?;
        scenario.units.first_mut().fixture()?.move_to(target);
        let guard_id = fixtures.first().fixture()?.unit_id;
        let mover_id = fixtures.get(1).fixture()?.unit_id;
        let orders = [
            UnitOrder::hold(guard_id, target),
            UnitOrder {
                unit_id: mover_id,
                action: OrderAction::AttackMove {
                    journey: Journey::Moving(Route::new(vec![start, corner, destination])?),
                    facing: ArrivalFacing::Face(Direction::East),
                },
            },
        ];
        let result = movement_resolution::resolve(&scenario, &orders, 1)?;
        let mut elapsed_ms = 0;
        let mut fronts = Vec::new();
        for frame in result
            .frames
            .iter()
            .take_while(|frame| frame.shots.is_empty())
        {
            elapsed_ms += frame.duration_ms;
            let mover = frame
                .units
                .iter()
                .find(|unit| unit.unit_id() == mover_id)
                .fixture()?;
            fronts.push((
                elapsed_ms,
                mover.board_position().fixture()?,
                mover.combat_facing().fixture()?.directions(),
            ));
        }
        assert_eq!(
            fronts,
            [
                (0, start, vec![Direction::East]),
                (840, start, vec![Direction::South, Direction::East]),
                (1260, corner, vec![Direction::South, Direction::East]),
                (1680, corner, vec![Direction::South]),
                (2520, destination, vec![Direction::East]),
            ],
        );
        let shots = shots(&result);
        assert_eq!(shots.len(), 1);
        let opening = shots.first().fixture()?;
        assert_eq!(opening.kind, CombatKind::AttackMove);
        assert_eq!(opening.origin, destination);
        assert_eq!(opening.destination, target);
        Ok(())
    }

    #[test]
    fn only_the_current_attack_front_can_fire_at_corner_contacts() -> TestResult<()> {
        let start = Coordinate::new(4, 5);
        let corner = Coordinate::new(4, 4);
        let exit = Coordinate::new(3, 4);
        let approach = Coordinate::new(4, 3);
        let (mut scenario, mut orders) = fixture(UnitKind::Tank, UnitKind::Tank, start)?;
        // The forest gives the enemy time to approach while the mover is westbound.
        scenario.map = Map::new(
            9,
            9,
            Terrain::Plain,
            BTreeMap::from([(corner, Terrain::Hills), (exit, Terrain::Forest)]),
        )
        .fixture()?;
        let mover = orders.get_mut(1).fixture()?;
        mover.action = CombatAction::AttackMove;
        mover.path = vec![start, corner, exit];
        let mover_id = mover.unit_id;
        for (path, expected_front, returns_fire) in [
            (
                vec![approach, corner],
                vec![Direction::North, Direction::West],
                true,
            ),
            (
                vec![
                    Coordinate::new(4, 1),
                    Coordinate::new(4, 2),
                    approach,
                    corner,
                ],
                vec![Direction::West],
                false,
            ),
        ] {
            scenario
                .units
                .first_mut()
                .fixture()?
                .move_to(*path.first().fixture()?);
            let enemy = orders.first_mut().fixture()?;
            enemy.action = CombatAction::AttackMove;
            enemy.path = path;

            // The turning tank wins the corner on a simultaneous arrival.
            let result = resolve_fixture_movement(&scenario, &orders, 1)?;
            let (before, volley) = result
                .frames
                .iter()
                .zip(result.frames.iter().skip(1))
                .find(|(_, after)| !after.shots.is_empty())
                .fixture()?;
            let facing = before
                .units
                .iter()
                .find(|unit| unit.unit_id() == mover_id && unit.board_position() == Some(corner))
                .and_then(Unit::combat_facing)
                .fixture()?;
            assert_eq!(facing.directions(), expected_front);
            let hit = volley
                .shots
                .iter()
                .find(|shot| shot.origin == approach && shot.destination == corner)
                .fixture()?;
            assert_eq!(hit.kind, CombatKind::AttackMove);
            assert_eq!(hit.flank_bonus, !returns_fire);
            assert_eq!(
                volley
                    .shots
                    .iter()
                    .any(|shot| shot.origin == corner && shot.destination == approach),
                returns_fire,
            );
        }
        Ok(())
    }

    #[test]
    fn playback_records_opening_headings_and_only_reveals_visible_fronts() -> TestResult<()> {
        let forest = Coordinate::new(1, 4);
        let first_arrival = Coordinate::new(2, 4);
        let (mut scenario, mut orders) = fixture(UnitKind::Infantry, UnitKind::Tank, forest)?;
        scenario.map = Map::new(
            9,
            9,
            Terrain::Plain,
            BTreeMap::from([(forest, Terrain::Forest)]),
        )
        .fixture()?;
        let guard_position = Coordinate::new(4, 4);
        scenario
            .units
            .first_mut()
            .fixture()?
            .move_to(guard_position);
        let guard = orders.first_mut().fixture()?;
        guard.path = vec![guard_position];
        guard.action = CombatAction::StandGround(Direction::West);
        let guard_id = guard.unit_id;
        let mover = orders.get_mut(1).fixture()?;
        mover.path = vec![
            forest,
            first_arrival,
            Coordinate::new(2, 3),
            Coordinate::new(3, 3),
        ];
        mover.action = CombatAction::AttackMove;
        let mover_id = mover.unit_id;

        let result = resolve_fixture_movement(&scenario, &orders, 1)?;
        let opening = result.frames.first().fixture()?;
        let first_heading = opening
            .units
            .iter()
            .find(|unit| unit.unit_id() == mover_id)
            .and_then(Unit::combat_facing)
            .fixture()?;
        assert!(first_heading.attack_move());
        assert_eq!(
            first_heading.directions(),
            [Direction::North, Direction::East]
        );
        // Orders without an explicit final direction retain their staircase heading.
        let final_heading = result
            .frames
            .last()
            .fixture()?
            .units
            .iter()
            .find(|unit| unit.unit_id() == mover_id)
            .and_then(Unit::combat_facing);
        assert_eq!(final_heading, Some(first_heading));
        assert!(
            result
                .board
                .units
                .iter()
                .all(|unit| unit.combat_facing().is_none())
        );

        let resolution = TurnResolution {
            frames: result.frames,
            events: Vec::new(),
            reports: Vec::new(),
            turn_number: 1,
        };
        let visible = visibility::visible_tiles(&result.board, PlayerNumber::Player1);
        let projected = visibility::observed_resolution(
            &result.board,
            PlayerNumber::Player1,
            &visible,
            &resolution,
        );
        assert!(
            projected
                .frames
                .first()
                .fixture()?
                .units
                .iter()
                .all(|unit| unit.unit_id() != mover_id)
        );
        let frame = projected
            .frames
            .iter()
            .find(|frame| {
                frame.units.iter().any(|unit| {
                    unit.unit_id() == mover_id && unit.board_position() == Some(first_arrival)
                })
            })
            .fixture()?;
        let mover = frame
            .units
            .iter()
            .find(|unit| unit.unit_id() == mover_id)
            .fixture()?;
        assert_eq!(mover.combat_facing(), Some(first_heading));
        assert!(mover.resources().is_none());
        let guard = frame
            .units
            .iter()
            .find(|unit| unit.unit_id() == guard_id)
            .fixture()?;
        assert_eq!(
            guard.combat_facing(),
            Some(CombatFacing::StandGround(Direction::West))
        );

        let mut recorded = serde_json::to_value(mover)?;
        assert_eq!(
            serde_json::from_value::<Unit>(recorded.clone())?.combat_facing(),
            Some(first_heading)
        );
        recorded.as_object_mut().fixture()?.remove("combat_facing");
        assert!(
            serde_json::from_value::<Unit>(recorded)?
                .combat_facing()
                .is_none()
        );
        Ok(())
    }

    #[test]
    fn infantry_flank_ambush_stops_a_passing_tank_without_return_fire() -> TestResult<()> {
        let (scenario, mut orders) =
            fixture(UnitKind::Infantry, UnitKind::Tank, Coordinate::new(4, 2))?;
        let tank_order = orders.get_mut(1).fixture()?;
        tank_order.action = CombatAction::AttackMove;
        tank_order
            .path
            .extend([Coordinate::new(4, 3), Coordinate::new(4, 4)]);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        let hits = shots(&result);
        assert_eq!(hits.len(), 1);
        let hit = hits.first().fixture()?;
        assert_eq!(hit.kind, CombatKind::Ambush);
        assert_eq!(hit.damage, 8);
        assert_eq!(hit.ambush_bonus, AmbushBonus::SuperAmbush);
        let units = &result.frames.last().fixture()?.units;
        let infantry = units.first().fixture()?;
        let tank = units.get(1).fixture()?;
        assert_eq!(infantry.hit_points().current(), 16);
        assert_eq!(tank.hit_points().current(), 8);
        assert_eq!(tank.board_position(), Some(hit.destination));
        assert!(result.stopped.contains(&tank.unit_id()));
        Ok(())
    }

    #[test]
    fn ambush_ends_attack_move_at_the_hit_even_if_the_mover_survives() -> TestResult<()> {
        let start = Coordinate::new(4, 2);
        let crossing = Coordinate::new(4, 3);
        for initial_damage in [0, 8] {
            let (mut scenario, mut orders) = fixture(UnitKind::Tank, UnitKind::Tank, start)?;
            let tank = scenario.units.get_mut(1).fixture()?;
            tank.take_damage(initial_damage);
            let supplies = tank.supplies().current();
            let advance = orders.get_mut(1).fixture()?;
            advance.action = CombatAction::AttackMove;
            advance.path.extend([crossing, Coordinate::new(4, 4)]);
            let result = resolve_completed_movement(&scenario, &orders, 1)?;
            let target = result.frames.last().fixture()?.units.get(1).fixture()?;
            let survived = initial_damage == 0;
            assert_eq!(
                result.paths.get(&target.unit_id()).fixture()?,
                &[start, crossing]
            );
            assert!(result.stopped.contains(&target.unit_id()));
            assert_eq!(target.is_alive(), survived);
            assert_eq!(target.hit_points().current(), if survived { 2 } else { 0 });
            assert_eq!(target.fuel().fixture()?.current, 491);
            assert_eq!(
                target.supplies().current(),
                supplies - rules(target.kind()).readiness_cost
            );
            let hits = shots(&result);
            assert_eq!(hits.len(), 1);
            let hit = hits.first().fixture()?;
            assert_eq!(hit.kind, CombatKind::Ambush);
            assert_eq!(hit.destination, crossing);
        }
        Ok(())
    }

    #[test]
    fn ambushed_attack_mover_only_fires_on_later_frontal_contact() -> TestResult<()> {
        let (mut scenario, mut orders) =
            fixture(UnitKind::Tank, UnitKind::Tank, Coordinate::new(4, 2))?;
        let ambusher_id = orders.first().fixture()?.unit_id;
        let mut enemy = Scenario::armored_combat_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| {
                unit.player_number() == PlayerNumber::Player1
                    && unit.kind() == UnitKind::Tank
                    && unit.unit_id() != ambusher_id
            })
            .fixture()?;
        let crossing = Coordinate::new(4, 3);
        let destination = Coordinate::new(4, 4);
        let enemy_start = Coordinate::new(4, 5);
        enemy.move_to(enemy_start);
        let enemy_id = enemy.unit_id();
        scenario.units.push(enemy);
        let advance = orders.get_mut(1).fixture()?;
        let mover_id = advance.unit_id;
        advance.action = CombatAction::AttackMove;
        advance.path.extend([crossing, destination]);

        let stationary = resolve_completed_movement(&scenario, &orders, 1)?;
        let hits = shots(&stationary);
        assert_eq!(hits.len(), 1);
        assert_eq!(hits.first().fixture()?.kind, CombatKind::Ambush);

        // The same enemy now tries to enter the stopped mover's square from the front.
        orders.push(CombatFixture {
            unit_id: enemy_id,
            action: CombatAction::Unprepared,
            path: vec![enemy_start, destination, crossing],
        });
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        let hits = shots(&result);
        let [ambush, defense] = hits.as_slice() else {
            return Err("expected an ambush followed by a defensive shot".into());
        };
        assert_eq!(ambush.kind, CombatKind::Ambush);
        assert_eq!(defense.kind, CombatKind::AttackMove);
        assert_eq!(defense.origin, crossing);
        assert_eq!(defense.attacker.unit_id(), mover_id);
        assert_eq!(defense.target.unit_id(), enemy_id);
        assert_eq!(defense.attacker_health.before.current(), 2);
        assert_eq!(defense.target_health.after.current(), 15);
        assert!(result.stopped.contains(&mover_id));
        let mover = result.frames.last().fixture()?.units.get(1).fixture()?;
        assert_eq!(mover.supplies().current(), 96);
        assert_eq!(mover.fuel().fixture()?.current, 491);
        Ok(())
    }

    #[test]
    fn tank_entering_an_ambush_takes_one_hit_without_return_fire() -> TestResult<()> {
        let (mut scenario, mut orders) =
            fixture(UnitKind::Tank, UnitKind::Tank, Coordinate::new(4, 2))?;
        scenario.units.first_mut().fixture()?.take_damage(2);
        orders[1]
            .path
            .extend([Coordinate::new(4, 3), Coordinate::new(4, 4)]);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        let feedback = result
            .frames
            .iter()
            .skip_while(|frame| frame.shots.is_empty())
            .nth(1)
            .fixture()?;
        assert_eq!(feedback.duration_ms, 600);
        let units = &result.frames.last().fixture()?.units;
        assert_eq!(shots(&result).len(), 1);
        assert_eq!(shots(&result)[0].origin, Coordinate::new(3, 3));
        assert_eq!(shots(&result)[0].destination, Coordinate::new(4, 3));
        assert_eq!(shots(&result)[0].damage, 12);
        assert_eq!(shots(&result)[0].attacker_health.before.current(), 14);
        assert_eq!(shots(&result)[0].attacker_health.after.current(), 14);
        assert_eq!(shots(&result)[0].target_health.before.current(), 16);
        assert_eq!(shots(&result)[0].target_health.after.current(), 4);
        assert_eq!(units[0].hit_points().current(), 14);
        assert_eq!(units[1].hit_points().current(), 4);
        assert_eq!(units[0].supplies().current(), 96);
        assert_eq!(
            units[1].supplies().current(),
            scenario.units[1].supplies().current()
        );
        assert_eq!(units[1].direction(), Some(Direction::South));
        assert_eq!(units[1].fuel().fixture()?.current, 491);
        assert_eq!(
            result.paths.get(&orders[1].unit_id).fixture()?,
            &vec![Coordinate::new(4, 2), Coordinate::new(4, 3)]
        );
        Ok(())
    }

    #[test]
    fn stand_ground_pays_readiness_without_initiating_combat() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
            let (mut board, mut orders) = fixture(kind, UnitKind::Tank, Coordinate::new(4, 3))?;
            orders[0].action = CombatAction::StandGround(Direction::East);
            board.units[0].rotate(Direction::South);
            let supplies = board.units[0].supplies().current();
            let mut combat = prepare_fixture(&mut board, &orders);
            let mut frames = Vec::new();
            combat.engage(&mut board, &mut BTreeSet::new(), &mut frames);
            combat.finish(&mut board, &mut BTreeSet::new(), &mut frames);
            assert!(frames.iter().all(|frame| frame.shots.is_empty()));
            assert_eq!(
                board.units[0].supplies().current(),
                supplies - rules(kind).readiness_cost
            );
            assert_eq!(board.units[0].direction(), Some(Direction::East));
        }
        Ok(())
    }

    #[test]
    fn stand_ground_defends_like_ambush_without_return_fire_or_interception() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
            for enemy_kind in [UnitKind::Infantry, UnitKind::Tank] {
                let (mut board, mut orders) = fixture(kind, enemy_kind, Coordinate::new(4, 3))?;
                board.units[0].rotate(Direction::East);
                board.units[1].rotate(Direction::West);
                orders[0].action = CombatAction::StandGround(Direction::East);
                orders[1].action = CombatAction::AttackMove;
                let mut prepared = board.clone();
                let combat = prepare_fixture(&mut prepared, &orders);
                let damage = combat.damage(
                    &prepared,
                    &prepared.units[1],
                    &prepared.units[0],
                    CombatKind::AttackMove,
                );
                let mut ambush_board = board.clone();
                orders[0].action = CombatAction::Ambush(Direction::East);
                let ambush = prepare_fixture(&mut ambush_board, &orders);
                assert_eq!(
                    damage,
                    ambush.damage(
                        &ambush_board,
                        &ambush_board.units[1],
                        &ambush_board.units[0],
                        CombatKind::AttackMove
                    )
                );
                orders[0].action = CombatAction::StandGround(Direction::East);
                let defender_supplies = board.units[0].supplies().current();
                let defender_id = board.units[0].unit_id();
                let attacker_id = board.units[1].unit_id();
                let mut combat = prepare_fixture(&mut board, &orders);
                let mut frames = Vec::new();
                combat.engage_contacts(
                    &mut board,
                    &mut BTreeSet::new(),
                    &mut frames,
                    &[AttackContact::frontal(attacker_id, defender_id)],
                    &BTreeSet::new(),
                    |_| None,
                );
                combat.finish(&mut board, &mut BTreeSet::new(), &mut frames);
                let shots: Vec<_> = frames.iter().flat_map(|frame| &frame.shots).collect();
                assert_eq!(shots.len(), 1);
                assert_eq!(shots[0].kind, CombatKind::AttackMove);
                assert_eq!(shots[0].damage, damage);
                assert_eq!(
                    board.units[0].supplies().current(),
                    defender_supplies - rules(kind).readiness_cost
                );
                assert_eq!(board.units[1].hit_points().current(), 16);
            }
        }
        Ok(())
    }

    #[test]
    fn ambush_kills_an_unready_target_without_return_fire() -> TestResult<()> {
        let (mut scenario, orders) = fixture(
            UnitKind::FieldGun,
            UnitKind::Infantry,
            Coordinate::new(4, 3),
        )?;
        scenario.units[1].take_damage(4);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        assert_eq!(shots(&result).len(), 1);
        assert!(!result.frames.last().fixture()?.units[1].is_alive());
        assert_eq!(
            result.frames.last().fixture()?.units[0]
                .hit_points()
                .current(),
            16
        );
        Ok(())
    }

    #[test]
    fn ready_opponents_fire_simultaneously_and_can_destroy_each_other() -> TestResult<()> {
        let (scenario, mut orders) = fixture(
            UnitKind::FieldGun,
            UnitKind::FieldGun,
            Coordinate::new(4, 3),
        )?;
        orders[1].action = CombatAction::Ambush(Direction::West);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        assert_eq!(
            result
                .frames
                .iter()
                .find(|frame| !frame.shots.is_empty())
                .fixture()?
                .shots
                .len(),
            2
        );
        assert!(
            result
                .frames
                .last()
                .fixture()?
                .units
                .iter()
                .all(|unit| !unit.is_alive())
        );
        assert_eq!(result.frames.last().fixture()?.duration_ms, 1400);
        let losses: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| &frame.losses)
            .collect();
        assert_eq!(losses.len(), 2);
        assert!(losses.iter().all(|loss| match loss {
            unit_loss::UnitLoss::Combat(loss) => loss.kind == CombatKind::Ambush,
            _ => false,
        }));
        assert!(result.frames.last().fixture()?.losses.is_empty());
        let mut reversed = orders.clone();
        reversed.reverse();
        let other = resolve_completed_movement(&scenario, &reversed, 1)?;
        assert_eq!(result.paths, other.paths);
        assert_eq!(shots(&other).len(), 2);
        Ok(())
    }

    #[test]
    fn overlapping_ambushes_carry_health_between_pair_displays() -> TestResult<()> {
        let (mut scenario, mut orders) =
            fixture(UnitKind::Tank, UnitKind::Tank, Coordinate::new(4, 3))?;
        let first_id = scenario.units.first().fixture()?.unit_id();
        let mut second_shooter = Scenario::armored_combat_fixture()
            .fixture()?
            .units
            .iter()
            .find(|unit| {
                unit.player_number() == PlayerNumber::Player1
                    && unit.kind() == UnitKind::Tank
                    && unit.unit_id() != first_id
            })
            .cloned()
            .fixture()?;
        second_shooter.move_to(Coordinate::new(5, 3));
        orders.push(CombatFixture {
            unit_id: second_shooter.unit_id(),
            action: CombatAction::Ambush(Direction::West),
            path: vec![Coordinate::new(5, 3)],
        });
        scenario.units.first_mut().fixture()?.take_damage(2);
        second_shooter.take_damage(2);
        scenario.units.push(second_shooter);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        let shots = shots(&result);
        assert_eq!(shots.len(), 2);
        let first = shots.first().fixture()?;
        let second = shots.get(1).fixture()?;
        assert_eq!(first.target_health.before.current(), 16);
        assert_eq!(first.target_health.after.current(), 4);
        assert_eq!(second.target_health.before.current(), 4);
        assert_eq!(second.target_health.after.current(), 0);
        assert!(
            !result
                .frames
                .last()
                .fixture()?
                .units
                .get(1)
                .fixture()?
                .is_alive()
        );
        for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let resolution = crate::turns::TurnResolution {
                reports: Vec::new(),
                turn_number: 1,
                events: Vec::new(),
                frames: result.frames.clone(),
            };
            let visible = visibility::visible_tiles(&scenario, player_number);
            let observed =
                visibility::observed_resolution(&scenario, player_number, &visible, &resolution);
            let projected: Vec<_> = observed
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .collect();
            assert_eq!(
                projected.first().fixture()?.target_health.after.current(),
                4
            );
            assert_eq!(
                projected.get(1).fixture()?.target_health.before.current(),
                4
            );
        }
        Ok(())
    }

    fn covered_attack(
        ambusher: UnitKind,
        facing: Direction,
    ) -> TestResult<(Scenario, movement_resolution::MovementResolution)> {
        use crate::unit_order::{ArrivalFacing, Journey};

        let start = Coordinate::new(4, 4);
        let arrival = Coordinate::new(4, 3);
        let defended = Coordinate::new(4, 2);
        let (mut board, _) = fixture(ambusher, UnitKind::Infantry, start)?;
        let gun = UnitId::parse("99").fixture()?;
        board.units.push(Unit::starting(
            gun,
            PlayerNumber::Player1,
            UnitKind::FieldGun,
            defended,
            Some(Direction::West),
        ));
        let orders = [
            UnitOrder {
                unit_id: board.units.first().fixture()?.unit_id(),
                action: OrderAction::Ambush {
                    position: Coordinate::new(3, 3),
                    direction: Direction::East,
                },
            },
            UnitOrder {
                unit_id: board.units.get(1).fixture()?.unit_id(),
                action: OrderAction::AttackMove {
                    journey: Journey::from_path(vec![start, arrival])?,
                    facing: ArrivalFacing::Face(facing),
                },
            },
            UnitOrder {
                unit_id: gun,
                action: OrderAction::Hold(defended),
            },
        ];
        let result = movement_resolution::resolve(&board, &orders, 1)?;
        Ok((board, result))
    }

    #[test]
    fn lethal_covering_ambush_cancels_the_attack_on_another_unit() -> TestResult<()> {
        for kind in [UnitKind::FieldGun, UnitKind::Tank] {
            let (before, result) = covered_attack(kind, Direction::North)?;
            let fired = shots(&result);
            assert_eq!(fired.len(), 1);
            let ambush = fired.first().fixture()?;
            assert_eq!(ambush.kind, CombatKind::Ambush);
            assert_eq!(ambush.target_health.after.current(), 0);
            assert_eq!(
                result.board.units.last().fixture()?.hit_points().current(),
                16
            );
            let mover = result.board.units.get(1).fixture()?;
            assert_eq!(
                mover.supplies().current(),
                ambush.target.supplies().current()
            );
            assert_eq!(mover.unit_id(), before.units.get(1).fixture()?.unit_id());
        }
        Ok(())
    }

    #[test]
    fn surviving_attack_mover_fires_at_reduced_strength_after_a_covering_ambush() -> TestResult<()>
    {
        let (before, result) = covered_attack(UnitKind::Infantry, Direction::North)?;
        let resolution = TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            events: Vec::new(),
            frames: result.frames,
        };
        for player in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let projected = visibility::observed_resolution(
                &before,
                player,
                &visibility::visible_tiles(&before, player),
                &resolution,
            );
            let mut volleys = projected
                .frames
                .iter()
                .filter(|frame| !frame.shots.is_empty());
            let first = volleys.next().fixture()?;
            let second = volleys.next().fixture()?;
            assert!(volleys.next().is_none());
            assert_eq!(first.shots.len(), 1);
            assert_eq!(second.shots.len(), 1);
            let ambush = first.shots.first().fixture()?;
            let attack = second.shots.first().fixture()?;
            assert_eq!(ambush.kind, CombatKind::Ambush);
            assert_eq!(ambush.target_health.after.current(), 4);
            assert_eq!(attack.kind, CombatKind::AttackMove);
            assert_eq!(attack.attacker_health.before, ambush.target_health.after);
            assert_eq!(attack.damage, 2);
            assert!(attack.attacker.resources().is_none());
        }
        Ok(())
    }

    #[test]
    fn attacking_the_ambusher_on_arrival_still_exchanges_full_strength_shots() -> TestResult<()> {
        let (_, result) = covered_attack(UnitKind::FieldGun, Direction::West)?;
        let mut volleys = result.frames.iter().filter(|frame| !frame.shots.is_empty());
        let exchange = volleys.next().fixture()?;
        assert!(volleys.next().is_none());
        assert_eq!(exchange.shots.len(), 2);
        for shot in &exchange.shots {
            assert_eq!(shot.attacker_health.before.current(), 16);
            assert_eq!(shot.target_health.after.current(), 0);
        }
        Ok(())
    }

    #[test]
    fn projected_direct_shots_reveal_shooters_and_preserve_encounter_health() -> TestResult<()> {
        let (scenario, mut orders) = fixture(
            UnitKind::FieldGun,
            UnitKind::FieldGun,
            Coordinate::new(4, 3),
        )?;
        orders[1].action = CombatAction::Ambush(Direction::West);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        let resolution = crate::turns::TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            events: Vec::new(),
            frames: result.frames,
        };
        for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let visible = visibility::visible_tiles(&scenario, player_number);
            let observed =
                visibility::observed_resolution(&scenario, player_number, &visible, &resolution);
            let volley = observed
                .frames
                .iter()
                .find(|frame| !frame.shots.is_empty())
                .fixture()?;
            assert_eq!(volley.shots.len(), 2);
            for shot in &volley.shots {
                assert_eq!(shot.attacker_health.before.current(), 16);
                assert_eq!(shot.attacker_health.after.current(), 0);
                assert_eq!(shot.target_health.before.current(), 16);
                assert_eq!(shot.target_health.after.current(), 0);
            }
            assert_eq!(volley.units.len(), 2);
            assert!(volley.units.iter().all(|unit| unit.destroyed()));
        }
        let (mut scenario, orders) =
            fixture(UnitKind::FieldGun, UnitKind::Truck, Coordinate::new(5, 3))?;
        scenario.map = Map::new(
            9,
            9,
            Terrain::Plain,
            BTreeMap::from([(Coordinate::new(3, 3), Terrain::Forest)]),
        )
        .fixture()?;
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        let resolution = crate::turns::TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            events: Vec::new(),
            frames: result.frames,
        };
        let player_number = PlayerNumber::Player2;
        let visible = visibility::visible_tiles(&scenario, player_number);
        let observed =
            visibility::observed_resolution(&scenario, player_number, &visible, &resolution);
        let volley = observed
            .frames
            .iter()
            .find(|frame| !frame.shots.is_empty())
            .fixture()?;
        assert_eq!(volley.shots.len(), 1);
        let shot = volley.shots.first().fixture()?;
        assert_eq!(shot.attacker.kind(), UnitKind::FieldGun);
        assert_eq!(shot.target.kind(), UnitKind::Truck);
        assert_eq!(shot.target_health.before.current(), 16);
        assert_eq!(shot.target_health.after.current(), 0);
        assert!(shot.attacker.resources().is_none());
        assert!(shot.target.resources().is_none());
        let shooter_id = scenario.units.first().fixture()?.unit_id();
        for frame in observed
            .frames
            .iter()
            .skip_while(|frame| frame.shots.is_empty())
        {
            let shooter = frame
                .units
                .iter()
                .find(|unit| unit.unit_id() == shooter_id)
                .fixture()?;
            assert!(shooter.resources().is_none());
            assert!(frame.visible_tiles.contains(&shot.origin));
        }
        let player_number = PlayerNumber::Player1;
        let visible = visibility::visible_tiles(&scenario, player_number);
        let observed =
            visibility::observed_resolution(&scenario, player_number, &visible, &resolution);
        assert_eq!(
            observed
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .count(),
            1
        );
        Ok(())
    }

    #[test]
    fn firing_cost_reserves_upkeep_and_does_not_repeat() -> TestResult<()> {
        for (kind, cases) in [
            (UnitKind::Infantry, [(11, 0, 7), (12, 1, 4), (192, 1, 184)]),
            (UnitKind::Tank, [(35, 0, 27), (36, 1, 4), (128, 1, 96)]),
            (UnitKind::FieldGun, [(27, 0, 19), (28, 1, 4), (512, 1, 488)]),
        ] {
            for (supplies, expected_shots, remaining) in cases {
                let (mut scenario, orders) = fixture(kind, UnitKind::Tank, Coordinate::new(4, 3))?;
                scenario
                    .units
                    .first_mut()
                    .fixture()?
                    .set_supplies_for_test(supplies);
                let mut combat = prepare_fixture(&mut scenario, &orders);
                let mut frames = Vec::new();
                let mut stopped = BTreeSet::new();
                combat.finish(&mut scenario, &mut stopped, &mut frames);
                combat.engage(&mut scenario, &mut stopped, &mut frames);
                assert_eq!(
                    frames.iter().flat_map(|frame| &frame.shots).count(),
                    expected_shots,
                    "{kind:?} with {supplies} supplies"
                );
                assert_eq!(
                    scenario.units.first().fixture()?.supplies().current(),
                    remaining,
                    "{kind:?} with {supplies} supplies"
                );
            }
        }
        Ok(())
    }

    #[test]
    fn readiness_and_firing_costs_reserve_upkeep_and_do_not_repeat() -> TestResult<()> {
        let (mut scenario, orders) =
            fixture(UnitKind::FieldGun, UnitKind::Truck, Coordinate::new(4, 3))?;
        scenario
            .units
            .first_mut()
            .fixture()?
            .set_supplies_for_test(20);
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        assert!(shots(&result).is_empty());
        assert_eq!(
            result.frames.last().fixture()?.units[0]
                .supplies()
                .current(),
            12
        );
        let (mut scenario, orders) =
            fixture(UnitKind::FieldGun, UnitKind::Truck, Coordinate::new(4, 3))?;
        let mut combat = prepare_fixture(&mut scenario, &orders);
        let mut frames = Vec::new();
        let mut stopped = BTreeSet::new();
        combat.finish(&mut scenario, &mut stopped, &mut frames);
        combat.engage(&mut scenario, &mut stopped, &mut frames);
        assert_eq!(frames.iter().flat_map(|frame| &frame.shots).count(), 1);
        assert_eq!(scenario.units.first().fixture()?.supplies().current(), 488);
        Ok(())
    }

    #[test]
    fn ambushes_hit_forest_targets_when_revealed_or_firing_from_the_area() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
            for revealed in [false, true] {
                for attack_move in [false, true] {
                    let (mut scenario, mut orders) =
                        fixture(kind, UnitKind::Infantry, Coordinate::new(4, 3))?;
                    scenario.map = Map::new(9, 9, Terrain::Forest, BTreeMap::new()).fixture()?;
                    if revealed {
                        scenario.units.get_mut(1).fixture()?.reveal_position();
                    }
                    if attack_move {
                        let infantry = orders.get_mut(1).fixture()?;
                        infantry.action = CombatAction::AttackMove;
                        infantry.path.push(Coordinate::new(3, 3));
                    }
                    let result = resolve_completed_movement(&scenario, &orders, 1)?;
                    let shooter_id = scenario.units.first().fixture()?.unit_id();
                    let hits: Vec<_> = shots(&result)
                        .into_iter()
                        .filter(|shot| shot.attacker.unit_id() == shooter_id)
                        .collect();
                    // Contact fire reveals the attacker in time for the same volley.
                    let target_revealed = revealed || attack_move;
                    assert_eq!(hits.len(), usize::from(target_revealed));
                    if target_revealed {
                        let hit = hits.first().fixture()?;
                        assert_eq!(hit.kind, CombatKind::Ambush);
                        assert_eq!(hit.destination, Coordinate::new(4, 3));
                        assert!(
                            hit.target_health.after.current() < hit.target_health.before.current()
                        );
                    }
                    if attack_move {
                        let exchange = result
                            .frames
                            .iter()
                            .find(|frame| !frame.shots.is_empty())
                            .fixture()?;
                        assert_eq!(exchange.shots.len(), 2);
                        assert!(
                            exchange
                                .shots
                                .iter()
                                .any(|shot| shot.kind == CombatKind::AttackMove)
                        );
                        if kind == UnitKind::FieldGun {
                            assert!(exchange.units.iter().all(|unit| !unit.is_alive()));
                        }
                    }
                    // Enemy contact stops the attack move on its original square.
                    let infantry_id = scenario.units.get(1).fixture()?.unit_id();
                    assert_eq!(
                        result.paths.get(&infantry_id).fixture()?,
                        &vec![Coordinate::new(4, 3)]
                    );
                }
            }
        }
        Ok(())
    }

    #[test]
    fn revealed_forest_targets_can_escape_an_initial_ambush_area() -> TestResult<()> {
        let (mut scenario, mut orders) = fixture(
            UnitKind::FieldGun,
            UnitKind::Infantry,
            Coordinate::new(4, 3),
        )?;
        scenario.map = Map::new(9, 9, Terrain::Forest, BTreeMap::new()).fixture()?;
        scenario.units.get_mut(1).fixture()?.reveal_position();
        orders
            .get_mut(1)
            .fixture()?
            .path
            .push(Coordinate::new(4, 4));
        let result = resolve_completed_movement(&scenario, &orders, 1)?;
        assert!(shots(&result).is_empty());
        assert_eq!(
            result
                .frames
                .last()
                .fixture()?
                .units
                .get(1)
                .fixture()?
                .board_position(),
            Some(Coordinate::new(4, 4))
        );
        Ok(())
    }

    #[test]
    fn firing_reveals_enable_ambushes_through_intervening_terrain() -> TestResult<()> {
        for terrain in [Terrain::Forest, Terrain::Hills, Terrain::Mountains] {
            let (mut scenario, orders) = fixture(
                UnitKind::FieldGun,
                UnitKind::Infantry,
                Coordinate::new(6, 3),
            )?;
            scenario.map = Map::new(
                9,
                9,
                Terrain::Plain,
                BTreeMap::from([(Coordinate::new(5, 3), terrain)]),
            )
            .fixture()?;
            scenario.units.get_mut(1).fixture()?.reveal_position();
            let result = resolve_completed_movement(&scenario, &orders, 1)?;
            assert_eq!(shots(&result).len(), 1);
        }
        Ok(())
    }

    #[test]
    fn allied_sight_enables_ambushes_through_intervening_terrain() -> TestResult<()> {
        for kind in [UnitKind::Tank, UnitKind::FieldGun] {
            let targets = if kind == UnitKind::FieldGun {
                vec![Coordinate::new(5, 3), Coordinate::new(5, 2)]
            } else {
                vec![Coordinate::new(5, 3)]
            };
            for target in targets {
                for terrain in [Terrain::Forest, Terrain::Hills, Terrain::Mountains] {
                    for spotted in [false, true] {
                        let (mut scenario, orders) = fixture(kind, UnitKind::FieldGun, target)?;
                        scenario.map = Map::new(
                            9,
                            9,
                            Terrain::Plain,
                            BTreeMap::from([(Coordinate::new(4, 3), terrain)]),
                        )
                        .fixture()?;
                        if spotted {
                            let mut observer = Scenario::combined_arms_fixture()
                                .fixture()?
                                .units
                                .into_iter()
                                .find(|unit| {
                                    unit.kind() == UnitKind::Truck
                                        && unit.player_number() == PlayerNumber::Player1
                                })
                                .fixture()?;
                            observer.move_to(Coordinate::new(6, target.y() as u16));
                            scenario.units.push(observer);
                        }
                        let result = resolve_completed_movement(&scenario, &orders, 1)?;
                        let hits = shots(&result);
                        assert_eq!(
                            hits.len(),
                            usize::from(spotted),
                            "{kind:?}, {target:?}, {terrain:?}, spotted={spotted}"
                        );
                        if spotted {
                            let hit = hits.first().fixture()?;
                            assert_eq!(hit.kind, CombatKind::Ambush);
                            assert_eq!(hit.destination, target);
                            assert!(
                                hit.target_health.after.current()
                                    < hit.target_health.before.current()
                            );
                        }
                    }
                }
            }
        }
        Ok(())
    }

    #[test]
    fn unseen_targets_do_not_trigger_ambushes() -> TestResult<()> {
        for terrain in [Terrain::Forest, Terrain::Hills, Terrain::Mountains] {
            let (mut scenario, orders) =
                fixture(UnitKind::FieldGun, UnitKind::Truck, Coordinate::new(6, 3))?;
            scenario.map = Map::new(
                9,
                9,
                Terrain::Plain,
                BTreeMap::from([(Coordinate::new(5, 3), terrain)]),
            )
            .fixture()?;
            let result = resolve_completed_movement(&scenario, &orders, 1)?;
            assert!(shots(&result).is_empty());
        }
        let (mut scenario, orders) =
            fixture(UnitKind::Infantry, UnitKind::Truck, Coordinate::new(4, 3))?;
        scenario.map = Map::new(
            9,
            9,
            Terrain::Plain,
            BTreeMap::from([(Coordinate::new(4, 3), Terrain::Forest)]),
        )
        .fixture()?;
        assert!(shots(&resolve_completed_movement(&scenario, &orders, 1)?).is_empty());
        Ok(())
    }

    #[test]
    fn destroyed_truck_cargo_dies_and_grants_no_sight() -> TestResult<()> {
        let (mut scenario, orders) =
            fixture(UnitKind::FieldGun, UnitKind::Truck, Coordinate::new(4, 3))?;
        scenario.units[1].take_damage(4);
        let mut passenger = Scenario::armored_combat_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| {
                unit.player_number() == PlayerNumber::Player2 && unit.kind() == UnitKind::Infantry
            })
            .fixture()?;
        passenger.board(scenario.units[1].unit_id());
        scenario.units.push(passenger);
        let mut combat = prepare_fixture(&mut scenario, &orders);
        combat.finish(&mut scenario, &mut BTreeSet::new(), &mut Vec::new());
        assert!(!scenario.units[1].is_alive());
        assert!(!scenario.units[2].is_alive());
        assert_eq!(
            visibility::visible_tiles(&scenario, PlayerNumber::Player2),
            BTreeSet::from([Coordinate::new(3, 3)])
        );
        scenario.finish_turn_resources(1);
        assert_eq!(scenario.units.len(), 1);
        Ok(())
    }
}
