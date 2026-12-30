//! Alternatives for fielded and newly deployed transports. Each uses the
//! same ordinary unit orders as the rest of the deployment finalists.
use super::{
    DeploymentPriority, FactoryChoice, Planner, coordinate_input, destination, distance, neighbors,
    route,
};
use crate::{
    factory::{
        self, DeploymentCargoInput, ExitCrate, FactoryCrateDeploymentInput, FactoryDeploymentInput,
        FactoryOrdersInput, FactoryPlanDraft, FactoryUnit,
    },
    map::Coordinate,
    scenario::{ResourceKind, UnitKind},
    supplies,
    turns::UnitOrderInput,
};
use std::collections::BTreeSet;

fn reserve(unit: &FactoryUnit, exit: Coordinate) -> FactoryOrdersInput {
    FactoryOrdersInput {
        deployments: vec![FactoryDeploymentInput::stationary(
            unit.id,
            coordinate_input(exit),
        )],
        ..FactoryOrdersInput::default()
    }
}

fn crate_drop(factory: Coordinate, exit: Coordinate) -> FactoryCrateDeploymentInput {
    FactoryCrateDeploymentInput {
        factory: coordinate_input(factory),
        destination: coordinate_input(exit),
    }
}

fn available(unit: &FactoryUnit, orders: &[UnitOrderInput]) -> bool {
    unit.turns_left == 0
        && !orders
            .iter()
            .filter_map(|o| o.factory_cargo.as_ref())
            .any(|cargo| cargo.passengers.contains(&unit.id.to_string()))
}

impl Planner<'_> {
    fn crates_available(&self, factory: Coordinate, orders: &[UnitOrderInput]) -> i32 {
        let stock = self
            .board
            .factory_crates
            .iter()
            .find(|c| c.factory == factory)
            .map_or(0, |c| c.count);
        let assigned: i32 = orders
            .iter()
            .filter(|o| destination(o) == Some(factory))
            .filter_map(|o| o.factory_cargo.as_ref())
            .map(|c| c.crates)
            .sum();
        (stock - assigned).max(0)
    }

    fn load_fielded_trucks(&self, orders: &[UnitOrderInput], plans: &mut Vec<FactoryChoice>) {
        for truck in self.board.units.iter().filter(|u| {
            u.kind() == UnitKind::Truck
                && u.player_number() == self.player
                && supplies::occupied_berths(self.board, u) < u.cargo_capacity() as usize
        }) {
            let Some(tile) = truck.board_position() else {
                continue;
            };
            if let Some(unit) = self.board.factory_units.iter().find(|u| {
                u.kind == UnitKind::Infantry
                    && distance(u.factory, tile) == 1
                    && available(u, orders)
            }) && orders
                .iter()
                .any(|o| o.unit_id == truck.id() && o.path.len() == 1)
            {
                plans.push((DeploymentPriority::Transport, reserve(unit, tile)));
            }
            if let Some(stock) = self.board.factory_crates.iter().find(|c| {
                distance(c.factory, tile) == 1
                    && self.crates_available(c.factory, orders) > 0
                    && supplies::legal_crate_exit(self.board, self.player, c.factory, tile)
            }) {
                plans.push((
                    DeploymentPriority::Other,
                    FactoryOrdersInput {
                        crate_deployments: Some(vec![crate_drop(stock.factory, tile)]),
                        ..FactoryOrdersInput::default()
                    },
                ));
            }
        }
    }

    /// Use the resolver's projection so passenger weight and freight are
    /// already aboard when the route's affordable prefix is calculated.
    fn route_truck(
        &self,
        orders: &[UnitOrderInput],
        plan: &mut FactoryOrdersInput,
        queued: &FactoryUnit,
        blocked: &BTreeSet<Coordinate>,
    ) -> Result<(), &'static str> {
        let draft =
            FactoryPlanDraft::prepare(self.board, self.board, self.player, orders, plan.clone())?;
        let projected = draft.project(self.board).ok_or("missing projected truck")?;
        let truck = projected
            .units
            .iter()
            .find(|u| u.unit_id() == queued.id)
            .ok_or("missing truck at deployment")?;
        let origin = truck.board_position().ok_or("missing truck exit")?;
        let target = projected
            .units
            .iter()
            .filter(|u| {
                u.player_number() == self.player
                    && u.kind().is_combat()
                    && truck.supply_cargo.iter().any(|load| match load.kind {
                        ResourceKind::Supply => u.supplies().current() < u.supplies().maximum() / 2,
                        ResourceKind::Fuel => u.fuel().is_some_and(|f| f.current < f.maximum / 2),
                    })
            })
            .filter_map(|u| u.board_position())
            .min_by_key(|&p| distance(origin, p))
            .or_else(|| self.enemy_factory(origin));
        if let Some(goal) = target {
            let path = route(&projected, truck, goal, blocked, false)?;
            if path.len() > 1 {
                plan.deployments
                    .first_mut()
                    .ok_or("missing truck route")?
                    .path = Some(path.into_iter().map(coordinate_input).collect());
            }
        }
        Ok(())
    }

    fn preload_choices(
        &self,
        orders: &[UnitOrderInput],
        queued: &FactoryUnit,
        exit: Coordinate,
        blocked: &BTreeSet<Coordinate>,
        plans: &mut Vec<FactoryChoice>,
    ) -> Result<(), &'static str> {
        let factory = queued.factory;
        let empty = reserve(queued, exit);
        let stock = self.crates_available(factory, orders);
        // Reserve up to one more tankful for a delivery drum, after the
        // truck's own draw and after ordinary refinery pickups.
        let fuel = factory::deployment_fuel(self.board, self.player, orders, &empty, queued)?
            .min(supplies::rules().fuel_drum_capacity);
        let mut riders: Vec<_> = self
            .board
            .factory_units
            .iter()
            .filter(|u| {
                u.factory == factory
                    && matches!(u.kind, UnitKind::Infantry | UnitKind::FieldGun)
                    && available(u, orders)
            })
            .collect();
        riders.sort_by_key(|u| u.kind != UnitKind::FieldGun);
        let room = queued.deployed_unit(self.player, exit, 0).cargo_capacity();
        let mut loads = Vec::new();
        if !riders.is_empty() {
            let passengers: Vec<_> = riders
                .into_iter()
                .take(room as usize)
                .map(|u| u.id.to_string())
                .collect();
            loads.push(DeploymentCargoInput {
                crates: stock.min(room - passengers.len() as i32),
                passengers,
                drums: Vec::new(),
            });
        }
        if stock > 0 || fuel > 0 {
            let drums: Vec<_> = (fuel > 0).then_some(fuel).into_iter().collect();
            loads.push(DeploymentCargoInput {
                crates: stock.min(room - drums.len() as i32),
                passengers: Vec::new(),
                drums,
            });
        }
        let mut empty_trip = None;
        for cargo in loads {
            let mut loaded = empty.clone();
            let truck = loaded.deployments.first_mut().ok_or("missing truck")?;
            truck.preload = Some(cargo);
            self.route_truck(orders, &mut loaded, queued, blocked)?;
            if empty_trip.is_none() {
                // Compare moving from the same exit, using the loaded route.
                let mut other = loaded.clone();
                other
                    .deployments
                    .first_mut()
                    .ok_or("missing truck")?
                    .preload = None;
                empty_trip = Some(other);
            }
            plans.push((DeploymentPriority::Transport, loaded));
        }
        if let Some(plan) = empty_trip {
            plans.push((DeploymentPriority::Other, plan));
        }
        Ok(())
    }

    pub(super) fn dispatch(
        &self,
        orders: &[UnitOrderInput],
        plans: &mut Vec<FactoryChoice>,
    ) -> Result<(), &'static str> {
        let blocked: BTreeSet<_> = self
            .board
            .units
            .iter()
            .filter_map(|u| u.board_position())
            .chain(orders.iter().filter_map(destination))
            .collect();
        for truck in self
            .board
            .factory_units
            .iter()
            .filter(|u| u.kind == UnitKind::Truck && u.turns_left == 0)
        {
            let factory = truck.factory;
            let target = self.enemy_factory(factory);
            let mut exits: Vec<_> = neighbors(factory)
                .chain([factory])
                .filter(|p| !blocked.contains(p) && factory::passable(self.board, truck.kind, *p))
                .collect();
            exits.sort_by_key(|&p| target.map_or(0, |q| distance(p, q)));
            let Some(&exit) = exits.first() else { continue };
            let before = plans.len();
            self.preload_choices(orders, truck, exit, &blocked, plans)?;
            let visible = exits.iter().copied().find(|&p| {
                self.board
                    .supply_crates
                    .iter()
                    .any(|c| c.position == p && c.stock.kind == ResourceKind::Supply)
            });
            let placement = visible.or_else(|| {
                exits.iter().copied().find(|&p| {
                    self.crates_available(factory, orders) > 0
                        && supplies::legal_crate_exit(self.board, self.player, factory, p)
                })
            });
            if let Some(tile) = placement {
                let mut loaded = reserve(truck, tile);
                if visible.is_none() {
                    loaded.crate_deployments = Some(vec![crate_drop(factory, tile)]);
                }
                loaded
                    .deployments
                    .first_mut()
                    .ok_or("missing truck")?
                    .exit_crate = Some(ExitCrate::Load);
                self.route_truck(orders, &mut loaded, truck, &blocked)?;
                let mut leave = loaded.clone();
                leave
                    .deployments
                    .first_mut()
                    .ok_or("missing truck")?
                    .exit_crate = Some(ExitCrate::Leave);
                plans.push((DeploymentPriority::Other, loaded));
                plans.push((DeploymentPriority::Other, leave));
            }
            // One useful convoy per turn leaves room for direct placements.
            if plans.len() > before {
                break;
            }
        }
        self.load_fielded_trucks(orders, plans);
        Ok(())
    }
}
