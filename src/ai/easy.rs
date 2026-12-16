//! Standard opponent.
use super::{
    ForecastTurn, RouteSearch, StrategicGoal, advancing_orders, coordinate_input, defensive_orders,
    distance, hold, logistics, memory::GunReveals, neighbors, non_supply_target, resource_target,
};
use crate::{
    combat,
    map::{Coordinate, Terrain},
    player_number::PlayerNumber,
    scenario::{Direction, Entrenchment, Scenario, Unit, UnitId, UnitKind},
    turns::UnitOrderInput,
    visibility::{self, PlayerObservation},
};
use std::collections::{BTreeMap, BTreeSet};

fn strategic_goal(scenario: &Scenario, unit: &Unit) -> Result<StrategicGoal, &'static str> {
    let origin = unit
        .board_position()
        .ok_or("the AI mover is not on the map.")?;
    let reserve_target = resource_target(scenario, unit, origin);
    let target = reserve_target.unwrap_or_else(|| non_supply_target(scenario, unit, origin));
    let desired_distance = if reserve_target.is_none() && unit.kind() == UnitKind::FieldGun {
        6
    } else {
        1
    };
    StrategicGoal::new(scenario, unit, target, desired_distance)
}

#[cfg(test)]
pub(crate) fn plan(
    scenario: &Scenario,
    player: PlayerNumber,
    turn: i32,
    collision_seed: u64,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    let observation = PlayerObservation::new(scenario, player);
    plan_with_observation(scenario, player, turn, collision_seed, &observation)
}

pub(crate) fn plan_with_observation(
    scenario: &Scenario,
    player: PlayerNumber,
    turn: i32,
    collision_seed: u64,
    observation: &PlayerObservation,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    let forecast_turn = ForecastTurn {
        number: turn,
        collision_seed,
    };
    let visible = visibility::visible_tiles(scenario, player);
    let gun_reveals = observation
        .last_resolution
        .as_ref()
        .map_or_else(GunReveals::default, |projected| {
            GunReveals::from_projection(player, projected)
        });
    let observed = forecast_turn.planning_board(scenario, player, &visible, &gun_reveals);
    let own: Vec<_> = observed
        .units
        .iter()
        .filter(|unit| unit.player_number() == player)
        .collect();
    let mut orders = own
        .iter()
        .map(|unit| {
            observed
                .physical_position(unit)
                .map(|position| hold(unit, position))
                .ok_or("the AI unit has no position.")
        })
        .collect::<Result<Vec<_>, _>>()?;
    let mut responses = vec![defensive_orders(&observed, player)?];
    let counterplay = observed
        .units
        .iter()
        .any(|unit| unit.player_number() != player);
    if counterplay {
        // Model an advancing opponent from the fog-limited board.
        // This board has already discarded hidden units and private resources.
        responses.push(advancing_orders(&observed, player.opponent())?);
    }
    // Reuse terrain searches across every candidate simulation in this plan.
    let goals = own
        .iter()
        .filter(|unit| unit.board_position().is_some())
        .map(|unit| Ok((unit.unit_id(), strategic_goal(&observed, unit)?)))
        .collect::<Result<BTreeMap<_, _>, &'static str>>()?;
    // Reserve the extra simulations for tactical coordination with observed
    // enemies; scouting uses a single response and pass.
    let passes = if counterplay { 2 } else { 1 };
    for pass in 0..passes {
        let mut reserved = BTreeSet::new();
        for (index, unit) in own.iter().enumerate() {
            if unit.carrier_id().is_some() {
                continue;
            }
            if pass > 0 {
                // On the coordination pass retain every other unit's destination,
                // including choices made later in the first pass.
                reserved = orders
                    .iter()
                    .enumerate()
                    .filter(|(other, _)| *other != index)
                    .filter_map(|(_, order)| order.path.last())
                    .map(|position| Coordinate::new(position.x as u16, position.y as u16))
                    .collect();
            }
            let goal = goals
                .get(&unit.unit_id())
                .ok_or("the AI mover has no strategic goal.")?;
            let candidates = candidates(&observed, unit, &reserved, goal)?;
            let mut best = orders
                .get(index)
                .ok_or("the AI unit has no order.")?
                .clone();
            let evaluate = |orders: &[UnitOrderInput]| {
                counterplay_score(&observed, forecast_turn, player, orders, &responses, &goals)
            };
            let mut best_score = evaluate(&orders)?;
            for candidate in candidates {
                *orders.get_mut(index).ok_or("the AI unit has no order.")? = candidate;
                let score = evaluate(&orders)?;
                if score > best_score {
                    best_score = score;
                    best = orders
                        .get(index)
                        .ok_or("the AI unit has no order.")?
                        .clone();
                }
            }
            *orders.get_mut(index).ok_or("the AI unit has no order.")? = best;
            let destination = orders
                .get(index)
                .ok_or("the AI unit has no order.")?
                .path
                .last()
                .ok_or("the AI order has no destination.")?;
            reserved.insert(Coordinate::new(destination.x as u16, destination.y as u16));
        }
    }
    logistics::support(&observed, player, &mut orders)?;
    Ok(orders)
}

fn candidates(
    scenario: &Scenario,
    unit: &Unit,
    reserved: &BTreeSet<Coordinate>,
    goal: &StrategicGoal,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    let origin = unit
        .board_position()
        .ok_or("the AI mover is not on the map.")?;
    let rules = combat::rules(unit.kind());
    let available = unit.supplies().current() - unit.supplies().upkeep_per_turn();
    let ready = available >= rules.readiness_cost + rules.shot_cost;
    // Revisit holding when later allied choices make an earlier action redundant.
    let mut candidates = vec![hold(unit, origin)];
    let has_enemies = scenario
        .units
        .iter()
        .any(|other| other.player_number() != unit.player_number());
    if has_enemies && ready && unit.kind() != UnitKind::Truck {
        for direction in [
            Direction::North,
            Direction::East,
            Direction::South,
            Direction::West,
        ] {
            let mut order = hold(unit, origin);
            order.ambush = Some(true);
            order.direction = Some(direction);
            candidates.push(order);
        }
    }
    if unit.kind() == UnitKind::Infantry
        && unit.entrenchment() == Entrenchment::Exposed
        && available >= rules.dig_in_cost
        && !scenario.map.tile_at(origin).is_some_and(Terrain::is_road)
        && !scenario
            .buildings
            .iter()
            .any(|depot| depot.position == origin)
    {
        let mut order = hold(unit, origin);
        order.dig_in = Some(true);
        candidates.push(order);
    }
    let mut enemies: Vec<_> = scenario
        .units
        .iter()
        .filter(|other| other.player_number() != unit.player_number())
        .filter_map(Unit::board_position)
        .collect();
    enemies.sort_by_key(|position| (distance(origin, *position), *position));
    // Bound route generation even on authored maps with large armies.
    let mut targets = BTreeSet::from([goal.target]);
    if let Some(target) = resource_target(scenario, unit, origin) {
        targets.insert(target);
    }
    for enemy in enemies.iter().take(3) {
        targets.insert(*enemy);
        // Side approaches offer alternatives to a costly frontal attack.
        targets.extend(neighbors(*enemy).filter(|position| scenario.map.contains(*position)));
    }
    if has_enemies {
        // Include local escapes even when they make no progress toward the
        // strategic target; the best approaches can omit all of them.
        targets.extend(neighbors(origin).filter(|position| scenario.map.contains(*position)));
    }
    if unit.kind() == UnitKind::FieldGun && ready {
        for target in enemies
            .iter()
            .take(8)
            .filter(|target| combat::within_indirect_range(origin, **target, rules.indirect_range))
        {
            let mut order = hold(unit, origin);
            order.indirect_fire = Some(coordinate_input(*target));
            candidates.push(order);
        }
    }
    for attack in [false, true] {
        let can_attack_move = match unit.kind() {
            UnitKind::Infantry | UnitKind::Tank => ready,
            UnitKind::FieldGun | UnitKind::Truck => false,
        };
        if attack && (!can_attack_move || !has_enemies) {
            continue;
        }
        let mut paths = BTreeSet::new();
        let routes = RouteSearch::new(scenario, unit, reserved, attack)?;
        for target in &targets {
            let path = routes.path_to(*target)?;
            for length in 2..=path.len() {
                paths.insert(path[..length].to_vec());
            }
        }
        // Bound approaches per movement mode and keep up to four local escapes.
        let mut paths = paths
            .into_iter()
            .map(|path| {
                let destination = path
                    .last()
                    .copied()
                    .ok_or("the AI candidate has no destination.")?;
                Ok(((goal.cost(destination)?, path.len(), destination), path))
            })
            .collect::<Result<Vec<_>, &'static str>>()?;
        paths.sort_by_key(|(rank, _)| *rank);
        let mut selected: Vec<_> = paths.iter().take(6).map(|(_, path)| path.clone()).collect();
        if !attack && has_enemies {
            selected.extend(
                paths
                    .into_iter()
                    .filter(|(_, path)| path.len() == 2)
                    .map(|(_, path)| path),
            );
            selected.sort();
            selected.dedup();
        }
        for path in selected {
            let mut order = hold(unit, origin);
            if attack {
                order.attack_move = Some(true);
                order.direction = path
                    .windows(2)
                    .last()
                    .and_then(|step| Direction::between(step[0], step[1]));
            }
            order.path = path.into_iter().map(coordinate_input).collect();
            candidates.push(order);
        }
    }
    Ok(candidates)
}

/// Weight the worst response twice as heavily as the mean. Scaling
/// by response count avoids rounding and keeps order bonuses comparable.
fn counterplay_score(
    scenario: &Scenario,
    forecast_turn: ForecastTurn,
    player: PlayerNumber,
    own_orders: &[UnitOrderInput],
    responses: &[Vec<UnitOrderInput>],
    goals: &BTreeMap<UnitId, StrategicGoal>,
) -> Result<i64, &'static str> {
    let scores = responses
        .iter()
        .map(|response| forecast(scenario, forecast_turn, player, own_orders, response, goals))
        .collect::<Result<Vec<_>, _>>()?;
    let worst = scores
        .iter()
        .min()
        .ok_or("the AI search has no enemy response.")?;
    Ok(worst * scores.len() as i64 * 2 + scores.iter().sum::<i64>())
}

fn forecast(
    scenario: &Scenario,
    forecast_turn: ForecastTurn,
    player: PlayerNumber,
    own_orders: &[UnitOrderInput],
    enemy_orders: &[UnitOrderInput],
    goals: &BTreeMap<UnitId, StrategicGoal>,
) -> Result<i64, &'static str> {
    let board = forecast_turn.simulate(scenario, player, own_orders, enemy_orders)?;
    let mut score = 0_i64;
    for before in &scenario.units {
        let after = board
            .units
            .iter()
            .find(|unit| unit.unit_id() == before.unit_id());
        let health = after.map_or(0, |unit| unit.hit_points().current());
        let value = if before.kind() == UnitKind::Truck {
            25
        } else {
            100
        };
        if before.player_number() != player {
            score += i64::from((before.hit_points().current() - health) * value);
            continue;
        }
        score -= i64::from((before.hit_points().current() - health) * value * 3 / 2);
        if let Some(unit) = after {
            // Supplies/fuel are known only for our own force.
            score += i64::from(unit.supplies().current() / 8);
            score += i64::from(unit.fuel().map_or(0, |fuel| fuel.current / 32));
            if before.board_position().is_some()
                && let Some(position) = unit.board_position()
            {
                let goal = goals
                    .get(&before.unit_id())
                    .ok_or("the AI mover has no strategic goal.")?;
                score -= i64::from(goal.cost(position)? * 6);
                if unit.entrenchment() == Entrenchment::Entrenched
                    && distance(position, goal.target) <= 2
                {
                    score += 24;
                }
            }
        }
    }
    Ok(score)
}

#[cfg(test)]
mod tests;
