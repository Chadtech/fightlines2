//! Generate complete legal alternative turns from one fog-limited board.
//! Each alternative changes a carrier, plus only its dependents and storage
//! reservations. The beneficiary's stable ID survives loading and dismount.
mod depot;
mod guns;
#[cfg(test)]
mod tests;

use crate::{
    ai::{
        affordable_path, coordinate_input, distance, hold,
        industry::Proposals,
        logistics::{self, Destination},
        neighbors,
        search::{end, key},
    },
    game_log::Submission,
    map::Coordinate,
    scenario::{ResourceKind, Scenario, Unit, UnitId, UnitKind},
    supplies,
    turns::{AcceptedTurnPlan, CrateUnloadInput, UnitOrderInput},
};
use std::{cmp::Reverse, collections::BTreeSet};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Intent {
    Supply,
    Fuel,
    Transport,
}

impl From<ResourceKind> for Intent {
    fn from(resource: ResourceKind) -> Self {
        match resource {
            ResourceKind::Supply => Self::Supply,
            ResourceKind::Fuel => Self::Fuel,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum FactoryPickup {
    Gun,
    Provisions,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Action {
    Collect(ResourceKind),
    Deliver(ResourceKind),
    Drop(ResourceKind),
    ReturnToFactory(FactoryPickup),
    Load(FactoryPickup),
    Deploy(Intent),
    RendezvousWithGun,
    BoardGun,
    CarryGunToFront,
    EstablishFiringPosition,
}

impl Action {
    fn same_category(self, other: Self) -> bool {
        // Reserve only one shortlist slot for the trip back to a factory,
        // even when the trucks plan to pick up different cargo.
        match (self, other) {
            (Self::ReturnToFactory(_), Self::ReturnToFactory(_)) => true,
            _ => self == other,
        }
    }
}

#[derive(Clone)]
pub(super) struct Operation {
    pub(super) plan: Submission,
    pub(super) truck: UnitId,
    pub(super) target: UnitId,
    action: Action,
}

impl Operation {
    pub(super) fn intent(&self) -> Intent {
        match self.action {
            Action::Collect(resource) | Action::Deliver(resource) | Action::Drop(resource) => {
                resource.into()
            }
            Action::ReturnToFactory(pickup) | Action::Load(pickup) => match pickup {
                FactoryPickup::Gun => Intent::Transport,
                FactoryPickup::Provisions => Intent::Supply,
            },
            Action::Deploy(intent) => intent,
            Action::RendezvousWithGun
            | Action::BoardGun
            | Action::CarryGunToFront
            | Action::EstablishFiringPosition => Intent::Transport,
        }
    }
}

const MAX_OPERATIONS: usize = 6;
const MAX_TRUCKS: usize = 3;

struct Planner<'a> {
    board: &'a Scenario,
    base: &'a Submission,
    preferred: Option<(UnitId, UnitId)>,
    candidates: Vec<Operation>,
}

pub(super) fn generate(
    board: &Scenario,
    base: &Submission,
    proposals: &mut Proposals<'_>,
    preferred: Option<(UnitId, UnitId)>,
) -> Result<Vec<Operation>, &'static str> {
    let mut planner = Planner {
        board,
        base,
        preferred,
        candidates: Vec::new(),
    };
    let mut trucks: Vec<_> = board
        .units
        .iter()
        .filter(|u| {
            u.player_number() == base.player_number
                && u.kind() == UnitKind::Truck
                && u.board_position().is_some()
        })
        .collect();
    trucks.sort_by_key(|u| {
        (
            preferred.is_none_or(|(truck, _)| truck != u.unit_id()),
            Reverse(board.passenger_count(u.unit_id())),
            Reverse(u.supply_cargo.len()),
        )
    });
    for truck in trucks.into_iter().take(MAX_TRUCKS) {
        let origin = truck.board_position().ok_or("missing carrier origin")?;
        if board.passenger_count(truck.unit_id()) > 0 {
            planner.deploy_guns(truck, origin)?;
        } else {
            if supplies::occupied_berths(board, truck) < truck.cargo_capacity() as usize {
                planner.collect_gun(truck, origin)?;
                planner.collect_reserves(truck, origin)?;
            }
            for resource in [ResourceKind::Supply, ResourceKind::Fuel] {
                planner.freight(truck, origin, resource)?;
            }
        }
    }
    planner.reinforce(proposals)?;
    planner.finish()
}

fn position(unit: &Unit) -> Result<Coordinate, &'static str> {
    unit.board_position()
        .ok_or("missing logistics unit position")
}

fn drive(
    board: &Scenario,
    truck: &Unit,
    destination: Destination,
    blocked: &BTreeSet<Coordinate>,
) -> Result<Option<UnitOrderInput>, &'static str> {
    let origin = position(truck)?;
    let Some(path) = logistics::path_to(board, truck, origin, destination, blocked)? else {
        return Ok(None);
    };
    let prefix = affordable_path(board, truck, &path, false)?;
    if prefix.len() == 1 && path.len() > 1 {
        return Ok(None);
    }
    let mut order = hold(truck, origin);
    order.path = prefix.into_iter().map(coordinate_input).collect();
    Ok(Some(order))
}

impl Planner<'_> {
    fn preferred_target(&self, truck: UnitId) -> Option<UnitId> {
        self.preferred
            .filter(|&(id, _)| id == truck)
            .map(|(_, unit)| unit)
    }

    /// Give different shortages a chance at the same truck, and favor a
    /// previous beneficiary without forcing the controller to keep serving it.
    fn recipients(&self, truck: UnitId, origin: Coordinate, resource: ResourceKind) -> Vec<&Unit> {
        let preferred = self.preferred_target(truck);
        let mut options = Vec::new();
        for unit in self
            .board
            .units
            .iter()
            .filter(|u| u.player_number() == self.base.player_number && u.kind().is_combat())
        {
            let Some(p) = unit.board_position() else {
                continue;
            };
            let (current, capacity) = match resource {
                ResourceKind::Supply => (unit.supplies().current(), unit.supplies().maximum()),
                ResourceKind::Fuel => match unit.fuel() {
                    Some(tank) => (tank.current, tank.maximum),
                    None => continue,
                },
            };
            let available = 100 * current / capacity.max(1);
            if available > 75
                && unit.kind() != UnitKind::FieldGun
                && preferred != Some(unit.unit_id())
            {
                continue;
            }
            let priority = (
                preferred != Some(unit.unit_id()),
                available > 25,
                unit.kind() != UnitKind::FieldGun,
                available + distance(p, origin),
            );
            options.push((priority, unit));
        }
        options.sort_by_key(|(key, _)| *key);
        options.into_iter().map(|(_, unit)| unit).collect()
    }

    fn freight(
        &mut self,
        truck: &Unit,
        origin: Coordinate,
        kind: ResourceKind,
    ) -> Result<(), &'static str> {
        let carried = truck
            .supply_cargo
            .iter()
            .position(|c| c.kind == kind && c.current > 0);
        if carried.is_none()
            && supplies::occupied_berths(self.board, truck) >= truck.cargo_capacity() as usize
        {
            return Ok(());
        }
        let mut options = vec![];
        let count = if carried.is_some() { 2 } else { 1 };
        for target in self
            .recipients(truck.unit_id(), origin, kind)
            .into_iter()
            .take(count)
        {
            let Some(route) =
                logistics::freight_plan(self.board, truck, &self.base.orders, kind, target, 0)?
            else {
                continue;
            };
            let stop = end(&route.order).ok_or("missing delivery destination")?;
            if carried.is_none()
                && stop == origin
                && route.order.load_crates.is_none()
                && route.order.pickup_ground_freight.is_none()
            {
                continue;
            }
            let mut plan = self.base.clone();
            logistics::replace_order(&mut plan.orders, truck, route.order)?;
            // A unit that can still fire from its rendezvous need not give
            // up the shot to take delivery of fresh ammunition afterward.
            if !route.dependent_orders.is_empty()
                && logistics::planned_destination(&plan.orders, target)? != position(target)?
            {
                logistics::replace_order(
                    &mut plan.orders,
                    target,
                    hold(target, position(target)?),
                )?;
            }
            let location = logistics::planned_destination(&plan.orders, target)?;
            let operation = Operation {
                plan,
                truck: truck.unit_id(),
                target: target.unit_id(),
                action: match carried {
                    None => Action::Collect(kind),
                    Some(_) => Action::Deliver(kind),
                },
            };
            if let Some(slot) = carried
                && let Some(exit) = neighbors(stop).find(|&tile| {
                    supplies::adjacent(tile, location)
                        && supplies::legal_crate_exit(
                            self.board,
                            self.base.player_number,
                            stop,
                            tile,
                        )
                        && !self.board.units.iter().any(|u| {
                            u.player_number() != self.base.player_number
                                && u.board_position()
                                    .is_some_and(|p| supplies::adjacent(p, tile))
                        })
                })
            {
                let mut drop = operation.clone();
                let order = drop
                    .plan
                    .orders
                    .iter_mut()
                    .find(|o| o.unit_id == truck.id())
                    .ok_or("no truck order")?;
                order.crate_unloads = Some(vec![CrateUnloadInput::new(slot as i32, exit)]);
                drop.action = Action::Drop(kind);
                if supplies::adjacent(stop, location) {
                    options.push(operation);
                }
                options.push(drop);
            } else if stop != origin || supplies::adjacent(stop, location) || carried.is_none() {
                options.push(operation);
            }
        }
        self.candidates.extend(options);
        Ok(())
    }

    fn finish(mut self) -> Result<Vec<Operation>, &'static str> {
        // Preserve competing kinds of operation when many carriers can
        // address the same shortage. Validate *after* combining orders.
        let mut seen = BTreeSet::from([key(self.base)?]);
        let mut retained: Vec<Operation> = vec![];
        let mut reserve = vec![];
        self.candidates.sort_by_key(|op| {
            let launch = op
                .plan
                .factory_orders
                .deployments
                .iter()
                .any(|d| d.unit_id == op.truck.to_string());
            (self.preferred != Some((op.truck, op.target)), !launch)
        });
        for op in self.candidates {
            let plan = &op.plan;
            if !seen.insert(key(plan)?)
                || AcceptedTurnPlan::validate(
                    self.board,
                    plan.player_number,
                    plan.orders.clone(),
                    plan.factory_orders.clone(),
                )
                .is_err()
            {
                continue;
            }
            if retained
                .iter()
                .any(|kept| kept.action.same_category(op.action))
            {
                reserve.push(op);
            } else {
                retained.push(op);
                if retained.len() == MAX_OPERATIONS {
                    break;
                }
            }
        }
        Ok(retained
            .into_iter()
            .chain(reserve)
            .take(MAX_OPERATIONS)
            .collect())
    }
}
