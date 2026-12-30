//! Build variations on one complete turn. No enemy orders, hidden units or
//! private enemy stock are available here.
use crate::{
    ai::{
        artillery_spotters, coordinate_input, distance, hold,
        industry::Proposals,
        logistics,
        memory::Contact,
        neighbors,
        search::{can_sabotage, end, key},
    },
    factory::FactoryOrdersInput,
    game_log::Submission,
    scenario::{Direction, Scenario, Unit, UnitKind},
    turns::{AcceptedTurnPlan, UnitOrderInput, UnloadOrderInput, legal_unload},
};
use rand::{rngs::StdRng, seq::SliceRandom};
use std::collections::{BTreeSet, VecDeque};

const MAX_PLANS: usize = 12;
type Group = VecDeque<Submission>;

fn change(
    base: &Submission,
    unit: &Unit,
    order: UnitOrderInput,
) -> Result<Submission, &'static str> {
    let mut plan = base.clone();
    logistics::replace_order(&mut plan.orders, unit, order)?;
    Ok(plan)
}

fn contacts(board: &Scenario, base: &Submission, own: &[&Unit]) -> Result<Group, &'static str> {
    let mut options = Group::new();
    let targets: Vec<_> = board
        .units
        .iter()
        .filter(|u| u.player_number() != base.player_number)
        .filter_map(Unit::board_position)
        .collect();
    for &unit in own
        .iter()
        .filter(|u| matches!(u.kind(), UnitKind::Tank | UnitKind::Infantry))
    {
        let Some(origin) = unit.board_position() else {
            continue;
        };
        let Some(direction) = targets
            .iter()
            .find_map(|&tile| Direction::between(origin, tile))
        else {
            continue;
        };
        let mut attack = hold(unit, origin);
        attack.attack_move = Some(true);
        attack.direction = Some(direction);
        let mut ambush = hold(unit, origin);
        ambush.ambush = Some(true);
        ambush.direction = Some(direction);
        for order in [attack, ambush, hold(unit, origin)] {
            options.push_back(change(base, unit, order)?);
        }
        if options.len() >= 9 {
            break;
        }
    }
    // If a plain step stops beside a contact, offer readiness along that
    // exact route. This can still be affordable on the last tank of fuel.
    for &unit in own
        .iter()
        .filter(|u| matches!(u.kind(), UnitKind::Tank | UnitKind::Infantry))
    {
        let Some(order) = base
            .orders
            .iter()
            .find(|o| o.unit_id == unit.id() && o.path.len() > 1)
        else {
            continue;
        };
        let Some(tile) = end(order) else { continue };
        if let Some(direction) = targets.iter().find_map(|&p| Direction::between(tile, p)) {
            let mut attack = order.clone();
            attack.attack_move = Some(true);
            attack.direction = Some(direction);
            options.push_back(change(base, unit, attack)?);
        }
    }
    Ok(options)
}

fn ordinary(
    board: &Scenario,
    base: &Submission,
    own: &[&Unit],
    memory: &[Contact],
    proposals: &mut Proposals<'_>,
    rng: &mut StdRng,
) -> Result<Group, &'static str> {
    let mut units = Vec::new();
    for &unit in own.iter().take(6) {
        let origin = unit.board_position().ok_or("missing mover")?;
        let original = base
            .orders
            .iter()
            .find(|o| o.unit_id == unit.id())
            .ok_or("missing teacher order")?;
        let blocked = base
            .orders
            .iter()
            .filter(|o| o.unit_id != original.unit_id)
            .filter_map(end)
            .collect();
        let goal = artillery_spotters::strategic_goal(board, unit)?;
        let contact = Contact::near(memory, unit, origin);
        let mut routes = artillery_spotters::candidates(
            board,
            unit,
            &blocked,
            &goal,
            contact,
            &BTreeSet::new(),
        )?;
        routes.shuffle(rng);
        let mut choices = VecDeque::new();
        if can_sabotage(board, unit, origin) {
            let mut order = hold(unit, origin);
            order.sabotage = Some(true);
            choices.push_back(order);
        }
        if let Some(order) = proposals.recommend(unit, &base.orders, original)? {
            choices.push_back(order);
        }
        let mut seen = BTreeSet::from([key(original)?]);
        for order in routes {
            if !seen.insert(key(&order)?) {
                continue;
            }
            choices.push_back(order);
        }
        units.push((unit, choices));
    }
    // Try one variation per mover before taking another route for that unit.
    let mut options = Group::new();
    while options.len() < MAX_PLANS * 2 {
        let before = options.len();
        for (unit, choices) in &mut units {
            if let Some(order) = choices.pop_front() {
                options.push_back(change(base, unit, order)?);
            }
        }
        if options.len() == before {
            break;
        }
    }
    Ok(options)
}

fn transports(board: &Scenario, base: &Submission, own: &[&Unit]) -> Result<Group, &'static str> {
    let mut options = Group::new();
    for &truck in own.iter().filter(|u| u.kind() == UnitKind::Truck) {
        let origin = truck.board_position().ok_or("missing truck origin")?;
        let passengers: Vec<_> = board
            .units
            .iter()
            .filter(|u| u.carrier_id() == Some(truck.unit_id()))
            .collect();
        let parked = hold(truck, origin);
        if !passengers.is_empty() {
            let mut waiting = change(base, truck, parked.clone())?;
            for passenger in &passengers {
                logistics::replace_order(&mut waiting.orders, passenger, hold(passenger, origin))?;
            }
            let reserved: BTreeSet<_> = waiting.orders.iter().filter_map(end).collect();
            let mut exits = BTreeSet::new();
            let mut unloads = vec![];
            for passenger in passengers {
                if let Some(exit) = neighbors(origin).find(|&p| {
                    !reserved.contains(&p)
                        && !exits.contains(&p)
                        && legal_unload(board, passenger, p, Some(truck.unit_id()))
                }) {
                    exits.insert(exit);
                    unloads.push(UnloadOrderInput::new(passenger.unit_id(), exit));
                }
            }
            if !unloads.is_empty() {
                let mut unload = parked.clone();
                unload.unloads = Some(unloads);
                options.push_back(change(&waiting, truck, unload)?);
            }
            options.push_back(waiting);
        }
        for &rider in own {
            if let Some(tile) = rider.board_position()
                && distance(tile, origin) == 1
                && board.loading_pair(rider, truck).is_some()
            {
                let mut board_order = hold(rider, tile);
                board_order.path.push(coordinate_input(origin));
                let mut pickup = change(base, truck, parked.clone())?;
                logistics::replace_order(&mut pickup.orders, rider, board_order)?;
                options.push_back(pickup);
                break;
            }
        }
    }
    Ok(options)
}

fn economy(
    base: &Submission,
    proposals: &mut Proposals<'_>,
    rng: &mut StdRng,
) -> Result<(Group, Group), &'static str> {
    let mut deployment = Group::new();
    let mut purchasing = Group::new();
    let replace = |factory_orders| Submission {
        factory_orders,
        ..base.clone()
    };
    let current = &base.factory_orders;
    if !current.deployments.is_empty() || current.crate_deployments.is_some() {
        deployment.push_back(replace(FactoryOrdersInput {
            purchases: current.purchases.clone(),
            ..FactoryOrdersInput::default()
        }));
    }
    // Keep single and full waves in contention even with many truck exits.
    let mut waves = proposals.deployments(&base.orders)?;
    waves.shuffle(rng);
    waves.sort_by_key(|(priority, _)| *priority);
    for (_, mut wave) in waves {
        wave.purchases.clone_from(&current.purchases);
        deployment.push_back(replace(wave));
    }
    let mut saving = current.clone();
    saving.purchases.clear();
    if !current.purchases.is_empty() {
        purchasing.push_back(replace(saving.clone()));
    }
    let mut buys = proposals.purchases(&saving);
    buys.shuffle(rng);
    for plan in buys {
        purchasing.push_back(replace(plan));
    }
    Ok((deployment, purchasing))
}

fn combined(
    board: &Scenario,
    base: &Submission,
    proposals: &Proposals<'_>,
    tactical: &Group,
    deployment: &Group,
    buying: &Group,
) -> Result<Group, &'static str> {
    let mut options = Group::new();
    let mut expedition = base.clone();
    proposals.transport(&mut expedition.orders)?;
    options.push_back(expedition);
    let mut support = base.clone();
    logistics::support_with_freight(board, base.player_number, &mut support.orders, true, None)?;
    options.push_back(support.clone());
    proposals.transport(&mut support.orders)?;
    options.push_back(support);
    for (action, economy) in tactical.iter().take(3).zip(deployment.iter().chain(buying)) {
        let mut joint = action.clone();
        joint.factory_orders.clone_from(&economy.factory_orders);
        options.push_back(joint);
    }
    Ok(options)
}

pub(super) fn alternatives(
    board: &Scenario,
    base: &Submission,
    memory: &[Contact],
    proposals: &mut Proposals<'_>,
    rng: &mut StdRng,
) -> Result<Vec<Submission>, &'static str> {
    let mut own: Vec<_> = board
        .units
        .iter()
        .filter(|u| u.player_number() == base.player_number && u.board_position().is_some())
        .collect();
    own.shuffle(rng);
    let tactical = ordinary(board, base, &own, memory, proposals, rng)?;
    let (deploy, buy) = economy(base, proposals, rng)?;
    let transport = transports(board, base, &own)?;
    let joint = combined(board, base, proposals, &tactical, &deploy, &buy)?;
    // Give adjacent tanks the same stationary shots even at zero fuel.
    own.sort_by_key(|u| u.kind() != UnitKind::Tank);
    let immediate = contacts(board, base, &own)?;
    let mut groups = [immediate, tactical, transport, deploy, buy, joint];
    let mut seen = BTreeSet::from([key(base)?]);
    let mut kept = vec![];
    // Spend the first pass across different decisions, then round-robin
    // unused capacity. Illegal and duplicate suggestions never cost a slot.
    for round in 0..MAX_PLANS {
        let before = kept.len();
        for (group, quota) in groups.iter_mut().zip([3, 2, 1, 2, 1, 1]) {
            for _ in 0..if round == 0 { quota } else { 1 } {
                while let Some(plan) = group.pop_front() {
                    if seen.insert(key(&plan)?)
                        && AcceptedTurnPlan::validate(
                            board,
                            base.player_number,
                            plan.orders.clone(),
                            plan.factory_orders.clone(),
                        )
                        .is_ok()
                    {
                        kept.push(plan);
                        if kept.len() == MAX_PLANS - 1 {
                            return Ok(kept);
                        }
                        break;
                    }
                }
            }
        }
        if before == kept.len() {
            break;
        }
    }
    Ok(kept)
}
