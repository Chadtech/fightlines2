//! Frontier-3 ranks legal whole-turn plans, then local tactical edits,
//! then logistics alternatives. Only the winner changes the bot's memory.
mod missions;
mod operations;
mod options;
mod tactics;

use super::{
    EnemyMemory, ForecastTurn,
    artillery_spotters::CONTACT_POLICY,
    can_sabotage,
    industry::{self, Profile, Proposals},
    learned, spatial,
};
use crate::{
    factory::FactoryOrdersInput,
    game_log::Submission,
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{Direction, Scenario},
    turns::{AcceptedTurnPlan, Turns, UnitOrderInput},
    visibility::{self, PlayerObservation},
};
use rand::{SeedableRng, rngs::StdRng, seq::SliceRandom};
use serde::Serialize;
use std::collections::BTreeSet;

fn direct_target(origin: Coordinate, target: Coordinate) -> Option<Direction> {
    match (target.x() - origin.x(), target.y() - origin.y()) {
        (0, dy) if dy < 0 => Some(Direction::North),
        (0, dy) if dy > 0 => Some(Direction::South),
        (dx, 0) if dx < 0 => Some(Direction::West),
        (dx, 0) if dx > 0 => Some(Direction::East),
        _ => None,
    }
}

fn end(order: &UnitOrderInput) -> Option<Coordinate> {
    order
        .path
        .last()
        .map(|p| Coordinate::new(p.x as u16, p.y as u16))
}

fn key(plan: &impl Serialize) -> Result<Vec<u8>, &'static str> {
    serde_json::to_vec(plan).map_err(|_| "failed to encode a search candidate")
}

fn highest(scores: &[f32], count: usize) -> Result<usize, &'static str> {
    if scores.len() != count || scores.iter().any(|x| !x.is_finite()) {
        return Err("invalid spatial candidate scores");
    }
    // Keep the first maximum in the seeded, shuffled candidate order.
    scores
        .iter()
        .enumerate()
        .reduce(|best, next| if next.1 > best.1 { next } else { best })
        .map(|(i, _)| i)
        .ok_or("empty spatial decision")
}

/// Propose complete orders with 05d and use the exact Frontier-3 relief
/// sequence. The order of each group matters for seeded shuffles and ties.
pub(crate) fn plan(
    scenario: &Scenario,
    player: PlayerNumber,
    memory: &EnemyMemory,
    turns: &Turns,
    observation: &PlayerObservation,
    industry_memory: &mut industry::Memory,
) -> Result<(Vec<UnitOrderInput>, FactoryOrdersInput), &'static str> {
    let model = spatial::frontier()?;
    let turn = ForecastTurn {
        number: turns.number,
        collision_seed: turns.collision_seed,
    };
    let profile = Profile::for_game(player, turn.collision_seed);
    let mut next = industry_memory.clone();
    let mut orders = learned::plan(scenario, player, memory, turn.number, turn.collision_seed)?;
    let factory_orders = industry::plan(
        scenario,
        player,
        turn.number,
        &mut orders,
        profile,
        observation,
        &mut next,
    )?;
    let teacher = Submission {
        player_number: player,
        orders,
        factory_orders,
    };
    let visible = visibility::visible_tiles(scenario, player);
    let mut board = turn.planning_board(scenario, player, &visible, &memory.gun_reveals);
    board.restore_own_issuance(scenario, player);
    observation.apply_building_memory(&mut board.buildings, player, &visible);
    memory.apply_empty_depots(&mut board);
    let contacts = memory.contacts(&board, turn.number, CONTACT_POLICY);
    AcceptedTurnPlan::validate(
        &board,
        player,
        teacher.orders.clone(),
        teacher.factory_orders.clone(),
    )?;

    let mut scratch = industry_memory.clone();
    let mut proposals = Proposals::new(
        &board,
        player,
        profile,
        turn.number,
        &mut scratch,
        observation,
        &visible,
    );
    let mut rng = StdRng::seed_from_u64(profile.seed ^ (turn.number as u64).rotate_left(23));
    let mut plans = options::alternatives(&board, &teacher, &contacts, &mut proposals, &mut rng)?;
    // Alternatives are distinct from the initial plan. Identify it after
    // shuffling so only the original orders keep the initial memory update.
    let teacher_key = key(&teacher)?;
    plans.push(teacher);
    plans.shuffle(&mut rng);
    let keys = plans.iter().map(key).collect::<Result<Vec<_>, _>>()?;
    let initial = keys
        .iter()
        .position(|k| k == &teacher_key)
        .ok_or("missing initial AI plan")?;
    let features =
        |plans: &[Submission]| spatial::encode(&board, player, turn.number, &contacts, plans);
    let best = |plans: &[Submission]| highest(&model.scores(&features(plans))?, plans.len());
    let search = tactics::Search {
        board: &board,
        teacher: plans.get(initial).ok_or("missing initial orders")?,
        contacts: &contacts,
        turn: turn.number,
        model,
    };
    let base = plans
        .get(best(&plans)?)
        .ok_or("missing tactical candidate")?;
    let mut seen: BTreeSet<_> = keys.into_iter().collect();
    for plan in search.tactics(base, &mut rng)? {
        if seen.insert(key(&plan)?) {
            plans.push(plan);
        }
    }
    let parent = plans
        .get(best(&plans)?)
        .ok_or("missing logistics candidate")?;
    let parent_key = key(parent)?;
    let extras =
        missions::alternatives(&board, parent, &mut proposals, industry_memory.assignment)?;
    let mut assignments = vec![None; plans.len()];
    let mut attributes = vec![None; plans.len()];
    for extra in extras {
        if extra.assignment.is_none() && key(&extra.plan)? == parent_key {
            continue;
        }
        plans.push(extra.plan);
        attributes.push(Some(extra.values));
        assignments.push(extra.assignment);
    }
    let mut final_input = features(&plans);
    final_input.operations = attributes;
    let chosen = highest(&model.scores(&final_input)?, plans.len())?;
    let selected = plans
        .into_iter()
        .nth(chosen)
        .ok_or("missing winning AI plan")?;
    if chosen != initial {
        next.retarget(
            industry_memory,
            &board,
            player,
            turn.number,
            observation,
            &selected.orders,
        );
    }
    next.assignment = *assignments
        .get(chosen)
        .ok_or("missing AI truck assignment")?;
    *industry_memory = next;
    Ok((selected.orders, selected.factory_orders))
}
