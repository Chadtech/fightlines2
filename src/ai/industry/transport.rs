//! Truck trips to take factory stock or pick up fielded units.
use super::Planner;
use crate::{
    ai::{
        affordable_path, coordinate_input, distance, hold,
        logistics::{self, Destination},
        neighbors, route,
    },
    combat,
    factory::{FactoryCargoInput, FactoryOrdersInput},
    scenario::{Unit, UnitKind},
    supplies,
    turns::{AcceptedTurnPlan, UnitOrderInput, UnloadOrderInput, legal_unload},
};

impl Planner<'_> {
    /// Send guns to the outer edge of their actual firing circle. Field guns
    /// cannot afford to walk the full distance from the starting factories.
    fn haul(&self, truck: &Unit, orders: &mut [UnitOrderInput]) -> Result<bool, &'static str> {
        let Some(origin) = truck.board_position() else {
            return Ok(false);
        };
        let Some(goal) = self.enemy_factory(origin) else {
            return Ok(false);
        };
        let mut blocked = logistics::blocked_tiles(self.board, truck, orders)?;
        let riders: Vec<_> = self
            .board
            .units
            .iter()
            .filter(|u| u.carrier_id() == Some(truck.unit_id()))
            .collect();
        let range = combat::rules(UnitKind::FieldGun).indirect_range;
        let mut order = hold(truck, origin);
        if !riders.is_empty() {
            let carries_gun = riders.iter().any(|r| r.kind() == UnitKind::FieldGun);
            let path = route(self.board, truck, goal, &blocked, false)?;
            let mut furthest = origin;
            let mut chosen = None;
            for &tile in &path {
                furthest = tile;
                let can_land = neighbors(tile).any(|p| {
                    if blocked.contains(&p) {
                        return false;
                    }
                    riders.iter().any(|u| {
                        let in_range = if u.kind() == UnitKind::FieldGun {
                            combat::within_indirect_range(p, goal, range)
                        } else {
                            !carries_gun && distance(p, goal) <= 5
                        };
                        in_range && legal_unload(self.board, u, p, Some(truck.unit_id()))
                    })
                });
                if can_land {
                    chosen = Some(tile);
                    break;
                }
            }
            if furthest == origin && chosen.is_none() {
                return Ok(false);
            }
            let end = chosen.unwrap_or(furthest);
            order.path = path
                .iter()
                .copied()
                .take_while(|p| *p != end)
                .chain([end])
                .map(coordinate_input)
                .collect();
            blocked.insert(end);
            let mut unloads = vec![];
            for unit in riders {
                logistics::replace_order(orders, unit, hold(unit, origin))?;
                if chosen.is_none() {
                    continue;
                }
                let Some(exit) = neighbors(end)
                    .filter(|p| {
                        !blocked.contains(p)
                            && legal_unload(self.board, unit, *p, Some(truck.unit_id()))
                    })
                    .min_by_key(|p| {
                        (
                            !combat::within_indirect_range(*p, goal, range),
                            distance(*p, goal),
                            *p,
                        )
                    })
                else {
                    continue;
                };
                blocked.insert(exit);
                unloads.push(UnloadOrderInput::new(unit.unit_id(), exit));
            }
            if !unloads.is_empty() {
                order.unloads = Some(unloads);
            }
        } else {
            let room = (truck.cargo_capacity() as usize)
                .saturating_sub(supplies::occupied_berths(self.board, truck));
            if room == 0 || truck.fuel().is_none_or(|f| f.current < 76) {
                return Ok(false);
            }
            let mut done = false;
            // Rendezvous at a factory while guns are in production, then
            // collect ready guns directly from factory inventory.
            let queued = self
                .board
                .factory_units
                .iter()
                .filter(|q| {
                    q.kind == UnitKind::FieldGun
                        && distance(q.factory, origin) <= 12
                        && !blocked.contains(&q.factory)
                })
                .min_by_key(|q| (distance(origin, q.factory), q.turns_left));
            if let Some(q) = queued {
                let factory = q.factory;
                let path = route(self.board, truck, factory, &blocked, false)?;
                if path.last() == Some(&factory) {
                    let passengers: Vec<_> = self
                        .board
                        .factory_units
                        .iter()
                        .filter(|u| {
                            u.factory == factory
                                && u.turns_left == 0
                                && u.kind == UnitKind::FieldGun
                        })
                        .take(room)
                        .map(|u| u.id.to_string())
                        .collect();
                    if !passengers.is_empty() {
                        let crates = i32::from(
                            passengers.len() < room
                                && self
                                    .board
                                    .factory_crates
                                    .iter()
                                    .any(|c| c.factory == factory && c.count > 0),
                        );
                        order.factory_cargo = Some(FactoryCargoInput { crates, passengers });
                    }
                    done = true;
                } else if path.len() > 1 {
                    done = true;
                }
                order.path = path.into_iter().map(coordinate_input).collect();
            }
            if !done {
                let mut candidates: Vec<_> = self
                    .board
                    .units
                    .iter()
                    .filter(|u| {
                        u.player_number() == self.player
                            && u.kind() == UnitKind::FieldGun
                            && u.supplies().current() >= 60
                            && u.board_position().is_some_and(|p| {
                                distance(origin, p) <= 7
                                    && !combat::within_indirect_range(p, goal, range)
                            })
                    })
                    .filter_map(|u| Some((u, u.board_position()?)))
                    .collect();
                candidates.sort_by_key(|(_, p)| distance(*p, origin));
                for (gun, point) in candidates {
                    blocked.remove(&point);
                    let path = logistics::path_to(
                        self.board,
                        truck,
                        origin,
                        Destination {
                            position: point,
                            range: 0,
                        },
                        &blocked,
                    )?;
                    blocked.insert(point);
                    let Some(path) = path else { continue };
                    let prefix = affordable_path(self.board, truck, &path, false)?;
                    if prefix.len() < 2 {
                        continue;
                    }
                    order.path = prefix.iter().copied().map(coordinate_input).collect();
                    if prefix.last() == Some(&point) {
                        logistics::replace_order(orders, gun, hold(gun, point))?;
                    }
                    done = true;
                    break;
                }
            }
            if !done {
                return Ok(false);
            }
        }
        logistics::replace_order(orders, truck, order)?;
        Ok(true)
    }

    pub(super) fn expeditions(&self, orders: &mut [UnitOrderInput]) -> Result<(), &'static str> {
        for truck in self
            .board
            .units
            .iter()
            .filter(|u| u.player_number() == self.player && u.kind() == UnitKind::Truck)
        {
            let mut candidate = orders.to_vec();
            if self.haul(truck, &mut candidate)?
                && AcceptedTurnPlan::validate(
                    self.board,
                    self.player,
                    candidate.clone(),
                    FactoryOrdersInput::default(),
                )
                .is_ok()
            {
                orders.clone_from_slice(&candidate);
            }
        }
        Ok(())
    }
}
