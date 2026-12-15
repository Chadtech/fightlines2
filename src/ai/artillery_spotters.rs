//! Artillery Spotters, the tournament winner s20261120-g14-c08.
use super::{
    ForecastTurn, RouteSearch, StrategicGoal, advancing_orders, affordable_path,
    board::{self, BoardOrderFacts},
    coordinate_input, defensive_orders, distance, hold, industry, logistics,
    memory::{Contact, ContactOrderFacts, ContactPolicy, EnemyMemory},
    neighbors, non_supply_target, resource_target, tactics,
};
use crate::{
    combat,
    map::{Coordinate, Terrain},
    player_number::PlayerNumber,
    scenario::{Direction, Entrenchment, Scenario, Unit, UnitId, UnitKind},
    supplies::ResourceStock,
    turns::UnitOrderInput,
    visibility,
};
use rand::{RngExt, SeedableRng, rngs::StdRng};
use std::collections::{BTreeMap, BTreeSet};

#[cfg(test)]
mod bombardment_tests;
mod coordination;
mod resupply;
mod withdrawal;

const CONTACT_POLICY: ContactPolicy = ContactPolicy {
    horizon: 5,
    weight: 64,
    preference: contact_preference,
};

fn contact_preference(f: &ContactOrderFacts) -> i64 {
    let mut bonus = 0;
    if f.ambush && f.faces_sighting && f.distance_before <= 4 && f.age <= 4 {
        bonus += 57;
    }
    let covered_advance = f.cover_after && f.progress > 0 && f.supported;
    if covered_advance {
        bonus += 230 + i64::from(f.progress) * 24;
    }
    if f.attack_move && f.distance_after <= 4 && f.supported && !f.low_supplies {
        bonus += 30;
    }
    if f.moves && f.progress > 0 && f.distance_after <= 2 {
        bonus += if f.cover_after && f.supported {
            153
        } else {
            -153
        };
    }
    bonus
}

fn screening_preference(f: &BoardOrderFacts) -> i64 {
    let gun_screen = if f.field_gun {
        match (f.screened_after, f.cover_after, f.threat_after) {
            (true, true, false) => 185,
            (true, false, false) => 55,
            (false, _, true) => -215,
            _ => 0,
        }
    } else {
        0
    };
    let scout = if f.infantry && f.moves && f.moving_toward_known_contact {
        if f.cover_after && !f.threat_after && !f.low_supplies {
            150
        } else if f.allies_near_end == 0 || f.path_crosses_threat {
            -110
        } else if f.attack_move {
            70
        } else {
            0
        }
    } else {
        0
    };
    gun_screen + scout
}

fn board_preference(f: &BoardOrderFacts, memory: &EnemyMemory, turn: i32) -> i64 {
    let mut bonus = screening_preference(f);
    if f.field_gun && f.moves && !f.threat_after && f.sight.bonus_after() > f.sight.bonus_before() {
        bonus += 115;
    }
    if f.low_supplies && f.near_supply_after {
        bonus += if f.threat_after {
            -120
        } else if f.screened_after || f.cover_after {
            155
        } else {
            85
        };
    }
    if f.infantry {
        let elevated = f.sight.bonus_after() > 0;
        if elevated
            && f.nearest_enemy_after <= 6
            && f.moves
            && f.threat_after
            && f.allies_near_end == 0
        {
            bonus -= 210;
        }
        let safe_and_supplied = !f.threat_after && !f.low_supplies;
        if f.hold && safe_and_supplied && !f.wounded && elevated {
            bonus += f.sight.artillery_tiles().min(25) as i64 * 4;
        }
        if f.moves && safe_and_supplied {
            bonus += f.sight.newly_surveyed_tiles(memory, turn).min(24) as i64 * 22;
        }
        let responds_to_threat = f.threat_before
            || f.threat_after
            || f.path_crosses_threat
            || f.moving_toward_known_contact;
        let replenishes = f.low_supplies && f.near_supply_after;
        if f.moves
            && !responds_to_threat
            && !replenishes
            && f.sight.revisits_recent_position(memory, turn)
        {
            bonus -= 120;
        }
    }
    if f.field_gun {
        if f.revealed && f.threat_before && f.moves && !f.threat_after {
            let protected = f.cover_after || f.screened_after;
            let keeps_elevation = f.sight.bonus_after() >= f.sight.bonus_before();
            bonus += if protected && keeps_elevation {
                175
            } else {
                55
            };
        }
        if f.indirect_fire {
            let height = i64::from(f.sight.indirect_target_bonus().unwrap_or_default());
            if f.target_enemy_visible && !f.low_supplies {
                bonus += height * 35;
            }
            if height > 0 {
                bonus += if f.target_enemy_visible { 90 } else { -125 };
            }
            if f.target_last_seen
                && !f.target_enemy_visible
                && f.cover_after
                && !f.threat_after
                && !f.low_supplies
            {
                bonus += height * 95;
            }
        }
    }
    bonus
}

fn strategic_goal(scenario: &Scenario, unit: &Unit) -> Result<StrategicGoal, &'static str> {
    let origin = unit
        .board_position()
        .ok_or("the AI mover is not on the map.")?;
    let reserve_target = resource_target(scenario, unit, origin);
    let positioning_goal = reserve_target
        .is_none()
        .then(|| tactics::positioning_goal(scenario, unit, origin))
        .flatten();
    let target = reserve_target.or(positioning_goal).unwrap_or_else(|| {
        let inherited = non_supply_target(scenario, unit, origin);
        if unit.kind() != UnitKind::FieldGun {
            return inherited;
        }
        scenario
            .units
            .iter()
            .filter(|ally| {
                ally.player_number() == unit.player_number() && ally.kind() == UnitKind::Tank
            })
            .filter_map(Unit::board_position)
            .min_by_key(|tank| (distance(origin, *tank), *tank))
            .unwrap_or(inherited)
    });
    let desired_distance = if positioning_goal.is_some() {
        0
    } else if reserve_target.is_none() && unit.kind() == UnitKind::FieldGun {
        8
    } else {
        1
    };
    StrategicGoal::new(scenario, unit, target, desired_distance)
}

pub(crate) fn plan(
    scenario: &Scenario,
    player: PlayerNumber,
    enemy: &EnemyMemory,
    turn: i32,
    collision_seed: u64,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    plan_with_forecast_score(
        scenario,
        player,
        enemy,
        turn,
        collision_seed,
        PlanningMode::ArtillerySpotters,
        |_, _, _| 0,
    )
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum PlanningMode {
    ArtillerySpotters,
    Learned,
    Industry(industry::Profile),
}

impl PlanningMode {
    fn uses_learned_replies(self) -> bool {
        match self {
            Self::ArtillerySpotters => false,
            Self::Learned | Self::Industry(_) => true,
        }
    }

    // Reproduce each league's stream per unit. Replanning the same turn
    // yields identical decisions even when an earlier submission failed.
    fn variation(self, turn: i32, index: usize) -> Option<StdRng> {
        let Self::Industry(profile) = self else {
            return None;
        };
        let mut rng =
            StdRng::seed_from_u64(profile.seed ^ (turn as u64).rotate_left(31) ^ index as u64);
        (rng.random_range(0..1000) < profile.variation()).then_some(rng)
    }
}

#[derive(Clone, Copy)]
pub(super) enum ForecastPurpose {
    Orders,
    Resupply,
}

/// The scorer receives a simulated board built from the AI's observation,
/// the number of pre-simulation enemy contacts, and the decision being scored.
pub(super) fn plan_with_forecast_score(
    scenario: &Scenario,
    player: PlayerNumber,
    enemy: &EnemyMemory,
    turn: i32,
    collision_seed: u64,
    mode: PlanningMode,
    score_forecast: impl Fn(&Scenario, usize, ForecastPurpose) -> i64,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    let forecast_turn = ForecastTurn {
        number: turn,
        collision_seed,
    };
    let visible = visibility::visible_tiles(scenario, player);
    let mut observed = visibility::observed_scenario(scenario, player, &visible);
    let contacts = enemy.contacts(&observed, turn, CONTACT_POLICY);
    // Projection hides gauges in GraphQL but retains their underlying values.
    // Replace them before any search, including combat and replenishment.
    for unit in &mut observed.units {
        if unit.player_number() != player {
            unit.assume_full_resources();
        }
    }
    for depot in &mut observed.buildings {
        if !depot.stock_visible
            && let Some(kind) = depot.kind.resource_kind()
        {
            depot.stock = ResourceStock::depot(kind);
        }
    }
    enemy.apply_empty_depots(&mut observed);
    let own: Vec<_> = observed
        .units
        .iter()
        .filter(|unit| unit.player_number() == player)
        .collect();
    let mut combat_units = own
        .iter()
        .copied()
        .filter(|unit| unit.is_alive() && unit.kind() != UnitKind::Truck);
    let last_infantry = combat_units
        .next()
        .filter(|unit| unit.kind() == UnitKind::Infantry && combat_units.next().is_none())
        .map(Unit::unit_id);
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
        // Model opponent movement from the fog-limited board.
        // This board has already discarded hidden units and private resources.
        responses.push(advancing_orders(&observed, player.opponent())?);
        if mode.uses_learned_replies() {
            let defense = responses.first().ok_or("the AI has no defensive reply.")?;
            if let Some(reply) = withdrawal::reply(&observed, player, defense)? {
                responses.push(reply);
            }
        }
    }
    let predicted_destinations = responses
        .iter()
        .flatten()
        .filter(|order| order.path.len() > 1)
        .filter_map(|order| order.path.last())
        .map(|end| Coordinate::new(end.x as u16, end.y as u16))
        .collect();
    // Reuse terrain searches across every candidate simulation in this plan.
    let goals = own
        .iter()
        .filter(|unit| unit.board_position().is_some())
        .map(|unit| Ok((unit.unit_id(), strategic_goal(&observed, unit)?)))
        .collect::<Result<BTreeMap<_, _>, &'static str>>()?;
    let evaluate = |orders: &[UnitOrderInput], purpose| {
        counterplay_forecasts(
            &observed,
            forecast_turn,
            player,
            orders,
            &responses,
            &goals,
            &|board| score_forecast(board, contacts.len(), purpose),
        )
    };
    let mut last_chance_refill = None;
    let mut reserved = BTreeSet::new();
    for (index, unit) in own.iter().enumerate() {
        if unit.carrier_id().is_some() {
            continue;
        }
        let goal = goals
            .get(&unit.unit_id())
            .ok_or("the AI mover has no strategic goal.")?;
        let origin = unit
            .board_position()
            .ok_or("the AI mover is not on the map.")?;
        let contact = Contact::near(&contacts, unit, origin);
        if Some(unit.unit_id()) == last_infantry
            && !counterplay
            && contact.is_none()
            && let Some(refill) =
                resupply::last_chance_path(&observed, &visible, enemy, unit, &reserved)?
        {
            let end = refill
                .path
                .last()
                .ok_or("the resupply route has no destination.")?;
            reserved.insert(*end);
            let mut order = hold(unit, origin);
            order.path = refill.path.into_iter().map(coordinate_input).collect();
            *orders.get_mut(index).ok_or("the AI unit has no order.")? = order;
            last_chance_refill = Some((unit, refill.source));
            continue;
        }
        let candidates = candidates(
            &observed,
            unit,
            &reserved,
            goal,
            contact,
            &predicted_destinations,
        )?;
        let mut best = orders
            .get(index)
            .ok_or("the AI unit has no order.")?
            .clone();
        // Match the response count used to sum forecast scores.
        let score_scale = responses.len() as i64;
        let fog_readiness = |order: &UnitOrderInput| {
            let memory_readiness = contact.map_or(0, |contact| contact.readiness(order));
            let scouting =
                order.attack_move == Some(true) && approaches_fog(&observed, &visible, order);
            let scouting_readiness = i64::from(scouting) * 70;
            (scouting_readiness + memory_readiness) * score_scale
        };
        let allied_destinations = if matches!(unit.kind(), UnitKind::Infantry | UnitKind::Tank) {
            own.iter()
                .zip(&orders)
                .filter(|(ally, _)| {
                    ally.unit_id() != unit.unit_id()
                        && ally.kind() != UnitKind::Truck
                        && ally.board_position().is_some()
                })
                .filter_map(|(_, order)| order.path.last())
                .map(|tile| Coordinate::new(tile.x as u16, tile.y as u16))
                .collect()
        } else {
            Vec::new()
        };
        let tactical_preference = |order: &UnitOrderInput| {
            let positioning = tactics::counterfire(&observed, unit, order)
                + tactics::crossfire(&observed, unit, order)
                + tactics::dispersed_screen(order, &allied_destinations);
            let board_preference = board::preference(
                |facts| board_preference(facts, enemy, turn),
                &observed,
                &visible,
                unit,
                order,
                contact.map(|contact| contact.position),
            );
            let last_contact = contact.map_or(0, |contact| {
                contact.order_preference(&observed, unit, origin, order)
            });
            let spotting = artillery_spotting(&observed, &visible, unit, order);
            (positioning + board_preference + last_contact + spotting) * score_scale
        };
        let baseline = evaluate(&orders, ForecastPurpose::Orders)?;
        let mut best_score =
            forecast_score(&baseline) + fog_readiness(&best) + tactical_preference(&best);
        let mut variation = mode.variation(turn, index);
        for candidate in candidates {
            let readiness = fog_readiness(&candidate);
            if !counterplay && candidate.attack_move == Some(true) && readiness == 0 {
                continue;
            }
            let preference = tactical_preference(&candidate);
            let repeats_target = candidate.indirect_fire.as_ref().is_some_and(|target| {
                orders.iter().enumerate().any(|(other, order)| {
                    other != index
                        && order
                            .indirect_fire
                            .as_ref()
                            .is_some_and(|aim| aim.x == target.x && aim.y == target.y)
                })
            });
            *orders.get_mut(index).ok_or("the AI unit has no order.")? = candidate;
            let forecasts = evaluate(&orders, ForecastPurpose::Orders)?;
            // Position and targeting bonuses cannot justify a redundant shell.
            if repeats_target && !adds_bombardment_damage(&forecasts, &baseline) {
                continue;
            }
            let late_advance = if turn >= 16 && unit.kind() != UnitKind::Truck {
                orders
                    .get(index)
                    .and_then(|order| order.path.last())
                    .map_or(Ok(0), |end| {
                        let end = Coordinate::new(end.x as u16, end.y as u16);
                        Ok::<_, &'static str>(i64::from(goal.cost(origin)? - goal.cost(end)?) * 12)
                    })?
            } else {
                0
            };
            let jitter = variation
                .as_mut()
                .map_or(0, |rng| rng.random_range(-9_i64..=9) * score_scale);
            let score = forecast_score(&forecasts) + readiness + preference + late_advance + jitter;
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
    let resupplying_infantry = last_chance_refill.map(|(unit, _)| unit.unit_id());
    let holding_orders = if let Some((unit, resupply::RefillSource::Visible)) = last_chance_refill {
        let origin = unit
            .board_position()
            .ok_or("the AI infantry is not on the map.")?;
        let mut holding = orders.clone();
        logistics::replace_order(&mut holding, unit, hold(unit, origin))?;
        logistics::support_with_freight(&observed, player, &mut holding, true, None)?;
        Some((unit.unit_id(), holding))
    } else {
        None
    };
    logistics::support_with_freight(&observed, player, &mut orders, true, resupplying_infantry)?;
    let kept_last_chance_refill = if let Some((id, holding)) = holding_orders {
        let response = responses.first().ok_or("the AI has no defensive reply.")?;
        let settled_supplies = |orders: &[UnitOrderInput]| {
            let board = forecast_turn.simulate(&observed, player, orders, response)?;
            Ok::<_, &'static str>(
                board
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == id)
                    .map(|unit| unit.supplies().current()),
            )
        };
        // Truck routes and shared replenishment can make the visible crate
        // less valuable than holding. A missing infantry ranks below a survivor.
        if settled_supplies(&orders)? <= settled_supplies(&holding)? {
            orders = holding;
            false
        } else {
            true
        }
    } else {
        last_chance_refill.is_some()
    };
    // Keep the dedicated last-chance route and leave contact tactics to the
    // ordinary search. The rendezvous compares already finalized orders.
    if mode.uses_learned_replies()
        && !counterplay
        && contacts.is_empty()
        && !kept_last_chance_refill
    {
        return coordination::prefer_resupply(&observed, player, orders, |orders| {
            Ok(forecast_score(&evaluate(
                orders,
                ForecastPurpose::Resupply,
            )?))
        });
    }
    Ok(orders)
}

fn artillery_spotting(
    scenario: &Scenario,
    visible: &BTreeSet<Coordinate>,
    unit: &Unit,
    order: &UnitOrderInput,
) -> i64 {
    if unit.kind() != UnitKind::Infantry
        || order.path.len() < 2
        || unit.supplies().current() * 2 < unit.supplies().maximum()
    {
        return 0;
    }
    let Some(tile) = order.path.last() else {
        return 0;
    };
    let end = Coordinate::new(tile.x as u16, tile.y as u16);
    let player = unit.player_number();
    let threatened = scenario.units.iter().any(|other| {
        other.player_number() != player
            && other.kind() != UnitKind::Truck
            && other
                .board_position()
                .is_some_and(|enemy| distance(end, enemy) <= 2)
    });
    if threatened {
        return 0;
    }
    let rules = combat::rules(UnitKind::FieldGun);
    let batteries: Vec<_> = scenario
        .units
        .iter()
        .filter(|ally| ally.kind() == UnitKind::FieldGun && ally.player_number() == player)
        .filter(|ally| {
            let stock = ally.supplies();
            stock.current() >= stock.upkeep_per_turn() + rules.readiness_cost + rules.shot_cost
        })
        .filter_map(Unit::board_position)
        .collect();
    if batteries.is_empty() {
        return 0;
    }
    let shared_sight = visibility::terrain_sight(&scenario.map, end, unit.kind())
        .filter(|tile| !visible.contains(tile))
        .filter(|tile| {
            batteries
                .iter()
                .any(|gun| combat::within_indirect_range(*gun, *tile, rules.indirect_range))
        })
        .take(12)
        .count();
    shared_sight as i64 * 14
}

fn candidates(
    scenario: &Scenario,
    unit: &Unit,
    reserved: &BTreeSet<Coordinate>,
    goal: &StrategicGoal,
    contact: Option<Contact>,
    predicted_destinations: &BTreeSet<Coordinate>,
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
    if ready && unit.kind() != UnitKind::Truck {
        for direction in [
            Direction::North,
            Direction::East,
            Direction::South,
            Direction::West,
        ] {
            if !has_enemies && !contact.is_some_and(|contact| contact.watches(origin, direction)) {
                continue;
            }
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
    enemies.sort_by_key(|position| {
        let gun = scenario.units.iter().any(|enemy| {
            enemy.board_position() == Some(*position) && enemy.kind() == UnitKind::FieldGun
        });
        (distance(origin, *position) - 3 * i32::from(gun), *position)
    });
    // Bound route generation even on authored maps with large armies.
    let mut targets = BTreeSet::from([goal.target]);
    if let Some(contact) = contact
        && unit.kind() == UnitKind::Infantry
    {
        targets.insert(contact.position);
    }
    if let Some(target) = resource_target(scenario, unit, origin) {
        targets.insert(target);
    }
    for enemy in enemies.iter().take(2) {
        targets.insert(*enemy);
        // Side approaches offer alternatives to a costly frontal attack.
        targets.extend(neighbors(*enemy).filter(|position| scenario.map.contains(*position)));
    }
    // Include local escapes even when they make no progress toward the
    // strategic target; the best approaches can omit all of them.
    targets.extend(neighbors(origin).filter(|position| scenario.map.contains(*position)));
    for enemy in enemies.iter().take(2) {
        targets.extend(neighbors(*enemy).flat_map(neighbors).filter(|tile| {
            scenario
                .map
                .tile_at(*tile)
                .is_some_and(|terrain| terrain != Terrain::Water)
        }));
    }
    if unit.kind() == UnitKind::FieldGun && ready {
        let in_range = |tile| combat::within_indirect_range(origin, tile, rules.indirect_range);
        let mut fire_at = |target| {
            let mut order = hold(unit, origin);
            order.indirect_fire = Some(coordinate_input(target));
            candidates.push(order);
        };
        for target in enemies
            .iter()
            .copied()
            .take(8)
            .filter(|target| in_range(*target))
        {
            fire_at(target);
        }
        if let Some(contact) = contact
            && !enemies.contains(&contact.position)
            && in_range(contact.position)
            && !scenario
                .units
                .iter()
                .any(|ally| ally.board_position() == Some(contact.position))
        {
            fire_at(contact.position);
        }
        let mut leads: Vec<_> = predicted_destinations
            .iter()
            .copied()
            .filter(|target| {
                in_range(*target)
                    && !enemies.contains(target)
                    && contact.is_none_or(|contact| contact.position != *target)
            })
            .collect();
        leads.sort_by_key(|target| (distance(origin, *target), *target));
        for target in leads.into_iter().take(8) {
            fire_at(target);
        }
    }
    let can_attack_move = match unit.kind() {
        UnitKind::Infantry | UnitKind::Tank => ready,
        UnitKind::FieldGun | UnitKind::Truck => false,
    };
    let mut contact_routes = Vec::new();
    for attack in [false, true] {
        if attack && !can_attack_move {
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
        let mut selected: Vec<_> = paths.iter().take(5).map(|(_, path)| path.clone()).collect();
        if attack {
            // Attack pathfinding can favor moving through an occupied square.
            // Keep the ready versions of viable approaches around the contact.
            for path in contact_routes.drain(..) {
                if !selected.contains(&path) {
                    selected.push(path);
                }
            }
        } else {
            selected.extend(
                paths
                    .into_iter()
                    .filter(|(_, path)| path.len() == 2)
                    .map(|(_, path)| path),
            );
            selected.sort();
            selected.dedup();
            if can_attack_move {
                for path in &selected {
                    let approaches_contact = path.iter().skip(1).any(|tile| {
                        enemies
                            .iter()
                            .copied()
                            .chain(contact.map(|contact| contact.position))
                            .any(|enemy| distance(*tile, enemy) <= 2)
                    });
                    if approaches_contact && affordable_path(scenario, unit, path, true)? == *path {
                        contact_routes.push(path.clone());
                    }
                }
            }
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
            if attack {
                let countercharges = nearby_attack_facings(
                    &order,
                    &enemies,
                    contact.map(|contact| contact.position),
                );
                let guarded =
                    tactics::guarded_arrival(scenario, &order, &enemies).filter(|candidate| {
                        candidate
                            .direction
                            .is_some_and(|direction| !countercharges.contains(&direction))
                    });
                candidates.extend(countercharges.into_iter().map(|direction| UnitOrderInput {
                    direction: Some(direction),
                    ..order.clone()
                }));
                candidates.extend(guarded);
            }
            candidates.push(order);
        }
    }
    Ok(candidates)
}

/// A nearby diagonal threat can move into either adjacent square. Simulate
/// both legal facings so the same route can intercept either approach.
fn nearby_attack_facings(
    order: &UnitOrderInput,
    enemies: &[Coordinate],
    last_seen: Option<Coordinate>,
) -> Vec<Direction> {
    let [.., previous, end] = order.path.as_slice() else {
        return Vec::new();
    };
    let end = Coordinate::new(end.x as u16, end.y as u16);
    let previous = Coordinate::new(previous.x as u16, previous.y as u16);
    let backward = Direction::between(end, previous);
    [
        Direction::North,
        Direction::East,
        Direction::South,
        Direction::West,
    ]
    .into_iter()
    .filter(|direction| Some(*direction) != backward && Some(*direction) != order.direction)
    .filter(|direction| {
        let (dx, dy) = direction_offset(*direction);
        enemies.iter().copied().chain(last_seen).any(|enemy| {
            let x = enemy.x() - end.x();
            let y = enemy.y() - end.y();
            (1..=2).contains(&(x.abs() + y.abs())) && x * dx + y * dy > 0
        })
    })
    .collect()
}

/// Unseen route tiles may contain contact. A final attack check needs a
/// visible target, so facing an unrevealed forest cannot scout for one.
pub(super) fn approaches_fog(
    scenario: &Scenario,
    visible: &BTreeSet<Coordinate>,
    order: &UnitOrderInput,
) -> bool {
    let unseen_land =
        |x, y| tactics::map_coordinate(scenario, x, y).is_some_and(|tile| !visible.contains(&tile));
    if order
        .path
        .iter()
        .skip(1)
        .any(|step| unseen_land(step.x, step.y))
    {
        return true;
    }
    let (Some(end), Some(direction)) = (order.path.last(), order.direction) else {
        return false;
    };
    let (dx, dy) = direction_offset(direction);
    tactics::map_coordinate(scenario, end.x + dx, end.y + dy).is_some_and(|tile| {
        !visible.contains(&tile) && scenario.map.tile_at(tile) != Some(Terrain::Forest)
    })
}

fn direction_offset(direction: Direction) -> (i32, i32) {
    match direction {
        Direction::North => (0, -1),
        Direction::East => (1, 0),
        Direction::South => (0, 1),
        Direction::West => (-1, 0),
    }
}

struct Forecast {
    score: i64,
    enemy_health: i32,
    building_health: i32,
}

/// Apply the same weight to each response. Order preferences are scaled to match.
fn forecast_score(forecasts: &[Forecast]) -> i64 {
    forecasts.iter().map(|forecast| forecast.score).sum()
}

fn adds_bombardment_damage(forecasts: &[Forecast], baseline: &[Forecast]) -> bool {
    forecasts.iter().zip(baseline).any(|(with, without)| {
        with.enemy_health < without.enemy_health || with.building_health < without.building_health
    })
}

fn counterplay_forecasts(
    scenario: &Scenario,
    forecast_turn: ForecastTurn,
    player: PlayerNumber,
    own_orders: &[UnitOrderInput],
    responses: &[Vec<UnitOrderInput>],
    goals: &BTreeMap<UnitId, StrategicGoal>,
    score_forecast: &impl Fn(&Scenario) -> i64,
) -> Result<Vec<Forecast>, &'static str> {
    responses
        .iter()
        .map(|response| {
            forecast(
                scenario,
                forecast_turn,
                player,
                own_orders,
                response,
                goals,
                score_forecast,
            )
        })
        .collect()
}

fn forecast(
    scenario: &Scenario,
    forecast_turn: ForecastTurn,
    player: PlayerNumber,
    own_orders: &[UnitOrderInput],
    enemy_orders: &[UnitOrderInput],
    goals: &BTreeMap<UnitId, StrategicGoal>,
    score_forecast: &impl Fn(&Scenario) -> i64,
) -> Result<Forecast, &'static str> {
    let board = forecast_turn.simulate(scenario, player, own_orders, enemy_orders)?;
    let mut score = 0_i64;
    let mut enemy_health = 0;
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
            enemy_health += health;
            score += i64::from((before.hit_points().current() - health) * value);
            continue;
        }
        let risk = if before.kind() == UnitKind::Infantry {
            2
        } else {
            3
        };
        score -= i64::from((before.hit_points().current() - health) * value * risk / 2);
        if let Some(unit) = after {
            // Supplies/fuel are known only for our own force.
            score += i64::from(unit.supplies().current() / 5);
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
                    score += 10;
                }
            }
        }
    }
    Ok(Forecast {
        score: score + score_forecast(&board),
        enemy_health,
        building_health: board
            .buildings
            .iter()
            .map(|building| building.hit_points().current)
            .sum(),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map_definition::MapDefinition,
        test_support::{FixtureValue, TestResult},
        turns,
    };

    fn attack_fixture() -> TestResult<Scenario> {
        MapDefinition::parse(
            r#"{
                "width": 6, "height": 6, "theme": "GreenForest", "depots": [],
                "features": [{"terrain": "Forest", "position": {"x": 0, "y": 1}}],
                "units": [
                    {"id": 1, "playerNumber": "Player1", "kind": "Tank",
                     "position": {"x": 2, "y": 1}, "direction": "West"},
                    {"id": 2, "playerNumber": "Player2", "kind": "Tank",
                     "position": {"x": 1, "y": 2}, "direction": "East"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()
    }

    #[test]
    fn attack_move_can_face_both_axes_of_a_diagonal_threat() -> TestResult {
        let scenario = attack_fixture()?;
        let unit = scenario.units.first().fixture()?;
        let origin = unit.board_position().fixture()?;
        let arrival = Coordinate::new(2, 2);
        let threat = Coordinate::new(1, 3);
        let mut order = hold(unit, origin);
        order.path.push(coordinate_input(arrival));
        order.attack_move = Some(true);
        order.direction = Some(Direction::South);
        // The straight heading is already available, so offer only West.
        assert_eq!(
            nearby_attack_facings(&order, &[threat], None),
            [Direction::West],
        );
        // On a westbound arrival, South becomes the additional legal option.
        order.path = [Coordinate::new(3, 2), arrival]
            .into_iter()
            .map(coordinate_input)
            .collect();
        order.direction = Some(Direction::West);
        assert_eq!(
            nearby_attack_facings(&order, &[threat], None),
            [Direction::South],
        );
        // A remembered threat behind the final step cannot reverse the unit.
        assert!(nearby_attack_facings(&order, &[], Some(Coordinate::new(3, 2))).is_empty());
        Ok(())
    }

    #[test]
    fn forest_only_raises_fog_readiness_when_the_route_enters_it() -> TestResult {
        let scenario = attack_fixture()?;
        let unit = scenario.units.first().fixture()?;
        let origin = unit.board_position().fixture()?;
        let approach = Coordinate::new(1, 1);
        let mut order = hold(unit, origin);
        order.path.push(coordinate_input(approach));
        order.attack_move = Some(true);
        order.direction = Some(Direction::West);
        let visible = BTreeSet::from([origin, approach]);
        assert!(!approaches_fog(&scenario, &visible, &order));

        order.path.push(coordinate_input(Coordinate::new(0, 1)));
        assert!(approaches_fog(&scenario, &visible, &order));
        Ok(())
    }

    #[test]
    fn offers_attack_readiness_on_a_route_around_a_visible_tank() -> TestResult {
        let scenario = attack_fixture()?;
        let unit = scenario.units.first().fixture()?;
        let target = Coordinate::new(1, 3);
        let goal = StrategicGoal {
            target,
            costs: (0..6)
                .flat_map(|x| (0..6).map(move |y| Coordinate::new(x, y)))
                .map(|tile| (tile, distance(tile, target)))
                .collect(),
        };
        let options = candidates(
            &scenario,
            unit,
            &BTreeSet::new(),
            &goal,
            None,
            &BTreeSet::new(),
        )?;
        let approach = [(2, 1), (2, 2), (2, 3), (1, 3)];
        let uses_approach =
            |order: &&UnitOrderInput| order.path.iter().map(|tile| (tile.x, tile.y)).eq(approach);
        let orders = options.iter().filter(uses_approach).collect::<Vec<_>>();
        assert!(orders.iter().any(|order| order.attack_move.is_none()));
        let ready = orders
            .into_iter()
            .find(|order| {
                order.attack_move == Some(true) && order.direction == Some(Direction::North)
            })
            .fixture()?;
        turns::validate(&scenario, unit.player_number(), vec![ready.clone()])?;
        Ok(())
    }
}
