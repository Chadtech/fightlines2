//! A rendezvous and a firing position are separate legs. Only current
//! friendly positions and projected threats inform the route.
use super::{Action, Operation, Planner, drive, position};
use crate::{
    ai::{
        distance, hold,
        logistics::{self, Destination},
        neighbors,
        search::end,
        transport,
    },
    combat,
    map::Coordinate,
    scenario::{BuildingKind, Unit, UnitKind},
    turns::{UnloadOrderInput, legal_unload},
};

impl Planner<'_> {
    pub(super) fn objective(&self, origin: Coordinate) -> Option<Coordinate> {
        let side = self.base.player_number;
        let buildings = self
            .board
            .buildings
            .iter()
            .filter(|b| b.owner == Some(side.opponent()) && !b.is_destroyed())
            .map(|b| {
                let priority = match b.kind {
                    BuildingKind::Factory | BuildingKind::Refinery => 4,
                    BuildingKind::City => 2,
                    _ => 0,
                };
                (distance(origin, b.position) - priority, b.position)
            });
        let visible = self
            .board
            .units
            .iter()
            .filter(|u| u.player_number() != side)
            .filter_map(|u| {
                let p = u.board_position()?;
                let priority = if u.kind() == UnitKind::FieldGun { 3 } else { 0 };
                Some((distance(origin, p) - priority, p))
            });
        buildings.chain(visible).min().map(|(_, p)| p)
    }

    /// Collect a rear gun without making it spend its own movement supply
    /// to board. Leave the alternative of a current shot to the base plan.
    pub(super) fn collect_gun(
        &mut self,
        truck: &Unit,
        origin: Coordinate,
    ) -> Result<(), &'static str> {
        let preferred = self.preferred_target(truck.unit_id());
        let range = combat::rules(UnitKind::FieldGun).indirect_range;
        let mut guns = Vec::new();
        for gun in self.board.units.iter().filter(|u| {
            u.kind() == UnitKind::FieldGun && self.board.loading_pair(u, truck).is_some()
        }) {
            let tile = position(gun)?;
            let Some(aim) = self.objective(tile) else {
                continue;
            };
            if combat::within_indirect_range(tile, aim, range) && preferred != Some(gun.unit_id()) {
                continue;
            }
            guns.push((
                (preferred != Some(gun.unit_id()), distance(origin, tile)),
                gun,
                tile,
            ));
        }
        guns.sort_by_key(|(key, _, _)| *key);
        for (_, gun, tile) in guns.into_iter().take(2) {
            let mut blocked = transport::safe_route_tiles(self.board, truck, &self.base.orders)?;
            // The truck must enter the passenger's reserved square to board it.
            blocked.remove(&tile);
            let Some(order) = drive(
                self.board,
                truck,
                Destination {
                    position: tile,
                    range: 0,
                },
                &blocked,
            )?
            else {
                continue;
            };
            let arrived = end(&order) == Some(tile);
            let mut plan = self.base.clone();
            logistics::replace_order(&mut plan.orders, truck, order)?;
            logistics::replace_order(&mut plan.orders, gun, hold(gun, tile))?;
            self.candidates.push(Operation {
                plan,
                truck: truck.unit_id(),
                target: gun.unit_id(),
                action: if arrived {
                    Action::BoardGun
                } else {
                    Action::RendezvousWithGun
                },
            });
        }
        Ok(())
    }

    pub(super) fn deploy_guns(
        &mut self,
        truck: &Unit,
        origin: Coordinate,
    ) -> Result<(), &'static str> {
        let passengers: Vec<_> = self
            .board
            .units
            .iter()
            .filter(|u| u.carrier_id() == Some(truck.unit_id()))
            .collect();
        let Some(gun) = passengers
            .iter()
            .copied()
            .filter(|u| u.kind() == UnitKind::FieldGun)
            .min_by_key(|u| self.preferred_target(truck.unit_id()) != Some(u.unit_id()))
        else {
            return Ok(());
        };
        let Some(aim) = self.objective(origin) else {
            return Ok(());
        };
        let range = combat::rules(UnitKind::FieldGun).indirect_range;
        let blocked = transport::safe_route_tiles(self.board, truck, &self.base.orders)?;
        let mut approaches = vec![hold(truck, origin)];
        if let Some(order) = drive(
            self.board,
            truck,
            Destination {
                position: aim,
                range: range - 1,
            },
            &blocked,
        )? && order.path.len() > 1
        {
            approaches.push(order);
        }
        let mut fresh = self.base.clone();
        for rider in passengers {
            logistics::replace_order(&mut fresh.orders, rider, hold(rider, origin))?;
        }
        for mut order in approaches {
            let stop = end(&order).ok_or("missing artillery carrier stop")?;
            let exit = neighbors(stop)
                .filter(|&p| {
                    !blocked.contains(&p)
                        && legal_unload(self.board, gun, p, Some(truck.unit_id()))
                        && combat::within_indirect_range(p, aim, range)
                })
                .min_by_key(|&p| {
                    let dist = distance(p, aim);
                    // Keep some room for a target to move while staying
                    // behind the direct combat line.
                    ((dist - (range - 1)).abs(), p)
                });
            let action = if let Some(tile) = exit {
                order.unloads = Some(vec![UnloadOrderInput::new(gun.unit_id(), tile)]);
                Action::EstablishFiringPosition
            } else if stop != origin {
                Action::CarryGunToFront
            } else {
                continue;
            };
            let mut plan = fresh.clone();
            logistics::replace_order(&mut plan.orders, truck, order)?;
            self.candidates.push(Operation {
                plan,
                truck: truck.unit_id(),
                target: gun.unit_id(),
                action,
            });
        }
        Ok(())
    }
}
