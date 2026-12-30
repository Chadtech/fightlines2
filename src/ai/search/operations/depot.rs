//! Reinforcements and ammunition start at owned factories. Existing trucks
//! can collect completed cargo. New trucks can leave with it already aboard.
use super::{Action, FactoryPickup, Intent, Operation, Planner, drive};
use crate::{
    ai::{
        distance,
        industry::Proposals,
        logistics::{self, Destination},
        neighbors,
        search::end,
        transport,
    },
    combat,
    factory::{DeploymentCargoInput, FactoryCargoInput, FactoryOrdersInput, FactoryPlanDraft},
    map::Coordinate,
    scenario::{ResourceKind, Unit, UnitId, UnitKind},
    supplies,
    turns::{CoordinateInput, UnloadOrderInput, legal_unload},
};

fn square(tile: &CoordinateInput) -> Coordinate {
    Coordinate::new(tile.x as u16, tile.y as u16)
}

fn reserve(orders: &mut FactoryOrdersInput, passengers: &[String], stock: Coordinate, crates: i32) {
    orders
        .deployments
        .retain(|d| !passengers.contains(&d.unit_id));
    // Cancel at most the requested number of conflicting ground placements.
    if let Some(drops) = orders.crate_deployments.as_mut() {
        let mut needed = crates;
        drops.retain(|d| {
            if needed > 0 && square(&d.factory) == stock {
                needed -= 1;
                false
            } else {
                true
            }
        });
    }
}

impl Planner<'_> {
    pub(super) fn collect_reserves(
        &mut self,
        truck: &Unit,
        origin: Coordinate,
    ) -> Result<(), &'static str> {
        let side = self.base.player_number;
        let preferred = self.preferred_target(truck.unit_id());
        let room = (truck.cargo_capacity() as usize)
            .saturating_sub(supplies::occupied_berths(self.board, truck)) as i32;
        let mut missions = Vec::new();
        if let Some(gun) = self
            .board
            .factory_units
            .iter()
            .filter(|u| {
                u.turns_left == 0
                    && u.kind == UnitKind::FieldGun
                    && u.belongs_to(&self.board.buildings, side)
            })
            .min_by_key(|u| (preferred != Some(u.id), distance(u.factory, origin)))
        {
            let crates = i32::from(
                room > 1
                    && self
                        .board
                        .factory_crates
                        .iter()
                        .any(|c| c.factory == gun.factory && c.count > 0),
            );
            missions.push((
                FactoryPickup::Gun,
                gun.id,
                gun.factory,
                FactoryCargoInput {
                    crates,
                    passengers: vec![gun.id.to_string()],
                },
            ));
        }
        if let Some(stock) = self
            .board
            .factory_crates
            .iter()
            .filter(|s| s.count > 0 && s.belongs_to(&self.board.buildings, side))
            .min_by_key(|s| distance(s.factory, origin))
            && let Some(unit) = self
                .recipients(truck.unit_id(), origin, ResourceKind::Supply)
                .first()
            && !truck
                .supply_cargo
                .iter()
                .any(|c| c.kind == ResourceKind::Supply && c.current > 0)
        {
            missions.push((
                FactoryPickup::Provisions,
                unit.unit_id(),
                stock.factory,
                FactoryCargoInput {
                    crates: stock.count.min(room),
                    passengers: vec![],
                },
            ));
        }
        if missions.is_empty() {
            return Ok(());
        }
        let blocked = transport::safe_route_tiles(self.board, truck, &self.base.orders)?;
        for (pickup, target, factory, cargo) in missions {
            let Some(mut order) = drive(
                self.board,
                truck,
                Destination {
                    position: factory,
                    range: 0,
                },
                &blocked,
            )?
            else {
                continue;
            };
            let mut plan = self.base.clone();
            let at_factory = end(&order) == Some(factory);
            if at_factory || pickup == FactoryPickup::Gun {
                reserve(
                    &mut plan.factory_orders,
                    &cargo.passengers,
                    factory,
                    if at_factory { cargo.crates } else { 0 },
                );
            }
            let action = if at_factory {
                order.factory_cargo = Some(cargo);
                Action::Load(pickup)
            } else {
                Action::ReturnToFactory(pickup)
            };
            logistics::replace_order(&mut plan.orders, truck, order)?;
            self.candidates.push(Operation {
                plan,
                truck: truck.unit_id(),
                target,
                action,
            });
        }
        Ok(())
    }

    pub(super) fn reinforce(&mut self, proposals: &mut Proposals<'_>) -> Result<(), &'static str> {
        let side = self.base.player_number;
        if !self.board.factory_units.iter().any(|u| {
            u.kind == UnitKind::Truck
                && u.turns_left == 0
                && u.belongs_to(&self.board.buildings, side)
        }) {
            return Ok(());
        }
        // The industrial planner already reserves a legal load and exit.
        // Compare directed missions for those same trucks, substituting
        // only their deployment and the cargo they use.
        for (_, wave) in proposals.deployments(&self.base.orders)? {
            for deployment in wave.deployments {
                let Some(load) = deployment.preload.as_ref() else {
                    continue;
                };
                let truck =
                    UnitId::parse(&deployment.unit_id).ok_or("invalid reinforcement truck")?;
                let Some(queued) = self.board.factory_units.iter().find(|u| u.id == truck) else {
                    continue;
                };
                let factory = queued.factory;
                let origin = square(&deployment.destination);
                let mut loads = vec![];
                if let Some(gun) = self.board.factory_units.iter().find(|u| {
                    u.kind == UnitKind::FieldGun && load.passengers.contains(&u.id.to_string())
                }) {
                    if let Some(aim) = self.objective(origin) {
                        // Prefer comparing a supplied battery with independent
                        // deployment, even if two guns were ready together.
                        let crates = i32::from(
                            self.board
                                .factory_crates
                                .iter()
                                .any(|c| c.factory == factory && c.count > 0),
                        );
                        let cargo = DeploymentCargoInput {
                            passengers: vec![gun.id.to_string()],
                            crates,
                            drums: vec![],
                        };
                        let range = combat::rules(UnitKind::FieldGun).indirect_range - 1;
                        loads.push((
                            Intent::Transport,
                            gun.id,
                            cargo,
                            Destination {
                                position: aim,
                                range,
                            },
                        ));
                    }
                } else if load.passengers.is_empty() {
                    for resource in [ResourceKind::Supply, ResourceKind::Fuel] {
                        if (resource == ResourceKind::Supply && load.crates == 0)
                            || (resource == ResourceKind::Fuel && load.drums.is_empty())
                        {
                            continue;
                        }
                        if let Some(target) = self.recipients(truck, origin, resource).first() {
                            let position =
                                logistics::planned_destination(&self.base.orders, target)?;
                            loads.push((
                                Intent::from(resource),
                                target.unit_id(),
                                load.clone(),
                                Destination { position, range: 1 },
                            ));
                        }
                    }
                }
                for (intent, target, cargo, goal) in loads {
                    let mut plan = self.base.clone();
                    let orders = &mut plan.factory_orders;
                    orders
                        .deployments
                        .retain(|d| d.unit_id != deployment.unit_id);
                    reserve(orders, &cargo.passengers, factory, cargo.crates);
                    let mut deploy = deployment.clone();
                    deploy.path = None;
                    deploy.preload = Some(cargo);
                    orders.deployments.push(deploy);
                    // Re-project after merging with the rest of the army.
                    // Other deployments may consume fuel or reserve this exit.
                    let Ok(draft) = FactoryPlanDraft::prepare(
                        self.board,
                        self.board,
                        side,
                        &plan.orders,
                        orders.clone(),
                    ) else {
                        continue;
                    };
                    let field = draft
                        .project(self.board)
                        .ok_or("missing reinforcement projection")?;
                    let carrier = field
                        .units
                        .iter()
                        .find(|u| u.unit_id() == truck)
                        .ok_or("missing deployed truck")?;
                    let blocked = transport::safe_route_tiles(self.board, carrier, &plan.orders)?;
                    let Some(route) = drive(&field, carrier, goal, &blocked)? else {
                        continue;
                    };
                    let stop = end(&route).ok_or("missing reinforcement destination")?;
                    let deploy = orders
                        .deployments
                        .last_mut()
                        .ok_or("missing deployment order")?;
                    if route.path.len() > 1 {
                        deploy.path = Some(route.path);
                    }
                    if intent == Intent::Transport
                        && let Some(gun) = field.units.iter().find(|u| u.unit_id() == target)
                        && let Some(exit) = neighbors(stop).find(|&p| {
                            !blocked.contains(&p)
                                && combat::within_indirect_range(p, goal.position, goal.range + 1)
                                && legal_unload(&field, gun, p, Some(truck))
                        })
                    {
                        deploy.unloads = Some(vec![UnloadOrderInput::new(target, exit)]);
                    }
                    self.candidates.push(Operation {
                        plan,
                        truck,
                        target,
                        action: Action::Deploy(intent),
                    });
                }
            }
        }
        Ok(())
    }
}
