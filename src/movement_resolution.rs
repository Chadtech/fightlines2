//! Shared arrivals use accumulated terrain cost / full movement allowance.
//! Integer ticks also represent thirds of each edge for attack-move turns.
use crate::{
    combat::{AdvanceFacing, AttackContact, Combat},
    map::{Coordinate, Terrain},
    movement,
    player_number::PlayerNumber,
    scenario::{Direction, Scenario, Unit, UnitId},
    turns::{self, MovementCollision, PlannedLoad, TurnFrame},
    unit_order::{UnitOrder, UnitOrderKind},
    visibility,
};
use blake2::{Blake2s256, Digest};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Default)]
pub struct OpeningUnits {
    pub deployed: BTreeSet<UnitId>,
    pub awaiting_unload: BTreeSet<UnitId>,
}

enum MovementPhase<'a> {
    Initial { deployed: &'a BTreeSet<UnitId> },
    Dismount(&'a Combat),
}

struct MovementTurn<'a> {
    number: i32,
    collision_seed: u64,
    phase: MovementPhase<'a>,
}

impl MovementTurn<'_> {
    fn priority_at(&self, tick: i32, destination: Coordinate) -> PlayerNumber {
        let phase = match self.phase {
            MovementPhase::Initial { .. } => 0,
            MovementPhase::Dismount(_) => 1,
        };
        // Preserve the encoding so recorded collisions and retries draw the same result.
        let digest = Blake2s256::new()
            .chain_update(b"FightLines movement collision v1")
            .chain_update(self.collision_seed.to_le_bytes())
            .chain_update(self.number.to_le_bytes())
            .chain_update([phase])
            .chain_update(tick.to_le_bytes())
            .chain_update(destination.x().to_le_bytes())
            .chain_update(destination.y().to_le_bytes())
            .finalize();
        if digest[0] & 1 == 0 {
            PlayerNumber::Player1
        } else {
            PlayerNumber::Player2
        }
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum ResolutionError {
    MissingUnit,
    MissingRule,
    MissingTerrain,
    MissingTerrainCost,
    MissingPath,
    EmptyPath,
    DuplicateOrder,
    InvalidAllowance,
}

impl std::fmt::Display for ResolutionError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(self.message())
    }
}

impl std::error::Error for ResolutionError {}

impl ResolutionError {
    pub fn message(&self) -> &'static str {
        match self {
            Self::MissingUnit => "movement references a missing unit.",
            Self::MissingRule => "the unit has no movement rule.",
            Self::MissingTerrain => "movement is outside the map.",
            Self::MissingTerrainCost => "the terrain has no movement cost.",
            Self::MissingPath => "the unit has no resolved movement path.",
            Self::EmptyPath => "movement requires a starting position.",
            Self::DuplicateOrder => "each unit must have exactly one order.",
            Self::InvalidAllowance => "movement allowances must be positive.",
        }
    }
}

pub struct MovementResolution {
    /// Authoritative state after this phase, including movement and combat costs.
    pub board: Scenario,
    pub combat: Combat,
    pub paths: BTreeMap<UnitId, Vec<Coordinate>>,
    pub stopped: BTreeSet<UnitId>,
    pub contact_reveals: BTreeSet<UnitId>,
    pub frames: Vec<TurnFrame>,
}

fn frame(board: &Scenario, duration_ms: i32, units: Vec<Unit>) -> TurnFrame {
    TurnFrame {
        losses: Vec::new(),
        sabotages: Vec::new(),
        departures: Vec::new(),
        collisions: Vec::new(),
        indirect_impacts: Vec::new(),
        buildings: board.buildings.clone(),
        supply_crates: board.supply_crates.clone(),
        shots: Vec::new(),
        units,
        visible_tiles: Vec::new(),
        duration_ms,
    }
}

// A full movement turn is 2520ms (10ms per exact tick for current budgets).
const MOVEMENT_DURATION_MS: i32 = 2520;

struct ArrivalTime {
    cost: i32,
    allowance: i32,
}

fn arrival_time(
    scenario: &Scenario,
    id: UnitId,
    path: &[Coordinate],
) -> Result<ArrivalTime, ResolutionError> {
    let unit = scenario
        .units
        .iter()
        .find(|unit| unit.unit_id() == id)
        .ok_or(ResolutionError::MissingUnit)?;
    let rule = movement::rules()
        .into_iter()
        .find(|rule| rule.kind == unit.kind())
        .ok_or(ResolutionError::MissingRule)?;
    let mut cost = 0;
    for position in path.iter().skip(1) {
        let terrain = scenario
            .map
            .tile_at(*position)
            .ok_or(ResolutionError::MissingTerrain)?;
        cost += rule
            .terrain_costs
            .iter()
            .find(|entry| entry.terrain == terrain && entry.cost > 0)
            .ok_or(ResolutionError::MissingTerrainCost)?
            .cost;
    }
    Ok(ArrivalTime {
        cost,
        allowance: rule.budget,
    })
}

/// Resolve movement costs and encounters. A passing ally must not finish
/// on an occupied allied tile: shorten its outcome to the preceding free square,
/// then recheck arrivals so that newly blocked departures propagate consistently.
#[cfg(test)]
pub fn resolve(
    scenario: &Scenario,
    orders: &[UnitOrder],
    turn: i32,
) -> Result<MovementResolution, ResolutionError> {
    resolve_transport(scenario, orders, turn, 0, &OpeningUnits::default())
}

/// Dependent infantry remain aboard during transport; their accepted actions stay intact.
pub fn resolve_transport(
    scenario: &Scenario,
    orders: &[UnitOrder],
    turn: i32,
    collision_seed: u64,
    opening: &OpeningUnits,
) -> Result<MovementResolution, ResolutionError> {
    let waiting = &opening.awaiting_unload;
    let active: Vec<_> = orders
        .iter()
        .filter(|order| !waiting.contains(&order.unit_id))
        .cloned()
        .collect();
    let loads = turns::planned_loads(scenario, &active);
    let movement_turn = MovementTurn {
        number: turn,
        collision_seed,
        phase: MovementPhase::Initial {
            deployed: &opening.deployed,
        },
    };
    resolve_prepared(scenario, orders, &movement_turn, &loads, waiting)
}

/// Transport has finished; dismounted infantry cannot start another boarding.
pub fn resolve_dismounts(
    scenario: &Scenario,
    orders: &[UnitOrder],
    turn: i32,
    collision_seed: u64,
    combat: &Combat,
) -> Result<MovementResolution, ResolutionError> {
    let movement_turn = MovementTurn {
        number: turn,
        collision_seed,
        phase: MovementPhase::Dismount(combat),
    };
    resolve_prepared(scenario, orders, &movement_turn, &[], &BTreeSet::new())
}

/// An attack move completed in place or after travel checks ahead for a
/// visible enemy. Collect replies before either participant is stopped.
fn attack_move_arrivals(
    board: &mut Scenario,
    combat: &mut Combat,
    arrivals: impl IntoIterator<Item = (UnitId, Option<Direction>)>,
    stopped: &BTreeSet<UnitId>,
    next_attack_step: impl Fn(UnitId) -> Option<Coordinate>,
) -> Result<Vec<AttackContact>, ResolutionError> {
    let mut visible_by_player = PlayerNumber::ALL.map(|_| None);
    let mut contacts = Vec::new();
    let mut replies = Vec::new();
    for (id, facing) in arrivals {
        let mover = board
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == id)
            .ok_or(ResolutionError::MissingUnit)?;
        combat.complete_attack_move(mover, facing);
        let origin = mover.board_position().ok_or(ResolutionError::MissingUnit)?;
        let direction = mover.direction();
        let player = mover.player_number();
        let target = board
            .units
            .iter()
            .filter(|unit| unit.is_alive() && unit.player_number() != player)
            .filter(|unit| {
                unit.board_position().is_some_and(|destination| {
                    (destination.x() - origin.x()).abs() + (destination.y() - origin.y()).abs() == 1
                        && Direction::between(origin, destination) == direction
                })
            })
            .filter(|unit| {
                let visible = visible_by_player[player.index()]
                    .get_or_insert_with(|| visibility::visible_tiles(board, player));
                visibility::unit_observable(&board.map, visible, unit)
            })
            .min_by_key(|unit| unit.unit_id());
        if let Some(target) = target {
            let target = target.unit_id();
            contacts.push(AttackContact::frontal(id, target));
            if !stopped.contains(&target)
                && let Some(next_step) = next_attack_step(target)
            {
                replies.push((next_step != origin, target, id));
            }
        }
    }
    // Prefer an attacker on the responder's route. Combat checks the current
    // front, which can cover two edges during a diagonal advance.
    replies.sort_unstable();
    contacts.extend(
        replies
            .into_iter()
            .map(|(_, shooter, target)| AttackContact::frontal(shooter, target)),
    );
    Ok(contacts)
}

/// A collision retry may shorten an attempted route without changing the accepted action.
struct MovementPlan {
    unit_id: UnitId,
    path: Vec<Coordinate>,
    kind: UnitOrderKind,
    arrival_direction: Option<Direction>,
    advance_facings: Vec<AdvanceFacing>,
}

impl MovementPlan {
    fn traveled_facing(&self, traveled: &[Coordinate]) -> Option<AdvanceFacing> {
        self.advance_facings
            .get(traveled.len().checked_sub(2)?)
            .copied()
    }

    fn corner_facing(&self, corner: usize) -> Option<AdvanceFacing> {
        AdvanceFacing::around_corner(
            *self.path.get(corner.checked_sub(1)?)?,
            *self.path.get(corner)?,
            *self.path.get(corner + 1)?,
        )
    }

    fn departure_facing(&self, edge: usize) -> Option<AdvanceFacing> {
        let forward = *self.advance_facings.get(edge)?;
        self.path.get(edge + 1)?;
        Some(self.corner_facing(edge).unwrap_or(forward))
    }
}

#[derive(Default)]
struct MovementBoundary {
    arrivals: Vec<(UnitId, Coordinate)>,
    facing_changes: Vec<(UnitId, AdvanceFacing)>,
}

fn resolve_prepared(
    scenario: &Scenario,
    orders: &[UnitOrder],
    movement_turn: &MovementTurn<'_>,
    loads: &[PlannedLoad],
    waiting: &BTreeSet<UnitId>,
) -> Result<MovementResolution, ResolutionError> {
    let combat_orders: Vec<_> = orders
        .iter()
        .filter(|order| !waiting.contains(&order.unit_id))
        .cloned()
        .collect();
    let mut routes = orders
        .iter()
        .map(|order| {
            let waiting = waiting.contains(&order.unit_id);
            let path = if waiting {
                let unit = scenario
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == order.unit_id)
                    .ok_or(ResolutionError::MissingUnit)?;
                vec![
                    scenario
                        .physical_position(unit)
                        .ok_or(ResolutionError::MissingUnit)?,
                ]
            } else {
                order.path().to_vec()
            };
            let advance_facings = if !waiting && order.kind() == UnitOrderKind::AttackMove {
                AdvanceFacing::along_route(&path)
            } else {
                Vec::new()
            };
            Ok(MovementPlan {
                unit_id: order.unit_id,
                path,
                kind: if waiting {
                    UnitOrderKind::Hold
                } else {
                    order.kind()
                },
                arrival_direction: order.arrival_direction(),
                advance_facings,
            })
        })
        .collect::<Result<Vec<_>, ResolutionError>>()?;
    let mut stopped = BTreeSet::new();
    loop {
        let mut result = resolve_arrivals(scenario, &routes, movement_turn, &combat_orders)?;
        result.stopped.extend(&stopped);
        let mut occupied: BTreeMap<Coordinate, Vec<_>> = BTreeMap::new();
        for unit in &result.board.units {
            if unit.is_alive()
                && let Some(position) = unit.board_position()
            {
                occupied.entry(position).or_default().push(unit);
            }
        }
        let mut retreat = None;
        for units in occupied.values().filter(|units| units.len() > 1) {
            let ready_to_board = |unit: &Unit| {
                let reached_destination = orders.iter().any(|order| {
                    order.unit_id == unit.unit_id()
                        && order.path().last() == unit.board_position().as_ref()
                });
                reached_destination && !result.stopped.contains(&unit.unit_id())
            };
            // A mover and its loading target intentionally meet before boarding occurs.
            let loading = units.iter().any(|carrier| {
                units.iter().all(|passenger| {
                    let planned_pair = loads.contains(&PlannedLoad {
                        truck: carrier.unit_id(),
                        passenger: passenger.unit_id(),
                    });
                    carrier.unit_id() == passenger.unit_id()
                        || (planned_pair && ready_to_board(carrier) && ready_to_board(passenger))
                })
            });
            if loading {
                continue;
            }
            // Keep the resident; stable ID order settles simultaneous allied passage.
            let mut candidate: Option<(UnitId, ArrivalTime)> = None;
            for unit in units {
                let path = result
                    .paths
                    .get(&unit.unit_id())
                    .ok_or(ResolutionError::MissingPath)?;
                if path.len() <= 1 {
                    continue;
                }
                let time = arrival_time(scenario, unit.unit_id(), path)?;
                let replace = candidate.as_ref().is_none_or(|(id, previous)| {
                    (time.cost * previous.allowance)
                        .cmp(&(previous.cost * time.allowance))
                        .then_with(|| unit.unit_id().cmp(id))
                        .is_gt()
                });
                if replace {
                    candidate = Some((unit.unit_id(), time));
                }
            }
            if let Some((id, _)) = candidate {
                retreat = Some(id);
                break;
            }
        }
        let Some(id) = retreat else {
            return Ok(result);
        };
        stopped.insert(id);
        // Only shorten the later arrival. Keeping every other submitted route
        // preserves the leader's enemy contact when this column is resolved again.
        let route = routes
            .iter_mut()
            .find(|route| route.unit_id == id)
            .ok_or(ResolutionError::MissingUnit)?;
        route.path = result
            .paths
            .get(&id)
            .ok_or(ResolutionError::MissingPath)?
            .clone();
        route.path.pop();
        // Every retry removes at least one path edge, so this converges to the
        // initially valid occupancy, including passengers still aboard.
    }
}

fn resolve_arrivals(
    scenario: &Scenario,
    orders: &[MovementPlan],
    movement_turn: &MovementTurn<'_>,
    combat_orders: &[UnitOrder],
) -> Result<MovementResolution, ResolutionError> {
    let rules = movement::rules();
    fn gcd(a: i32, b: i32) -> i32 {
        if b == 0 { a } else { gcd(b, a % b) }
    }
    if rules.iter().any(|rule| rule.budget <= 0) {
        return Err(ResolutionError::InvalidAllowance);
    }
    let ticks = 3 * rules.iter().fold(1, |total, rule| {
        total / gcd(total, rule.budget) * rule.budget
    });
    let mut timeline = BTreeMap::<i32, MovementBoundary>::new();
    for order in orders {
        let unit = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == order.unit_id)
            .ok_or(ResolutionError::MissingUnit)?;
        let rule = rules
            .iter()
            .find(|rule| rule.kind == unit.kind())
            .ok_or(ResolutionError::MissingRule)?;
        let mut departure_tick = 0;
        for (edge, destination) in order.path.iter().skip(1).enumerate() {
            let terrain = scenario
                .map
                .tile_at(*destination)
                .ok_or(ResolutionError::MissingTerrain)?;
            let cost = rule
                .terrain_costs
                .iter()
                .find(|entry| entry.terrain == terrain && entry.cost > 0)
                .ok_or(ResolutionError::MissingTerrainCost)?
                .cost;
            let edge_ticks = cost * (ticks / rule.budget);
            let arrival_tick = departure_tick + edge_ticks;
            timeline
                .entry(arrival_tick)
                .or_default()
                .arrivals
                .push((order.unit_id, *destination));
            if let Some(&facing) = order.advance_facings.get(edge) {
                let third = edge_ticks / 3;
                // Cover the corner over the last third into it and the first third out.
                if order.departure_facing(edge) != Some(facing) {
                    timeline
                        .entry(departure_tick + third)
                        .or_default()
                        .facing_changes
                        .push((order.unit_id, facing));
                }
                if let Some(corner) = order.corner_facing(edge + 1)
                    && corner != facing
                {
                    timeline
                        .entry(arrival_tick - third)
                        .or_default()
                        .facing_changes
                        .push((order.unit_id, corner));
                }
            }
            departure_tick = arrival_tick;
        }
    }
    let mut board = scenario.clone();
    let mut paths = BTreeMap::new();
    for order in orders {
        let origin = *order.path.first().ok_or(ResolutionError::EmptyPath)?;
        if paths.insert(order.unit_id, vec![origin]).is_some() {
            return Err(ResolutionError::DuplicateOrder);
        }
        scenario
            .map
            .tile_at(origin)
            .ok_or(ResolutionError::MissingTerrain)?;
    }
    let mut initial_frame = frame(&board, 0, board.units.clone());
    let (mut combat, already_prepared) = match movement_turn.phase {
        MovementPhase::Initial { .. } => (Combat::prepare(&mut board, combat_orders), false),
        MovementPhase::Dismount(combat) => (combat.clone(), true),
    };
    let mut stopped = BTreeSet::new();
    let mut contact_reveals = BTreeSet::new();
    let mut advancing = BTreeSet::new();
    for order in orders {
        if let Some(heading) = order.departure_facing(0) {
            combat.set_advance_facing(order.unit_id, Some(heading));
            advancing.insert(order.unit_id);
        }
    }
    // Keep the opening snapshot's original resources and sprite poses.
    for (snapshot, unit) in initial_frame.units.iter_mut().zip(&board.units) {
        if advancing.contains(&unit.unit_id()) || already_prepared {
            snapshot.combat_facing = combat.presentation_facing(unit);
        }
    }
    let mut frames = vec![initial_frame];
    let next_attack_step = |id, paths: &BTreeMap<UnitId, Vec<Coordinate>>| {
        let order = orders
            .iter()
            .find(|order| order.unit_id == id && order.kind == UnitOrderKind::AttackMove)?;
        order.path.get(paths.get(&id)?.len()).copied()
    };
    // In-place attacks complete at the start of their movement phase, before any steps.
    let attacks_at_opening: Vec<_> = combat_orders
        .iter()
        .filter(|order| order.kind() == UnitOrderKind::AttackMove && order.path().len() == 1)
        .map(|order| (order.unit_id, order.arrival_direction()))
        .collect();
    let prepares_in_place = orders.iter().any(|order| {
        order.kind == UnitOrderKind::DigIn
            || order.kind == UnitOrderKind::Ambush
            || order.kind == UnitOrderKind::StandGround
            || order.kind == UnitOrderKind::IndirectFire
    });
    if prepares_in_place || !attacks_at_opening.is_empty() {
        let contacts = attack_move_arrivals(
            &mut board,
            &mut combat,
            attacks_at_opening,
            &stopped,
            |id| next_attack_step(id, &paths),
        )?;
        frames.push(frame(&board, 180, combat.frame_units(&board.units)));
        // All successful deployments arrive together. Units already on the
        // board keep their normal opportunity to step out of an ambush.
        let arrivals = match movement_turn.phase {
            MovementPhase::Initial { deployed } => deployed,
            MovementPhase::Dismount(_) => &BTreeSet::new(),
        };
        if !contacts.is_empty() || !arrivals.is_empty() {
            stopped.extend(
                contacts
                    .iter()
                    .flat_map(|contact| [contact.shooter, contact.target]),
            );
            combat.engage_contacts(
                &mut board,
                &mut stopped,
                &mut frames,
                &contacts,
                arrivals,
                |id| next_attack_step(id, &paths),
            );
        }
    }
    let mut previous_tick = 0;
    let movement_ms = |tick| tick * MOVEMENT_DURATION_MS / ticks;
    for (tick, boundary) in timeline {
        let turning: Vec<_> = boundary
            .facing_changes
            .into_iter()
            .filter(|(id, _)| !stopped.contains(id))
            .collect();
        for &(id, facing) in &turning {
            combat.set_advance_facing(id, Some(facing));
        }
        let duration_ms = movement_ms(tick) - movement_ms(previous_tick);
        if boundary.arrivals.is_empty() {
            if !turning.is_empty()
                && let Some(previous) = frames.last()
            {
                // A heading change between arrivals only changes the marker.
                let mut units = previous.units.clone();
                for (id, _) in turning {
                    let facing = board
                        .units
                        .iter()
                        .find(|unit| unit.unit_id() == id)
                        .and_then(|unit| combat.presentation_facing(unit));
                    if let Some(unit) = units.iter_mut().find(|unit| unit.unit_id() == id) {
                        unit.combat_facing = facing;
                    }
                }
                if units != previous.units {
                    frames.push(frame(&board, duration_ms, units));
                    previous_tick = tick;
                }
            }
            continue;
        }
        let intents: BTreeMap<_, _> = boundary
            .arrivals
            .into_iter()
            .filter(|(id, _)| {
                !stopped.contains(id)
                    && board
                        .units
                        .iter()
                        .any(|unit| unit.unit_id() == *id && unit.is_alive())
            })
            .collect();
        let mut blocked = BTreeSet::new();
        let mut stop_after_arrival = BTreeSet::new();
        let mut collisions = BTreeSet::new();
        let mut contacts = Vec::new();
        let mut tile_priorities = BTreeMap::new();
        let collision_pair = |first: UnitId, second: UnitId| [first.min(second), first.max(second)];
        // Opposing claims on an empty square admit one team, then stop every claimant.
        for (id, destination) in &intents {
            let unit = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == *id)
                .ok_or(ResolutionError::MissingUnit)?;
            for (other_id, _) in intents.iter().filter(|(other_id, other_destination)| {
                *other_destination == destination
                    && board.units.iter().any(|other| {
                        other.unit_id() == **other_id
                            && other.player_number() != unit.player_number()
                    })
            }) {
                collisions.insert(collision_pair(*id, *other_id));
                stop_after_arrival.insert(*id);
                let priority = tile_priorities
                    .entry(*destination)
                    .or_insert_with(|| movement_turn.priority_at(tick, *destination));
                if unit.player_number() != *priority {
                    blocked.insert(*id);
                }
            }
        }
        // A successful departure frees a tile at this boundary. Swaps are blocked;
        // propagate stopped departures through following allies before they overlap
        // the leader and force a retreat that could erase its attack contact.
        loop {
            let before = blocked.len();
            for (id, destination) in &intents {
                let unit = board
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == *id)
                    .ok_or(ResolutionError::MissingUnit)?;
                for resident in board.units.iter().filter(|resident| {
                    resident.is_alive() && resident.board_position() == Some(*destination)
                }) {
                    let departure = intents.get(&resident.unit_id());
                    if resident.player_number() == unit.player_number() {
                        let halted_ally = blocked.contains(&resident.unit_id())
                            || stopped.contains(&resident.unit_id())
                            || (stop_after_arrival.contains(&resident.unit_id())
                                && departure.is_none());
                        if halted_ally {
                            blocked.insert(*id);
                        }
                        continue;
                    }
                    let swaps =
                        departure.is_some_and(|target| Some(*target) == unit.board_position());
                    if departure.is_none() || blocked.contains(&resident.unit_id()) || swaps {
                        let first_contact =
                            collisions.insert(collision_pair(*id, resident.unit_id()));
                        // Advancing units choose among route contacts below.
                        // Halted movers can answer even during dismounts.
                        let resident_id = resident.unit_id();
                        if first_contact
                            && (stopped.contains(&resident_id)
                                || next_attack_step(resident_id, &paths).is_none())
                            && combat.can_answer_collision(resident, unit)
                        {
                            contacts.push(AttackContact::frontal(resident_id, *id));
                        }
                        blocked.insert(*id);
                        stop_after_arrival.insert(resident.unit_id());
                        if swaps {
                            blocked.insert(resident.unit_id());
                        }
                    }
                }
            }
            if blocked.len() == before {
                break;
            }
        }
        for order in orders.iter().filter(|order| {
            order.kind == UnitOrderKind::AttackMove && !stopped.contains(&order.unit_id)
        }) {
            let id = order.unit_id;
            let scheduled_step = intents.get(&id);
            let destination = match scheduled_step {
                Some(destination) => destination,
                None if stop_after_arrival.contains(&id) => {
                    // An oncoming enemy can stop this unit before its next step.
                    let traveled = paths.get(&id).ok_or(ResolutionError::MissingPath)?;
                    let Some(next_step) = order.path.get(traveled.len()) else {
                        continue;
                    };
                    next_step
                }
                None => continue,
            };
            let mut targets: Vec<_> = board
                .units
                .iter()
                .filter(|unit| collisions.contains(&collision_pair(id, unit.unit_id())))
                .map(|unit| {
                    let enemy_id = unit.unit_id();
                    let shares_destination =
                        scheduled_step.is_some() && intents.get(&enemy_id) == Some(destination);
                    let on_route =
                        shares_destination || unit.board_position() == Some(*destination);
                    // Prefer contacts on the route among targets the mover can fire at.
                    let contact = AttackContact {
                        shooter: id,
                        target: enemy_id,
                        contested_square: shares_destination.then_some(*destination),
                    };
                    (!on_route, contact)
                })
                .collect();
            targets.sort_unstable_by_key(|(off_route, contact)| (*off_route, contact.target));
            contacts.extend(targets.into_iter().map(|(_, contact)| contact));
        }
        for contact in &contacts {
            stop_after_arrival.extend([contact.shooter, contact.target]);
        }
        // Fight over the last step with the advance heading. Only an
        // unopposed arrival checks the adjacent square for another enemy.
        let (contested_arrivals, unopposed_arrivals): (Vec<_>, Vec<_>) = orders
            .iter()
            .filter(|order| {
                order.kind == UnitOrderKind::AttackMove
                    && order.path.len() == order.advance_facings.len() + 1
                    && intents.get(&order.unit_id) == order.path.last()
                    && !blocked.contains(&order.unit_id)
            })
            .map(|order| (order.unit_id, order.arrival_direction))
            .partition(|(id, _)| stop_after_arrival.contains(id));
        let mut blocked_forest_entries = Vec::new();
        let mut revealed_origins = BTreeMap::new();
        let mut arrived = BTreeSet::new();
        for (&id, &destination) in &intents {
            let unit = board
                .units
                .iter_mut()
                .find(|unit| unit.unit_id() == id)
                .ok_or(ResolutionError::MissingUnit)?;
            if blocked.contains(&id) {
                if unit.board_position().is_some()
                    && board.map.tile_at(destination) == Some(Terrain::Forest)
                {
                    blocked_forest_entries.push((unit.player_number(), destination));
                }
                continue;
            }
            let passenger_count = scenario.passenger_count(id);
            let path = paths.get_mut(&id).ok_or(ResolutionError::MissingPath)?;
            let origin = *path.last().ok_or(ResolutionError::EmptyPath)?;
            if unit.position_revealed() {
                revealed_origins.insert(id, origin);
            }
            unit.follow_terrain_path(&board.map, &[origin, destination], passenger_count);
            path.push(destination);
            if !stop_after_arrival.contains(&id)
                && let Some(order) = orders
                    .iter()
                    .find(|order| order.unit_id == id && order.kind == UnitOrderKind::AttackMove)
                && let Some(facing) = order.departure_facing(path.len() - 1)
            {
                combat.set_advance_facing(id, Some(facing));
            }
            arrived.insert(id);
        }
        stopped.extend(&blocked);
        stopped.extend(stop_after_arrival);
        contacts.extend(attack_move_arrivals(
            &mut board,
            &mut combat,
            unopposed_arrivals,
            &stopped,
            |id| next_attack_step(id, &paths),
        )?);
        let participants: BTreeSet<_> = contacts
            .iter()
            .flat_map(|contact| [contact.shooter, contact.target])
            .collect();
        stopped.extend(&participants);
        // Retreat from settled allies before combat. A passing ally may still
        // leave; overlapping halted allies are settled by arrival time on retry,
        // so a later follower cannot force its leader away from enemy contact.
        for id in participants {
            let unit = board
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)
                .ok_or(ResolutionError::MissingUnit)?;
            let shared_with_settled_unit = board.units.iter().any(|other| {
                let departing_ally = other.player_number() == unit.player_number()
                    && !stopped.contains(&other.unit_id())
                    && orders.iter().any(|order| {
                        order.unit_id == other.unit_id()
                            && order.path.last() != other.board_position().as_ref()
                    });
                let halted_ally = other.player_number() == unit.player_number()
                    && stopped.contains(&other.unit_id());
                other.is_alive()
                    && other.unit_id() != id
                    && other.board_position() == unit.board_position()
                    && !departing_ally
                    && !halted_ally
            });
            if !shared_with_settled_unit {
                continue;
            }
            let path = paths.get_mut(&id).ok_or(ResolutionError::MissingPath)?;
            let free = path
                .iter()
                .enumerate()
                .rev()
                .find(|(_, position)| {
                    !board.units.iter().any(|other| {
                        other.is_alive()
                            && other.unit_id() != id
                            && other.board_position() == Some(**position)
                    })
                })
                .map(|(index, _)| index);
            if let Some(index) = free {
                let discarded_path = path[index..].to_vec();
                path.truncate(index + 1);
                let facing = orders
                    .iter()
                    .find(|order| order.unit_id == id)
                    .and_then(|order| order.traveled_facing(path));
                combat.set_advance_facing(id, facing);
                arrived.remove(&id);
                let initial = scenario
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == id)
                    .ok_or(ResolutionError::MissingUnit)?;
                let passenger_count = scenario.passenger_count(id);
                let unit = board
                    .units
                    .iter_mut()
                    .find(|unit| unit.unit_id() == id)
                    .ok_or(ResolutionError::MissingUnit)?;
                unit.retract_movement(path, &board.map, &discarded_path, initial, passenger_count);
                // A provisional arrival rolled back at this boundary
                // never left its revealed square.
                if revealed_origins
                    .get(&id)
                    .is_some_and(|origin| unit.board_position() == Some(*origin))
                {
                    unit.reveal_position();
                }
            }
        }
        // Check settled positions so an opposing arrival can reveal the unit
        // that won the square, and a departing unit leaves no sighting behind.
        for (player, destination) in blocked_forest_entries {
            for enemy in board.units.iter_mut().filter(|unit| {
                unit.is_alive()
                    && unit.player_number() == player.opponent()
                    && unit.board_position() == Some(destination)
            }) {
                enemy.reveal_position();
                contact_reveals.insert(enemy.unit_id());
            }
        }
        // Retain waiting time even after a route ends; timing is independent of its length.
        let mut arrival = frame(&board, duration_ms, combat.frame_units(&board.units));
        let position = |id| {
            board
                .units
                .iter()
                .find(|unit| unit.unit_id() == id)?
                .board_position()
        };
        // Only describe a failed edge toward the other participant's settled
        // square. The viewer already receives that square with the collision.
        let approach = |mover, opponent| {
            let destination = *intents.get(&mover)?;
            if blocked.contains(&mover) && position(opponent) == Some(destination) {
                Direction::between(position(mover)?, destination)
            } else {
                None
            }
        };
        arrival.collisions = collisions
            .into_iter()
            .map(|[first, second]| {
                let mut collision = MovementCollision::between(first, second);
                collision.first_approach = approach(first, second);
                collision.second_approach = approach(second, first);
                collision
            })
            .collect();
        frames.push(arrival);
        combat.engage_contacts(
            &mut board,
            &mut stopped,
            &mut frames,
            &contacts,
            &arrived,
            |id| next_attack_step(id, &paths),
        );
        // Survivors that kept the square defend it in their chosen facing
        // from now on, even when the contest itself cost them a shot.
        let mut turned = false;
        for (id, facing) in contested_arrivals {
            if !arrived.contains(&id) {
                continue;
            }
            let mover = board
                .units
                .iter_mut()
                .find(|unit| unit.unit_id() == id)
                .ok_or(ResolutionError::MissingUnit)?;
            if mover.is_alive() {
                let previous = combat.presentation_facing(mover);
                combat.complete_attack_move(mover, facing);
                turned |= previous != combat.presentation_facing(mover);
            }
        }
        if turned {
            frames.push(frame(&board, 180, combat.frame_units(&board.units)));
        }
        previous_tick = tick;
    }
    Ok(MovementResolution {
        board,
        combat,
        paths,
        stopped,
        contact_reveals,
        frames,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        combat::CombatKind,
        map::Map,
        map_definition::MapDefinition,
        scenario::{Direction, Entrenchment, ResourceKind, UnitKind},
        supplies::CargoStock,
        test_support::{FixtureValue, TestResult},
        turns::UnitOrderInput,
        unit_order::{ArrivalFacing, Journey, OrderAction},
    };

    fn attack_move(order: &mut UnitOrder, facing: ArrivalFacing) -> TestResult<()> {
        order.action = OrderAction::AttackMove {
            journey: Journey::from_path(order.path().to_vec())?,
            facing,
        };
        Ok(())
    }

    fn setup(
        paths: &[(&str, &[(u16, u16)])],
    ) -> Result<(Scenario, Vec<UnitOrder>), Box<dyn std::error::Error>> {
        let mut scenario =
            Scenario::combined_arms_fixture().map_err(|error| format!("{error:?}"))?;
        scenario.map = Map::new(17, 17, Terrain::Plain, BTreeMap::new())
            .map_err(|error| format!("{error:?}"))?;
        scenario
            .units
            .retain(|unit| paths.iter().any(|(id, _)| unit.id() == *id));
        let orders = paths
            .iter()
            .map(|(id, path)| {
                let moving = scenario
                    .units
                    .iter_mut()
                    .find(|unit| unit.id() == *id)
                    .ok_or("missing fixture unit")?;
                let path: Vec<_> = path.iter().map(|(x, y)| Coordinate::new(*x, *y)).collect();
                moving.move_to(*path.first().ok_or("empty fixture path")?);
                UnitOrder::movement(moving.unit_id(), path)
            })
            .collect::<Result<Vec<_>, &str>>()?;
        Ok((scenario, orders))
    }

    fn path(
        result: &MovementResolution,
        id: &str,
    ) -> Result<Vec<Coordinate>, Box<dyn std::error::Error>> {
        Ok(result
            .paths
            .get(&UnitId::parse(id).ok_or("invalid fixture id")?)
            .ok_or("missing fixture path")?
            .clone())
    }

    #[test]
    fn completed_board_preserves_loaded_truck_costs_and_passenger_location() -> TestResult<()> {
        let mut scenario = MapDefinition::parse(
            r#"{
                "width": 6, "height": 1, "theme": "GreenForest",
                "features": [{"position": {"x": 1, "y": 0}, "terrain": "RoadEastWest"}],
                "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck", "direction": null},
                    {"id": 2, "position": {"x": 3, "y": 0}, "playerNumber": "Player1", "kind": "FieldGun", "direction": "East"},
                    {"id": 3, "position": {"x": 5, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let truck_id = UnitId::parse("1").fixture()?;
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "2")
            .fixture()?
            .board(truck_id);
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "1")
            .fixture()?
            .supply_cargo
            .push(CargoStock::new(ResourceKind::Fuel, 96));
        let inputs: Vec<UnitOrderInput> = serde_json::from_value(serde_json::json!([
            {"unit_id": "1", "path": [{"x": 0, "y": 0}, {"x": 1, "y": 0}, {"x": 2, "y": 0}]},
            {"unit_id": "2", "path": [{"x": 0, "y": 0}]}
        ]))?;
        let orders = turns::validate(&scenario, PlayerNumber::Player1, inputs).fixture()?;
        let result = resolve(&scenario, &orders, 1)?;
        let truck = result
            .board
            .units
            .iter()
            .find(|unit| unit.id() == "1")
            .fixture()?;
        assert_eq!(truck.board_position(), Some(Coordinate::new(2, 0)));
        // Two occupied berths cost 6 fuel on the road and 12 on plain terrain.
        assert_eq!(truck.fuel().fixture()?.current, 494);
        assert_eq!(truck.supplies().current(), 96);
        assert_eq!(
            truck.supply_cargo,
            vec![CargoStock::new(ResourceKind::Fuel, 96)]
        );
        let passenger = result
            .board
            .units
            .iter()
            .find(|unit| unit.id() == "2")
            .fixture()?;
        assert_eq!(passenger.carrier_id(), Some(truck_id));
        assert_eq!(passenger.supplies().current(), 196);
        assert_eq!(result.board.units, result.frames.last().fixture()?.units);
        Ok(())
    }

    #[test]
    fn completed_board_includes_stationary_preparation_before_settlement() -> TestResult<()> {
        let scenario = MapDefinition::parse(
            r#"{
                "width": 6, "height": 2, "theme": "GreenForest", "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "FieldGun", "direction": "East"},
                    {"id": 2, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 3, "position": {"x": 5, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let inputs: Vec<UnitOrderInput> = serde_json::from_value(serde_json::json!([
            {"unit_id": "1", "path": [{"x": 0, "y": 0}], "ambush": true, "direction": "West"},
            {"unit_id": "2", "path": [{"x": 0, "y": 1}], "dig_in": true}
        ]))?;
        let orders = turns::validate(&scenario, PlayerNumber::Player1, inputs).fixture()?;
        let result = resolve(&scenario, &orders, 1)?;
        let gun = result
            .board
            .units
            .iter()
            .find(|unit| unit.id() == "1")
            .fixture()?;
        assert_eq!(gun.direction(), Some(Direction::West));
        assert_eq!(gun.supplies().current(), 188);
        let digger = result
            .board
            .units
            .iter()
            .find(|unit| unit.id() == "2")
            .fixture()?;
        assert_eq!(digger.supplies().current(), 188);
        assert_eq!(digger.entrenchment(), Entrenchment::Exposed);
        assert_eq!(result.board.units, result.frames.last().fixture()?.units);
        Ok(())
    }

    #[test]
    fn jammed_attack_moves_cannot_fire_across_allied_units()
    -> Result<(), Box<dyn std::error::Error>> {
        for destination in [1, 2, 3] {
            let route: Vec<_> = (0..=destination).map(|x| (x, 0)).collect();
            let (scenario, mut orders) = setup(&[
                ("11", &route),
                ("1", &[(1, 0)]),
                ("2", &[(2, 0)]),
                ("6", &[(3, 0)]),
            ])?;
            attack_move(
                orders.first_mut().ok_or("missing attack order")?,
                ArrivalFacing::AlongRoute,
            )?;
            for turn in [1, 2] {
                let result = resolve(&scenario, &orders, turn)?;
                assert_eq!(path(&result, "11")?, vec![Coordinate::new(0, 0)]);
                assert!(result.frames.iter().all(|frame| frame.shots.is_empty()));
                let final_units = &result.board.units;
                for unit in final_units {
                    let initial = scenario
                        .units
                        .iter()
                        .find(|initial| initial.unit_id() == unit.unit_id())
                        .ok_or("missing initial unit")?;
                    assert_eq!(unit.hit_points(), initial.hit_points());
                    assert_eq!(unit.fuel(), initial.fuel());
                }
                orders.reverse();
            }
        }
        Ok(())
    }

    #[test]
    fn tank_catches_infantry_and_short_routes_arrive_early()
    -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, orders) = setup(&[
            (
                "11",
                &[(0, 0), (1, 0), (2, 0), (3, 0), (4, 0), (5, 0), (6, 0)],
            ),
            ("6", &[(2, 0), (3, 0), (4, 0)]),
        ])?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(
            path(&result, "11")?,
            vec![Coordinate::new(0, 0), Coordinate::new(1, 0)]
        );
        assert_eq!(path(&result, "6")?, vec![Coordinate::new(2, 0)]);
        assert_eq!(result.stopped.len(), 2);
        let (scenario, orders) = setup(&[("11", &[(0, 0), (1, 0)]), ("6", &[(3, 0), (4, 0)])])?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(result.frames[1].duration_ms, 420);
        assert_eq!(
            result.frames[1]
                .units
                .iter()
                .find(|unit| unit.id() == "6")
                .ok_or("missing fixture unit")?
                .board_position(),
            Some(Coordinate::new(3, 0))
        );
        assert_eq!(result.frames[2].duration_ms, 840);
        Ok(())
    }

    #[test]
    fn intersections_at_different_times_miss_but_equal_claims_stop()
    -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, orders) = setup(&[
            ("11", &[(0, 1), (1, 1), (2, 1), (3, 1)]),
            ("6", &[(1, 0), (1, 1), (1, 2)]),
        ])?;
        let result = resolve(&scenario, &orders, 1)?;
        assert!(result.stopped.is_empty());
        assert!(
            result
                .frames
                .iter()
                .all(|frame| frame.collisions.is_empty())
        );
        assert_eq!(path(&result, "11")?, orders[0].path());
        assert_eq!(path(&result, "6")?, orders[1].path());
        let (scenario, mut orders) = setup(&[
            ("1", &[(0, 1), (1, 1), (2, 1)]),
            ("6", &[(1, 0), (1, 1), (1, 2)]),
        ])?;
        let collision_seed = 6;
        for (turn, winner, loser) in [(1, "6", "1"), (2, "1", "6")] {
            let result = resolve_transport(
                &scenario,
                &orders,
                turn,
                collision_seed,
                &Default::default(),
            )?;
            assert_eq!(result.stopped.len(), 2);
            let mut collision = MovementCollision::between(orders[0].unit_id, orders[1].unit_id);
            if winner == "1" {
                collision.second_approach = Some(Direction::South);
            } else {
                collision.first_approach = Some(Direction::East);
            }
            assert_eq!(
                result
                    .frames
                    .iter()
                    .flat_map(|frame| frame.collisions.iter().copied())
                    .collect::<Vec<_>>(),
                vec![collision]
            );
            assert_eq!(path(&result, winner)?.last(), Some(&Coordinate::new(1, 1)));
            assert_eq!(path(&result, loser)?.len(), 1);
            orders.reverse();
            let reversed = resolve_transport(
                &scenario,
                &orders,
                turn,
                collision_seed,
                &Default::default(),
            )?;
            assert_eq!(result.paths, reversed.paths);
        }
        Ok(())
    }

    #[test]
    fn seeded_contests_can_admit_different_sides_at_the_same_tick() -> TestResult<()> {
        let (scenario, mut orders) = setup(&[
            ("1", &[(0, 0), (1, 0), (2, 0)]),
            ("6", &[(2, 0), (1, 0), (0, 0)]),
            ("2", &[(0, 1), (1, 1), (2, 1)]),
            ("7", &[(2, 1), (1, 1), (0, 1)]),
        ])?;
        let resolve_seeded =
            |orders: &[UnitOrder]| resolve_transport(&scenario, orders, 1, 1, &Default::default());
        for attack_moves in [false, true] {
            if attack_moves {
                for order in &mut orders {
                    attack_move(order, ArrivalFacing::AlongRoute)?;
                }
            }
            let result = resolve_seeded(&orders)?;
            assert_eq!(
                path(&result, "1")?,
                [Coordinate::new(0, 0), Coordinate::new(1, 0)]
            );
            assert_eq!(path(&result, "6")?, [Coordinate::new(2, 0)]);
            assert_eq!(path(&result, "2")?, [Coordinate::new(0, 1)]);
            assert_eq!(
                path(&result, "7")?,
                [Coordinate::new(2, 1), Coordinate::new(1, 1)]
            );
            assert_eq!(result.stopped.len(), 4);
            let shots: Vec<_> = result
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .collect();
            assert_eq!(shots.len(), if attack_moves { 4 } else { 0 });
            assert!(
                shots
                    .iter()
                    .all(|shot| shot.target_health.after.current() == 12)
            );

            orders.reverse();
            let reversed = resolve_seeded(&orders)?;
            assert_eq!(result.paths, reversed.paths);

            let second_pair: Vec<_> = orders
                .iter()
                .filter(|order| order.path().first().is_some_and(|origin| origin.y() == 1))
                .cloned()
                .collect();
            let single_contest = resolve_seeded(&second_pair)?;
            assert_eq!(path(&result, "2")?, path(&single_contest, "2")?);
            assert_eq!(path(&result, "7")?, path(&single_contest, "7")?);
        }
        Ok(())
    }

    #[test]
    fn dismount_contests_draw_separately_from_initial_movement() -> TestResult<()> {
        let (scenario, orders) = setup(&[("1", &[(0, 0), (1, 0)]), ("6", &[(2, 0), (1, 0)])])?;
        let collision_seed = 3;
        let initial =
            resolve_transport(&scenario, &orders, 1, collision_seed, &Default::default())?;
        let combat = Combat::prepare(&mut scenario.clone(), &[]);
        let dismounted = resolve_dismounts(&scenario, &orders, 1, collision_seed, &combat)?;
        assert_eq!(path(&initial, "1")?.last(), Some(&Coordinate::new(1, 0)));
        assert_eq!(path(&dismounted, "6")?.last(), Some(&Coordinate::new(1, 0)));
        Ok(())
    }

    #[test]
    fn opposing_swaps_stop_and_blocked_departures_propagate()
    -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, orders) = setup(&[
            ("1", &[(0, 0), (1, 0)]),
            ("6", &[(1, 0), (0, 0)]),
            ("2", &[(2, 0), (1, 0)]),
        ])?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(result.stopped.len(), 3);
        let collisions: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| frame.collisions.iter().copied())
            .collect();
        assert_eq!(collisions.len(), 2);
        let enemy = UnitId::parse("6").fixture()?;
        assert!(collisions.iter().all(|collision| {
            [collision.first_unit_id, collision.second_unit_id].contains(&enemy)
        }));
        for order in orders {
            assert_eq!(result.paths[&order.unit_id], vec![order.path()[0]]);
        }
        Ok(())
    }

    #[test]
    fn mountain_entry_uses_the_full_infantry_movement_timeline()
    -> Result<(), Box<dyn std::error::Error>> {
        let (mut scenario, orders) = setup(&[("1", &[(0, 0), (1, 0)])])?;
        scenario.map = Map::from_ascii(".^.").map_err(|error| format!("{error:?}"))?;
        let arrival = arrival_time(&scenario, orders[0].unit_id, orders[0].path())?;
        assert_eq!(arrival.cost, arrival.allowance);
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(path(&result, "1")?, orders[0].path());
        assert_eq!(result.frames[1].duration_ms, MOVEMENT_DURATION_MS);
        Ok(())
    }

    #[test]
    fn resolution_rejects_water_but_accepts_beaches_for_every_unit()
    -> Result<(), Box<dyn std::error::Error>> {
        for kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::Truck,
            UnitKind::FieldGun,
        ] {
            let fixture =
                Scenario::combined_arms_fixture().map_err(|error| format!("{error:?}"))?;
            let id = fixture
                .units
                .iter()
                .find(|unit| unit.kind() == kind)
                .ok_or("missing fixture unit")?
                .id();
            let (mut scenario, orders) = setup(&[(&id, &[(0, 0), (1, 0)])])?;
            scenario.map = Map::from_ascii(".~.").map_err(|error| format!("{error:?}"))?;
            match resolve(&scenario, &orders, 1) {
                Err(ResolutionError::MissingTerrainCost) => {}
                _ => return Err(format!("{kind:?} water route was not rejected").into()),
            }
            scenario.map = Map::from_ascii(".:.").map_err(|error| format!("{error:?}"))?;
            let result = resolve(&scenario, &orders, 1)?;
            assert_eq!(path(&result, &id)?.last(), Some(&Coordinate::new(1, 0)));
        }
        Ok(())
    }

    #[test]
    fn resolution_rejects_vehicle_mountain_routes() -> Result<(), Box<dyn std::error::Error>> {
        for kind in [UnitKind::Tank, UnitKind::Truck, UnitKind::FieldGun] {
            let fixture =
                Scenario::combined_arms_fixture().map_err(|error| format!("{error:?}"))?;
            let id = fixture
                .units
                .iter()
                .find(|unit| unit.kind() == kind)
                .ok_or("missing fixture vehicle")?
                .id();
            let (mut scenario, orders) = setup(&[(&id, &[(0, 0), (1, 0)])])?;
            scenario.map = Map::from_ascii(".^.").map_err(|error| format!("{error:?}"))?;
            assert!(matches!(
                resolve(&scenario, &orders, 1),
                Err(ResolutionError::MissingTerrainCost)
            ));
        }
        Ok(())
    }

    #[test]
    fn terrain_delays_arrival_and_allies_allow_passage() -> Result<(), Box<dyn std::error::Error>> {
        let (mut scenario, orders) = setup(&[("11", &[(0, 0), (1, 0), (2, 0)]), ("1", &[(1, 0)])])?;
        scenario.map = Map::from_ascii(".%.").map_err(|error| format!("{error:?}"))?;
        let result = resolve(&scenario, &orders, 1)?;
        assert!(result.stopped.is_empty());
        assert_eq!(path(&result, "11")?, orders[0].path());
        assert_eq!(result.frames[1].duration_ms, 840);
        assert_eq!(result.frames[2].duration_ms, 420);
        Ok(())
    }

    #[test]
    fn interrupted_allied_passage_stops_at_preceding_free_square()
    -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, orders) = setup(&[
            ("1", &[(0, 0), (1, 0), (2, 0)]),
            ("2", &[(1, 0)]),
            ("14", &[(4, 0), (3, 0), (2, 0), (1, 0), (0, 0)]),
        ])?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(path(&result, "1")?, vec![Coordinate::new(0, 0)]);
        assert_eq!(path(&result, "2")?, vec![Coordinate::new(1, 0)]);
        assert_eq!(path(&result, "14")?.last(), Some(&Coordinate::new(2, 0)));
        let final_units = &result.board.units;
        let infantry = final_units.iter().find(|unit| unit.id() == "1").fixture()?;
        assert_eq!(infantry.supplies().current(), 192);
        let tank = final_units
            .iter()
            .find(|unit| unit.id() == "14")
            .fixture()?;
        assert_eq!(tank.fuel().fixture()?.current, 456);
        let occupied: BTreeSet<_> = final_units
            .iter()
            .filter_map(|unit| unit.board_position())
            .collect();
        assert_eq!(occupied.len(), final_units.len());
        assert!(
            result
                .stopped
                .contains(&UnitId::parse("1").ok_or("invalid fixture id")?)
        );
        assert_eq!(
            result.paths,
            resolve(&scenario, &orders.into_iter().rev().collect::<Vec<_>>(), 1)?.paths
        );
        Ok(())
    }

    #[test]
    fn caught_moving_enemy_stops_before_its_next_arrival() -> Result<(), Box<dyn std::error::Error>>
    {
        let (scenario, orders) = setup(&[
            ("11", &[(0, 1), (1, 1), (2, 1), (3, 1)]),
            ("6", &[(2, 0), (2, 1), (2, 2)]),
        ])?;
        let result = resolve(&scenario, &orders, 1)?;
        // Departures at the same boundary allow a crossing when it is not a swap.
        assert_eq!(path(&result, "11")?.last(), Some(&Coordinate::new(3, 1)));
        assert!(result.stopped.is_empty());
        let (scenario, orders) = setup(&[
            ("11", &[(0, 1), (1, 1), (2, 1), (3, 1), (4, 1)]),
            ("6", &[(3, 0), (3, 1), (3, 2)]),
        ])?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(result.stopped.len(), 2);
        assert_eq!(path(&result, "11")?.last(), Some(&Coordinate::new(3, 1)));
        assert_eq!(path(&result, "6")?.len(), 1);
        Ok(())
    }
    #[test]
    fn attack_move_stops_at_first_enemy_and_charges_only_traveled_edges()
    -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, mut orders) = setup(&[("1", &[(0, 0), (1, 0), (2, 0)]), ("6", &[(2, 0)])])?;
        attack_move(&mut orders[0], ArrivalFacing::AlongRoute)?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(
            path(&result, "1")?,
            vec![Coordinate::new(0, 0), Coordinate::new(1, 0)]
        );
        let shots: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .collect();
        assert_eq!(shots.len(), 1);
        assert_eq!(shots[0].kind, CombatKind::AttackMove);
        assert_eq!(shots[0].destination, Coordinate::new(2, 0));
        assert_eq!(shots[0].target_health.after.current(), 2);
        let units = &result.board.units;
        assert_eq!(
            units
                .iter()
                .find(|unit| unit.id() == "1")
                .ok_or("missing attacker")?
                .supplies()
                .current(),
            175
        );
        let target = units.iter().find(|unit| unit.id() == "6").fixture()?;
        assert_eq!(target.supplies().current(), 192);
        assert_eq!(target.hit_points().current(), 2);
        Ok(())
    }

    #[test]
    fn attack_move_keeps_contact_while_an_allied_truck_passes() -> TestResult<()> {
        let scenario = MapDefinition::parse(
            r#"{
                "width": 8, "height": 2, "theme": "GreenForest", "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 2, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                    {"id": 3, "position": {"x": 4, "y": 0}, "playerNumber": "Player2", "kind": "Truck"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        for passing in [true, false] {
            let mut truck_path = vec![
                Coordinate::new(0, 1),
                Coordinate::new(1, 1),
                Coordinate::new(2, 1),
            ];
            if passing {
                truck_path.push(Coordinate::new(2, 0));
            }
            let mut orders = Vec::new();
            for (id, path, attacking) in [
                ("1", (1..=7).map(|x| Coordinate::new(x, 1)).collect(), true),
                ("2", truck_path.clone(), false),
                (
                    "3",
                    vec![
                        Coordinate::new(4, 0),
                        Coordinate::new(4, 1),
                        Coordinate::new(3, 1),
                        Coordinate::new(2, 1),
                    ],
                    false,
                ),
            ] {
                let mut order = UnitOrder::movement(UnitId::parse(id).fixture()?, path)?;
                if attacking {
                    attack_move(&mut order, ArrivalFacing::AlongRoute)?;
                }
                orders.push(order);
            }
            for turn in [1, 2] {
                let result = resolve(&scenario, &orders, turn)?;
                let expected_tank_path = if passing {
                    vec![Coordinate::new(1, 1), Coordinate::new(2, 1)]
                } else {
                    vec![Coordinate::new(1, 1)]
                };
                assert_eq!(path(&result, "1")?, expected_tank_path);
                assert_eq!(path(&result, "2")?, truck_path);
                let shots: Vec<_> = result
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .collect();
                assert_eq!(shots.len(), usize::from(passing));
                if passing {
                    let shot = shots.first().fixture()?;
                    assert_eq!(shot.kind, CombatKind::AttackMove);
                    assert_eq!(shot.origin, Coordinate::new(2, 1));
                    assert_eq!(shot.destination, Coordinate::new(3, 1));
                    assert!(shot.target_health.after.current() < 16);
                    let tank = result
                        .frames
                        .last()
                        .fixture()?
                        .units
                        .iter()
                        .find(|unit| unit.id() == "1")
                        .fixture()?;
                    assert_eq!(tank.fuel().fixture()?.current, 484);
                }
                let final_units: Vec<_> = result
                    .frames
                    .last()
                    .fixture()?
                    .units
                    .iter()
                    .filter(|unit| unit.is_alive())
                    .collect();
                let occupied: BTreeSet<_> = final_units
                    .iter()
                    .filter_map(|unit| unit.board_position())
                    .collect();
                assert_eq!(occupied.len(), final_units.len());
                let reversed = resolve(
                    &scenario,
                    &orders.iter().rev().cloned().collect::<Vec<_>>(),
                    turn,
                )?;
                assert_eq!(result.paths, reversed.paths);
                assert_eq!(
                    serde_json::to_value(&result.frames)?,
                    serde_json::to_value(&reversed.frames)?
                );
            }
        }
        Ok(())
    }

    #[test]
    fn tank_column_preserves_its_leaders_contact() -> TestResult<()> {
        use crate::scenario::Direction;

        let scenario = MapDefinition::parse(
            r#"{
                "width": 9, "height": 1, "theme": "GreenForest", "features": [], "depots": [],
                "units": [
                    {"id": 4, "position": {"x": 2, "y": 0}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 6, "position": {"x": 1, "y": 0}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 5, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 20, "position": {"x": 6, "y": 0}, "playerNumber": "Player2", "kind": "Tank", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let mut hill_scenario = scenario.clone();
        hill_scenario.map = Map::new(
            9,
            1,
            Terrain::Plain,
            BTreeMap::from([(Coordinate::new(4, 0), Terrain::Hills)]),
        )
        .fixture()?;
        for scenario in [&scenario, &hill_scenario] {
            for advancing_enemy in [false, true] {
                for leader_attacks in [false, true] {
                    let mut orders = Vec::new();
                    for (id, start, attacking) in
                        [("4", 2, leader_attacks), ("6", 1, true), ("5", 0, false)]
                    {
                        let mut order = UnitOrder::movement(
                            UnitId::parse(id).fixture()?,
                            (start..=start + 5).map(|x| Coordinate::new(x, 0)).collect(),
                        )?;
                        if attacking {
                            attack_move(&mut order, ArrivalFacing::Face(Direction::East))?;
                        }
                        orders.push(order);
                    }
                    orders.push(UnitOrder::movement(
                        UnitId::parse("20").fixture()?,
                        if advancing_enemy {
                            (1..=6).rev().map(|x| Coordinate::new(x, 0)).collect()
                        } else {
                            vec![Coordinate::new(6, 0)]
                        },
                    )?);
                    for (collision_seed, contested_leader_x) in [(0, 4), (1, 3)] {
                        let resolve_column = |orders: &[UnitOrder]| {
                            resolve_transport(
                                scenario,
                                orders,
                                1,
                                collision_seed,
                                &Default::default(),
                            )
                        };
                        let result = resolve_column(&orders)?;
                        let leader_x = if advancing_enemy {
                            contested_leader_x
                        } else {
                            5
                        };
                        for (id, offset) in [("4", 0), ("6", 1), ("5", 2)] {
                            assert_eq!(
                                path(&result, id)?.last(),
                                Some(&Coordinate::new(leader_x - offset, 0))
                            );
                        }
                        let shots: Vec<_> = result
                            .frames
                            .iter()
                            .flat_map(|frame| &frame.shots)
                            .collect();
                        assert_eq!(shots.len(), usize::from(leader_attacks));
                        if leader_attacks {
                            let shot = shots.first().fixture()?;
                            assert_eq!(shot.attacker.id(), "4");
                            assert_eq!(shot.target.id(), "20");
                            assert_eq!(shot.origin, Coordinate::new(leader_x, 0));
                            assert_eq!(shot.destination, Coordinate::new(leader_x + 1, 0));
                            assert!(shot.target_health.after.current() < 16);
                        }
                        let final_frame = result.frames.last().fixture()?;
                        let positions: Vec<_> = final_frame
                            .units
                            .iter()
                            .filter(|unit| unit.is_alive())
                            .filter_map(Unit::board_position)
                            .collect();
                        assert_eq!(
                            positions.iter().collect::<BTreeSet<_>>().len(),
                            positions.len()
                        );
                        let reversed =
                            resolve_column(&orders.iter().rev().cloned().collect::<Vec<_>>())?;
                        assert_eq!(result.paths, reversed.paths);
                        assert_eq!(
                            serde_json::to_value(&result.frames)?,
                            serde_json::to_value(&reversed.frames)?
                        );
                    }
                }
            }
        }
        Ok(())
    }

    #[test]
    fn attack_move_interrupted_during_allied_passage_loses_contact()
    -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, mut orders) = setup(&[
            ("11", &[(0, 0), (1, 0), (2, 0), (3, 0)]),
            ("1", &[(1, 0)]),
            ("6", &[(2, 0)]),
        ])?;
        attack_move(&mut orders[0], ArrivalFacing::AlongRoute)?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(path(&result, "11")?, vec![Coordinate::new(0, 0)]);
        let shots: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .collect();
        assert!(shots.is_empty());
        let units = &result.frames.last().ok_or("missing frame")?.units;
        assert_eq!(
            units
                .iter()
                .find(|unit| unit.id() == "11")
                .ok_or("missing attacker")?
                .fuel()
                .ok_or("missing fuel")?
                .current,
            512
        );
        let occupied: BTreeSet<_> = units
            .iter()
            .filter_map(|unit| unit.board_position())
            .collect();
        assert_eq!(occupied.len(), units.len());
        assert_eq!(
            units
                .iter()
                .find(|unit| unit.id() == "6")
                .ok_or("missing target")?
                .hit_points()
                .current(),
            16
        );
        Ok(())
    }

    #[test]
    fn attack_move_fires_at_an_enemy_directly_ahead_of_its_destination()
    -> Result<(), Box<dyn std::error::Error>> {
        for attacker in ["1", "11"] {
            for (destination, enemy) in [
                ((3, 2), (3, 1)),
                ((4, 3), (5, 3)),
                ((3, 4), (3, 5)),
                ((2, 3), (1, 3)),
            ] {
                let route = [(3, 3), destination];
                let defender = [enemy];
                let (scenario, mut orders) = setup(&[(attacker, &route), ("6", &defender)])?;
                attack_move(&mut orders[0], ArrivalFacing::AlongRoute)?;
                let result = resolve(&scenario, &orders, 1)?;
                assert_eq!(path(&result, attacker)?, orders[0].path());
                let shots: Vec<_> = result
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .collect();
                assert_eq!(shots.len(), 1);
                let shot = shots.first().ok_or("missing final contact")?;
                assert_eq!(shot.kind, CombatKind::AttackMove);
                assert_eq!(shot.origin, Coordinate::new(destination.0, destination.1));
                assert_eq!(shot.destination, Coordinate::new(enemy.0, enemy.1));
                let damage = if attacker == "11" { 16 } else { 14 };
                assert_eq!(shot.target_health.after.current(), 16 - damage);
                let unit = result
                    .frames
                    .last()
                    .ok_or("missing frame")?
                    .units
                    .iter()
                    .find(|unit| unit.id() == attacker)
                    .ok_or("missing attacker")?;
                let supplies = if attacker == "11" { 96 } else { 175 };
                assert_eq!(unit.supplies().current(), supplies);
                assert_eq!(result.stopped.len(), 2);
            }
        }
        Ok(())
    }

    #[test]
    fn completed_attack_moves_turn_and_fire_in_the_chosen_direction()
    -> Result<(), Box<dyn std::error::Error>> {
        use crate::scenario::Direction;
        for attacker in ["1", "11"] {
            for (direction, enemy) in [
                (Direction::North, (4, 2)),
                (Direction::South, (4, 4)),
                (Direction::West, (3, 3)),
            ] {
                let (scenario, mut orders) =
                    setup(&[(attacker, &[(3, 3), (4, 3)]), ("6", &[enemy])])?;
                attack_move(&mut orders[0], ArrivalFacing::Face(direction))?;
                let result = resolve(&scenario, &orders, 1)?;
                let shots: Vec<_> = result
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .collect();
                assert_eq!(shots.len(), 1);
                assert_eq!(
                    shots
                        .first()
                        .ok_or("missing chosen-direction shot")?
                        .destination,
                    Coordinate::new(enemy.0, enemy.1)
                );
                let arrived = result
                    .frames
                    .last()
                    .ok_or("missing final frame")?
                    .units
                    .iter()
                    .find(|unit| unit.id() == attacker)
                    .ok_or("missing attacker")?;
                assert_eq!(arrived.direction(), Some(direction));
                assert_eq!(path(&result, attacker)?, orders[0].path());
            }
        }
        Ok(())
    }

    #[test]
    fn final_facing_applies_without_a_target_but_not_after_early_contact()
    -> Result<(), Box<dyn std::error::Error>> {
        use crate::scenario::Direction;
        for (enemy, interrupted) in [((8, 8), false), ((5, 3), false), ((4, 3), true)] {
            let (scenario, mut orders) =
                setup(&[("1", &[(2, 3), (3, 3), (4, 3)]), ("6", &[enemy])])?;
            attack_move(&mut orders[0], ArrivalFacing::Face(Direction::North))?;
            let result = resolve(&scenario, &orders, 1)?;
            let arrived = result
                .frames
                .last()
                .ok_or("missing final frame")?
                .units
                .iter()
                .find(|unit| unit.id() == "1")
                .ok_or("missing attacker")?;
            assert_eq!(
                arrived.direction(),
                Some(if interrupted {
                    Direction::East
                } else {
                    Direction::North
                })
            );
            assert_eq!(
                arrived.board_position(),
                Some(Coordinate::new(if interrupted { 3 } else { 4 }, 3))
            );
            assert_eq!(
                result.frames.iter().flat_map(|frame| &frame.shots).count(),
                usize::from(interrupted)
            );
        }
        Ok(())
    }

    #[test]
    fn final_attack_contact_requires_an_adjacent_enemy_ahead()
    -> Result<(), Box<dyn std::error::Error>> {
        for (target, enemy, attack) in [
            ("6", (3, 2), true),  // Beside.
            ("6", (2, 3), true),  // Behind.
            ("6", (4, 2), true),  // Diagonal.
            ("6", (5, 3), true),  // Two tiles ahead.
            ("2", (4, 3), true),  // Ally.
            ("6", (4, 3), false), // Ordinary move.
        ] {
            let defender = [enemy];
            let (scenario, mut orders) = setup(&[("1", &[(2, 3), (3, 3)]), (target, &defender)])?;
            if attack {
                attack_move(&mut orders[0], ArrivalFacing::AlongRoute)?;
            }
            let result = resolve(&scenario, &orders, 1)?;
            assert!(result.frames.iter().all(|frame| frame.shots.is_empty()));
        }
        Ok(())
    }

    #[test]
    fn final_attack_contact_interrupts_only_visible_enemies() -> TestResult<()> {
        for (terrain, revealed, fires) in [
            ("....", false, true),
            ("..#.", false, false),
            ("..#.", true, true),
        ] {
            let (mut scenario, mut orders) =
                setup(&[("11", &[(0, 0), (1, 0)]), ("6", &[(2, 0), (3, 0)])])?;
            scenario.map = Map::from_ascii(terrain).map_err(|error| format!("{error:?}"))?;
            if revealed {
                scenario
                    .units
                    .iter_mut()
                    .find(|unit| unit.id() == "6")
                    .fixture()?
                    .reveal_position();
            }
            attack_move(&mut orders[0], ArrivalFacing::AlongRoute)?;
            let result = resolve(&scenario, &orders, 1)?;
            let enemy_position = Coordinate::new(if fires { 2 } else { 3 }, 0);
            assert_eq!(path(&result, "6")?.last(), Some(&enemy_position));
            assert_eq!(
                result.frames.iter().flat_map(|frame| &frame.shots).count(),
                usize::from(fires)
            );
        }
        Ok(())
    }

    #[test]
    fn opposing_attack_moves_finishing_adjacent_fire_simultaneously()
    -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, mut orders) = setup(&[("1", &[(0, 0), (1, 0)]), ("6", &[(3, 0), (2, 0)])])?;
        for order in &mut orders {
            attack_move(order, ArrivalFacing::AlongRoute)?;
        }
        for turn in [1, 2] {
            let result = resolve(&scenario, &orders, turn)?;
            let volley = result
                .frames
                .iter()
                .find(|frame| !frame.shots.is_empty())
                .ok_or("missing volley")?;
            assert_eq!(volley.shots.len(), 2);
            assert!(
                volley
                    .shots
                    .iter()
                    .all(|shot| shot.attacker_health.after.current() == 12
                        && shot.target_health.after.current() == 12)
            );
            orders.reverse();
            let reversed = resolve(&scenario, &orders, turn)?;
            assert_eq!(result.paths, reversed.paths);
            let health = |resolution: &MovementResolution| {
                resolution.frames.last().map(|frame| {
                    frame
                        .units
                        .iter()
                        .map(|unit| unit.hit_points().current())
                        .collect::<Vec<_>>()
                })
            };
            assert_eq!(health(&result), health(&reversed));
        }
        Ok(())
    }

    #[test]
    fn in_place_attack_moves_allow_replies_through_the_current_front() -> TestResult<()> {
        let red = [(7, 8)].as_slice();
        let blue = [(8, 8)].as_slice();
        for (red_path, blue_path, expected_damage) in [
            (red, &[(8, 8), (7, 8)][..], &[4, 4][..]),
            (&[(7, 8), (8, 8)][..], blue, &[4, 4][..]),
            (red, blue, &[4, 4][..]),
            // Blue faces north during the advance, even with a final facing of west.
            (red, &[(8, 8), (8, 7)][..], &[12][..]),
            // A northwest staircase also covers the west edge on its first step.
            (red, &[(8, 8), (8, 7), (7, 7), (7, 6)][..], &[5, 4][..]),
        ] {
            let (scenario, mut orders) = setup(&[("11", red_path), ("14", blue_path)])?;
            attack_move(
                orders.first_mut().fixture()?,
                ArrivalFacing::Face(Direction::East),
            )?;
            attack_move(
                orders.last_mut().fixture()?,
                ArrivalFacing::Face(Direction::West),
            )?;
            let result = resolve(&scenario, &orders, 2)?;
            let mut volleys = result.frames.iter().filter(|frame| !frame.shots.is_empty());
            let volley = volleys.next().fixture()?;
            let damage: Vec<_> = volley.shots.iter().map(|shot| shot.damage).collect();
            assert_eq!(damage, expected_damage);
            assert!(volleys.next().is_none());
            assert_eq!(path(&result, "11")?, [Coordinate::new(7, 8)]);
            assert_eq!(path(&result, "14")?, [Coordinate::new(8, 8)]);
            assert!(
                result
                    .frames
                    .iter()
                    .all(|frame| frame.collisions.is_empty())
            );
        }
        Ok(())
    }

    #[test]
    fn an_attack_move_endpoint_exchanges_fire_with_a_head_on_advancer() -> TestResult<()> {
        for (continuing_route, expected_damage) in [
            (&[(0, 1), (1, 1), (2, 1), (3, 1)][..], &[4, 4][..]),
            (&[(1, 0), (1, 1), (1, 2)][..], &[12][..]),
        ] {
            let (scenario, mut orders) =
                setup(&[("11", continuing_route), ("14", &[(3, 1), (2, 1)])])?;
            for order in &mut orders {
                attack_move(order, ArrivalFacing::AlongRoute)?;
            }
            let result = resolve(&scenario, &orders, 1)?;
            assert_eq!(path(&result, "11")?, orders.first().fixture()?.path()[..2]);
            assert_eq!(path(&result, "14")?, orders.last().fixture()?.path());
            let volleys: Vec<_> = result
                .frames
                .iter()
                .filter(|frame| !frame.shots.is_empty())
                .collect();
            let [volley] = volleys.as_slice() else {
                return Err("expected one volley".into());
            };
            let damage: Vec<_> = volley.shots.iter().map(|shot| shot.damage).collect();
            assert_eq!(damage, expected_damage);
            assert!(
                result
                    .frames
                    .iter()
                    .all(|frame| frame.collisions.is_empty())
            );
        }
        Ok(())
    }

    #[test]
    fn attack_move_passes_allies_and_misses_departing_enemies()
    -> Result<(), Box<dyn std::error::Error>> {
        for paths in [
            vec![("11", &[(0, 0), (1, 0), (2, 0)][..]), ("1", &[(1, 0)][..])],
            vec![
                ("1", &[(0, 0), (1, 0), (2, 0)][..]),
                ("6", &[(1, 0), (2, 0), (2, 1)][..]),
            ],
        ] {
            let (scenario, mut orders) = setup(&paths)?;
            attack_move(&mut orders[0], ArrivalFacing::AlongRoute)?;
            let result = resolve(&scenario, &orders, 1)?;
            assert!(result.frames.iter().all(|frame| frame.shots.is_empty()));
            assert_eq!(
                result.paths.get(&orders[0].unit_id).ok_or("missing path")?,
                orders[0].path()
            );
        }
        Ok(())
    }

    #[test]
    fn attack_moves_fire_simultaneously_on_swaps_and_contested_arrivals()
    -> Result<(), Box<dyn std::error::Error>> {
        for paths in [
            vec![("1", &[(0, 0), (1, 0)][..]), ("6", &[(1, 0), (0, 0)][..])],
            vec![
                ("1", &[(0, 0), (1, 0), (2, 0)][..]),
                ("6", &[(2, 0), (1, 0), (0, 0)][..]),
            ],
        ] {
            let (scenario, mut orders) = setup(&paths)?;
            for order in &mut orders {
                attack_move(order, ArrivalFacing::AlongRoute)?;
            }
            for turn in [1, 2] {
                let result = resolve(&scenario, &orders, turn)?;
                let shots: Vec<_> = result
                    .frames
                    .iter()
                    .flat_map(|frame| &frame.shots)
                    .collect();
                assert_eq!(shots.len(), 2);
                assert!(
                    shots
                        .iter()
                        .all(|shot| shot.target_health.after.current() == 12
                            && shot.attacker_health.after.current() == 12)
                );
                assert_eq!(result.stopped.len(), 2);
                orders.reverse();
                let reversed = resolve(&scenario, &orders, turn)?;
                assert_eq!(result.paths, reversed.paths);
                assert_eq!(
                    result
                        .frames
                        .last()
                        .ok_or("missing frame")?
                        .units
                        .iter()
                        .map(|unit| unit.hit_points().current())
                        .collect::<Vec<_>>(),
                    reversed
                        .frames
                        .last()
                        .ok_or("missing frame")?
                        .units
                        .iter()
                        .map(|unit| unit.hit_points().current())
                        .collect::<Vec<_>>()
                );
            }
        }
        Ok(())
    }

    #[test]
    fn frontal_tank_contact_requires_reciprocal_fire_and_both_fronts() -> TestResult<()> {
        for (first_path, second_path, expected) in [
            (&[(2, 2), (3, 2)][..], &[(3, 2), (2, 2)][..], &[4, 4][..]),
            // Both contest the square, but only one faces the other head-on.
            // Neither shot gets the mutual frontal reduction.
            (&[(2, 2), (3, 2)][..], &[(3, 3), (3, 2)][..], &[12, 7][..]),
            (
                &[(2, 2), (3, 2), (3, 1), (4, 1)][..],
                &[(3, 2), (2, 2), (2, 3), (1, 3)][..],
                &[5, 5][..],
            ),
        ] {
            let (scenario, mut orders) = setup(&[("11", first_path), ("14", second_path)])?;
            for order in &mut orders {
                attack_move(order, ArrivalFacing::AlongRoute)?;
            }
            let result = resolve(&scenario, &orders, 1)?;
            assert_eq!(result.stopped.len(), 2);
            let damage: Vec<_> = result
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .map(|shot| shot.damage)
                .collect();
            assert_eq!(damage, expected);
        }

        let (mut scenario, mut orders) =
            setup(&[("11", &[(2, 2), (3, 2)]), ("14", &[(3, 2), (2, 2)])])?;
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "14")
            .fixture()?
            .spend_supplies(180);
        for order in &mut orders {
            attack_move(order, ArrivalFacing::AlongRoute)?;
        }
        let result = resolve(&scenario, &orders, 1)?;
        let damage: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .map(|shot| shot.damage)
            .collect();
        assert_eq!(damage, [16]);
        Ok(())
    }

    #[test]
    fn attack_move_fires_at_a_truck_colliding_from_its_current_front() -> TestResult<()> {
        let tank_origin = Coordinate::new(0, 0);
        let tank_position = Coordinate::new(1, 0);
        let truck_origin = Coordinate::new(3, 0);
        let truck_position = Coordinate::new(2, 0);
        for (next_step, fires) in [((2, 0), true), ((1, 1), false)] {
            let (scenario, mut orders) = setup(&[
                ("11", &[(0, 0), (1, 0), next_step]),
                ("9", &[(3, 0), (2, 0), (1, 0)]),
            ])?;
            attack_move(orders.first_mut().fixture()?, ArrivalFacing::AlongRoute)?;
            let result = resolve(&scenario, &orders, 1)?;
            assert_eq!(path(&result, "11")?, [tank_origin, tank_position]);
            assert_eq!(path(&result, "9")?, [truck_origin, truck_position]);
            assert_eq!(result.stopped.len(), 2);

            let shots: Vec<_> = result
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .collect();
            assert_eq!(shots.len(), usize::from(fires), "next step {next_step:?}");
            if let Some(shot) = shots.first() {
                assert_eq!(shot.kind, CombatKind::AttackMove);
                assert_eq!(shot.origin, tank_position);
                assert_eq!(shot.destination, truck_position);
                assert_eq!(shot.target_health.after.current(), 0);
            }
        }
        Ok(())
    }

    #[test]
    fn completed_attack_move_fires_only_on_a_later_frontal_collision() -> TestResult<()> {
        // The tank completes its four-step route while the truck is still three tiles away.
        let tank: Vec<_> = (0..=4).map(|x| (x, 0)).collect();
        let truck: Vec<_> = (4..=11).rev().map(|x| (x, 0)).collect();
        for facing in [Direction::East, Direction::South] {
            let (scenario, mut orders) = setup(&[("11", &tank), ("9", &truck)])?;
            attack_move(orders.first_mut().fixture()?, ArrivalFacing::Face(facing))?;
            let result = resolve(&scenario, &orders, 1)?;
            let collision = result
                .frames
                .iter()
                .position(|frame| !frame.collisions.is_empty())
                .fixture()?;
            let shots = result.frames.iter().flat_map(|frame| &frame.shots);
            if facing == Direction::South {
                assert_eq!(shots.count(), 0);
                continue;
            }
            assert_eq!(shots.count(), 1);
            let volley = result.frames.get(collision + 1).fixture()?;
            let shot = volley.shots.first().fixture()?;
            assert_eq!(shot.kind, CombatKind::AttackMove);
            assert_eq!(shot.origin, Coordinate::new(4, 0));
            assert_eq!(shot.destination, Coordinate::new(5, 0));
            assert_eq!(shot.target_health.after.current(), 0);
        }
        Ok(())
    }

    #[test]
    fn completed_attack_move_leaves_side_traffic_unchanged() -> TestResult<()> {
        // The truck must back up behind its ally. Its final route never reaches the tank.
        let (scenario, mut orders) = setup(&[
            ("11", &[(0, 1), (1, 1)]),
            ("9", &[(4, 1), (3, 1), (2, 1), (1, 1)]),
            ("6", &[(2, 1)]),
        ])?;
        attack_move(
            orders.first_mut().fixture()?,
            ArrivalFacing::Face(Direction::South),
        )?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(path(&result, "9")?.last(), Some(&Coordinate::new(3, 1)));
        assert!(
            result
                .frames
                .iter()
                .all(|frame| frame.collisions.is_empty())
        );
        Ok(())
    }

    #[test]
    fn contested_step_and_later_frontal_entry_are_separate_encounters() -> TestResult<()> {
        let scenario = MapDefinition::parse(
            r#"{
                "width": 5, "height": 3, "theme": "GreenForest", "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                    {"id": 2, "position": {"x": 1, "y": 2}, "playerNumber": "Player2", "kind": "Tank", "direction": "North"},
                    {"id": 3, "position": {"x": 4, "y": 1}, "playerNumber": "Player2", "kind": "Tank", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let start = Coordinate::new(0, 1);
        let contested = Coordinate::new(1, 1);
        let south = Coordinate::new(1, 2);
        let east = Coordinate::new(2, 1);
        let mut red = UnitOrder::movement(UnitId::parse("1").fixture()?, vec![start, contested])?;
        attack_move(&mut red, ArrivalFacing::Face(Direction::East))?;
        let mut orders = [
            red,
            UnitOrder::movement(
                UnitId::parse("2").fixture()?,
                vec![south, contested, Coordinate::new(1, 0)],
            )?,
            UnitOrder::movement(
                UnitId::parse("3").fixture()?,
                vec![
                    Coordinate::new(4, 1),
                    Coordinate::new(3, 1),
                    east,
                    contested,
                ],
            )?,
        ];
        for (seed, expected) in [
            (4, vec![(contested, south), (contested, east)]),
            (0, vec![(start, contested)]),
        ] {
            let run = |orders: &[UnitOrder]| {
                resolve_transport(&scenario, orders, 1, seed, &Default::default())
            };
            let result = run(&orders)?;
            let mut encounters = Vec::new();
            for frame in result.frames.iter().filter(|frame| !frame.shots.is_empty()) {
                let [shot] = frame.shots.as_slice() else {
                    return Err("expected one tank shot per encounter".into());
                };
                assert_eq!(shot.attacker.id(), "1");
                encounters.push((shot.origin, shot.destination));
            }
            assert_eq!(encounters, expected);
            orders.reverse();
            assert_eq!(
                serde_json::to_value(&result.frames)?,
                serde_json::to_value(&run(&orders)?.frames)?
            );
        }
        Ok(())
    }

    #[test]
    fn contested_arrival_turns_after_the_exchange_before_later_collisions() -> TestResult<()> {
        let (scenario, mut orders) = setup(&[
            ("11", &[(0, 1), (1, 1)]),
            ("14", &[(2, 1), (1, 1)]),
            ("9", &[(1, 4), (1, 3), (1, 2), (1, 1)]),
        ])?;
        attack_move(
            orders.first_mut().fixture()?,
            ArrivalFacing::Face(Direction::South),
        )?;
        attack_move(
            orders.get_mut(1).fixture()?,
            ArrivalFacing::Face(Direction::North),
        )?;
        let result = resolve_transport(&scenario, &orders, 1, 4, &Default::default())?;
        let mut volleys = result.frames.iter().filter(|frame| !frame.shots.is_empty());
        let opening = volleys.next().fixture()?;
        assert_eq!(opening.shots.len(), 2);
        assert!(opening.shots.iter().all(|shot| shot.damage == 4));
        let [later] = volleys.next().fixture()?.shots.as_slice() else {
            return Err("expected one later frontal shot".into());
        };
        assert_eq!(later.attacker.id(), "11");
        assert_eq!(later.attacker.direction(), Some(Direction::South));
        assert_eq!(later.attacker_health.before.current(), 12);
        assert_eq!(later.target.id(), "9");
        assert!(volleys.next().is_none());
        Ok(())
    }

    #[test]
    fn attack_move_stopped_short_defends_its_advance_heading() -> TestResult<()> {
        let (scenario, mut orders) = setup(&[
            ("11", &[(0, 1), (1, 1), (2, 1)]),
            ("9", &[(1, 1)]),
            ("10", &[(4, 1), (3, 1), (2, 1), (1, 1), (0, 1)]),
        ])?;
        attack_move(
            orders.first_mut().fixture()?,
            ArrivalFacing::Face(Direction::North),
        )?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(path(&result, "11")?, [Coordinate::new(0, 1)]);
        let targets: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .map(|shot| shot.target.id())
            .collect();
        assert_eq!(targets, ["9", "10"]);
        Ok(())
    }

    #[test]
    fn later_side_entry_is_a_flank_even_on_the_same_square() -> TestResult<()> {
        let (scenario, mut orders) =
            setup(&[("11", &[(0, 1), (1, 1)]), ("14", &[(1, 3), (1, 2), (1, 1)])])?;
        attack_move(
            orders.first_mut().fixture()?,
            ArrivalFacing::Face(Direction::East),
        )?;
        attack_move(
            orders.get_mut(1).fixture()?,
            ArrivalFacing::Face(Direction::North),
        )?;
        let result = resolve(&scenario, &orders, 1)?;
        let shots: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .collect();
        let [shot] = shots.as_slice() else {
            return Err("only the flanking tank should fire".into());
        };
        assert_eq!(shot.attacker.id(), "14");
        assert!(shot.flank_bonus);
        Ok(())
    }

    #[test]
    fn completed_attack_move_can_fire_again_after_its_arrival_shot() -> TestResult<()> {
        let (scenario, mut orders) = setup(&[
            ("11", &[(0, 0), (1, 0)]),
            ("9", &[(2, 0)]),
            ("10", &[(4, 0), (3, 0), (2, 0), (1, 0)]),
        ])?;
        attack_move(orders.first_mut().fixture()?, ArrivalFacing::AlongRoute)?;
        let result = resolve(&scenario, &orders, 1)?;
        let shots: Vec<_> = result
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .collect();
        let [arrival, collision] = shots.as_slice() else {
            return Err("expected shots on arrival and later collision".into());
        };
        assert_eq!(arrival.target.id(), "9");
        assert_eq!(collision.target.id(), "10");
        assert!(
            result
                .frames
                .iter()
                .any(|frame| !frame.collisions.is_empty())
        );
        Ok(())
    }

    #[test]
    fn forest_reveals_follow_settled_enemy_occupancy() -> TestResult<()> {
        let initial = MapDefinition::parse(
            r#"{
                "width": 3, "height": 1, "theme": "GreenForest", "depots": [],
                "features": [
                    {"position": {"x": 0, "y": 0}, "terrain": "Forest"},
                    {"position": {"x": 1, "y": 0}, "terrain": "Forest"},
                    {"position": {"x": 2, "y": 0}, "terrain": "Forest"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 2, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let friendly = UnitId::parse("1").fixture()?;
        let enemy = UnitId::parse("2").fixture()?;
        for (enemy_origin, enemy_destination, turn, revealed) in [
            (1, 0, 1, &[friendly, enemy][..]), // Opposing swap.
            (2, 1, 1, &[friendly][..]),        // Player 1 wins the forest tile.
            (2, 1, 2, &[enemy][..]),           // Player 2 wins the forest tile.
            (1, 2, 1, &[][..]),                // Enemy vacates the forest tile in time.
        ] {
            let mut scenario = initial.clone();
            let origin = Coordinate::new(enemy_origin, 0);
            let destination = Coordinate::new(enemy_destination, 0);
            scenario
                .units
                .iter_mut()
                .find(|unit| unit.unit_id() == enemy)
                .fixture()?
                .move_to(origin);
            let orders = [
                UnitOrder::movement(friendly, vec![Coordinate::new(0, 0), Coordinate::new(1, 0)])?,
                UnitOrder::movement(enemy, vec![origin, destination])?,
            ];
            let result = resolve(&scenario, &orders, turn)?;
            let revealed_units: Vec<_> = result
                .board
                .units
                .iter()
                .filter(|unit| unit.position_revealed())
                .map(Unit::unit_id)
                .collect();
            assert_eq!(revealed_units, revealed);
            assert!(result.frames.iter().all(|frame| frame.shots.is_empty()));
        }
        Ok(())
    }

    #[test]
    fn attack_move_finds_a_concealed_enemy_without_revealing_its_route()
    -> Result<(), Box<dyn std::error::Error>> {
        let (mut scenario, mut orders) =
            setup(&[("1", &[(0, 0), (1, 0), (2, 0)]), ("6", &[(1, 0)])])?;
        scenario.map = Map::from_ascii(".#.").map_err(|error| format!("{error:?}"))?;
        attack_move(&mut orders[0], ArrivalFacing::AlongRoute)?;
        let result = resolve(&scenario, &orders, 1)?;
        assert_eq!(path(&result, "1")?.len(), 1);
        let resolution = crate::turns::TurnResolution {
            reports: Vec::new(),
            turn_number: 1,
            events: Vec::new(),
            frames: result.frames,
        };
        let visible = crate::visibility::visible_tiles(&scenario, PlayerNumber::Player1);
        let observed = crate::visibility::observed_resolution(
            &scenario,
            PlayerNumber::Player1,
            &visible,
            &resolution,
        );
        let shot = observed
            .frames
            .iter()
            .flat_map(|frame| &frame.shots)
            .next()
            .ok_or("missing encounter")?;
        assert_eq!(shot.target.id(), "6");
        assert!(shot.target.resources().is_none());
        Ok(())
    }

    #[test]
    fn invalid_resolution_inputs_return_errors() -> Result<(), Box<dyn std::error::Error>> {
        let (scenario, orders) = setup(&[("1", &[(0, 0), (1, 0)])])?;
        let mut missing = scenario.clone();
        missing.units.clear();
        assert_eq!(
            resolve(&missing, &orders, 1).err(),
            Some(ResolutionError::MissingUnit)
        );
        let mut invalid = orders.clone();
        invalid[0] = UnitOrder::movement(
            invalid[0].unit_id,
            vec![Coordinate::new(0, 0), Coordinate::new(17, 0)],
        )?;
        assert_eq!(
            resolve(&scenario, &invalid, 1).err(),
            Some(ResolutionError::MissingTerrain)
        );
        invalid = vec![orders[0].clone(), orders[0].clone()];
        assert_eq!(
            resolve(&scenario, &invalid, 1).err(),
            Some(ResolutionError::DuplicateOrder)
        );
        assert_eq!(
            scenario.units[0].board_position(),
            Some(Coordinate::new(0, 0))
        );
        Ok(())
    }
}
