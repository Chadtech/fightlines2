//! Spend the shared cash budget and find local fuel for new vehicles.
use super::{
    DeploymentPriority, FactoryChoice, Planner, coordinate, destination, has_refueling_exit,
    in_fuel_range,
};
use crate::{
    ai::{
        coordinate_input, distance,
        logistics::{self, Destination},
        neighbors, route,
    },
    factory::{
        self, FactoryDeploymentInput, FactoryOrdersInput, FactoryProduct, FactoryPurchaseInput,
    },
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{BuildingKind, Direction, Fuel, Scenario, Unit, UnitKind},
    turns::{AcceptedTurnPlan, UnitOrderInput},
};
use std::collections::{BTreeMap, BTreeSet};

/// Forecast cash when new units will be ready. Include existing orders
/// and new choices so factories share one budget and one force target.
struct Forecast {
    count: BTreeMap<UnitKind, i32>,
    money: i32,
    income: i32,
    fuel_sources: Vec<Destination>,
}

impl Forecast {
    fn new(board: &Scenario, player: PlayerNumber) -> Self {
        let mut count = BTreeMap::new();
        let fielded = board
            .units
            .iter()
            .filter(|unit| unit.player_number() == player)
            .map(Unit::kind);
        for kind in fielded.chain(board.factory_units.iter().map(|u| u.kind)) {
            *count.entry(kind).or_insert(0_i32) += 1;
        }

        let income = board.cash_income(player).map_or(0, |v| v.dollars());
        let money = board.purse(player).dollars();
        Self {
            count,
            money,
            income,
            fuel_sources: logistics::stationary_fuel_sources(board, player),
        }
    }

    fn size(&self, kind: UnitKind) -> i32 {
        self.count.get(&kind).copied().unwrap_or_default()
    }

    fn next_unit(
        &mut self,
        planner: &mut Planner<'_>,
        factory: Coordinate,
    ) -> Option<FactoryProduct> {
        let guns = self.size(UnitKind::FieldGun);
        let troops = self.size(UnitKind::Infantry);
        let tanks = self.size(UnitKind::Tank);
        let trucks = self.size(UnitKind::Truck);
        let defenders = troops + guns + tanks;
        let urgent = planner.board.units.iter().any(|u| {
            u.player_number() != planner.player
                && u.board_position()
                    .is_some_and(|p| distance(p, factory) <= 4)
        });
        let mut best = None;
        for candidate in [
            FactoryProduct::Infantry,
            FactoryProduct::FieldGun,
            FactoryProduct::Tank,
            FactoryProduct::Truck,
        ] {
            let Some(kind) = candidate.unit_kind() else {
                continue;
            };
            if kind.uses_fuel()
                && !has_refueling_exit(
                    planner.board,
                    planner.player,
                    &self.fuel_sources,
                    factory,
                    kind,
                )
            {
                continue;
            }
            let mut score = match kind {
                UnitKind::Infantry => {
                    planner.policy.infantry + if troops < 2 { 95 } else { 0 } - troops * 15
                }
                UnitKind::FieldGun => {
                    if guns == 0 {
                        315
                    } else {
                        179 - 48 * guns
                    }
                }
                UnitKind::Tank => planner.policy.armor + 15 - 64 * tanks,
                UnitKind::Truck => {
                    if defenders >= 2 {
                        if trucks == 0 && guns > 0 {
                            230
                        } else {
                            147 - 62 * trucks
                        }
                    } else {
                        -100
                    }
                }
            };
            if let Some(wave) = planner.assault_wave() {
                // Switch force composition when repeated assaults fail.
                match kind {
                    UnitKind::FieldGun if guns < 3 => score += 85,
                    UnitKind::Truck if guns > trucks && trucks < 2 => score += 80,
                    UnitKind::Tank if tanks == 0 && wave % 2 == 1 => score += 90,
                    UnitKind::Infantry if wave % 2 == 0 => score += 30,
                    _ => {}
                }
            }
            if defenders == 0 && candidate == FactoryProduct::Infantry {
                score += 300;
            }
            if urgent && kind == UnitKind::Infantry && troops < 5 {
                score += 110;
            }
            if candidate.cost() > self.money
                && (urgent
                    || defenders == 0
                    || candidate.cost() > self.money.saturating_add(2 * self.income))
            {
                continue;
            }
            score += planner.jitter(13);
            if best.is_none_or(|(rating, _)| score > rating) {
                best = Some((score, candidate));
            }
        }

        // This policy may choose to save for a better unit next turn.
        let (_, product) = best?;
        if product.cost() > self.money {
            return None;
        }
        let kind = product.unit_kind()?;
        *self.count.entry(kind).or_default() += 1;
        self.money -= product.cost();
        Some(product)
    }
}

impl Planner<'_> {
    fn advancing_deployment(
        &self,
        recruit: &Unit,
        target: Option<Coordinate>,
        reserved: &BTreeSet<Coordinate>,
        fuel_sources: &[Destination],
    ) -> Result<Option<FactoryDeploymentInput>, &'static str> {
        if recruit.kind() != UnitKind::Infantry && recruit.kind() != UnitKind::Tank {
            return Ok(None);
        }
        let Some(goal) = target else {
            return Ok(None);
        };
        let mut path = route(self.board, recruit, goal, reserved, true)?;
        if recruit.kind() == UnitKind::Tank {
            while path.len() > 1
                && !logistics::can_refuel_after(self.board, recruit, &path, fuel_sources)?
            {
                path.pop();
            }
        }
        let Some(&[from, to]) = path.last_chunk::<2>() else {
            return Ok(None);
        };
        let Some(direction) = Direction::between(from, to) else {
            return Ok(None);
        };
        let exit = recruit
            .board_position()
            .ok_or("the AI recruit has no deployment square.")?;
        Ok(Some(FactoryDeploymentInput {
            path: Some(path.into_iter().map(coordinate_input).collect()),
            attack_direction: Some(direction),
            ..FactoryDeploymentInput::stationary(recruit.unit_id(), coordinate_input(exit))
        }))
    }

    pub(super) fn deploy(
        &mut self,
        orders: &[UnitOrderInput],
        result: &mut FactoryOrdersInput,
    ) -> Result<(), &'static str> {
        let mut reserved: BTreeSet<_> = self
            .board
            .units
            .iter()
            .filter_map(Unit::board_position)
            .chain(orders.iter().filter_map(destination))
            .collect();
        let fuel_sources = logistics::stationary_fuel_sources(self.board, self.player);
        for unit in self.board.factory_units.iter().filter(|u| {
            u.turns_left == 0
                && !orders
                    .iter()
                    .filter_map(|o| o.factory_cargo.as_ref())
                    .any(|cargo| cargo.passengers.contains(&u.id.to_string()))
        }) {
            let target = self.enemy_factory(unit.factory);
            let fuel = if unit.kind.uses_fuel() {
                factory::deployment_fuel(self.board, self.player, orders, result, unit)?
            } else {
                0
            };
            // Below half a tank, wait where ordinary replenishment can
            // reach the vehicle. The factory only supplies opening stock.
            let needs_local_fuel =
                Fuel::for_kind(unit.kind).is_some_and(|tank| fuel < tank.maximum / 2);
            let mut exits = neighbors(unit.factory)
                .chain(std::iter::once(unit.factory))
                .filter(|p| !reserved.contains(p) && factory::passable(self.board, unit.kind, *p))
                .filter(|p| !needs_local_fuel || in_fuel_range(&fuel_sources, *p))
                .collect::<Vec<_>>();
            exits.sort_by_cached_key(|p| {
                let range = target.map_or(0, |t| distance(*p, t));
                let logistics = if unit.kind == UnitKind::Truck && *p == unit.factory {
                    -25
                } else {
                    0
                };
                let threat = self
                    .board
                    .units
                    .iter()
                    .filter(|u| u.player_number() != self.player)
                    .filter_map(Unit::board_position)
                    .filter(|t| distance(*t, *p) <= 2)
                    .count() as i32;
                range * 10 + logistics + threat * 15 + self.jitter(4)
            });
            'exits: for p in exits {
                let advance = if needs_local_fuel {
                    None
                } else {
                    let recruit = unit.deployed_unit(self.player, p, fuel);
                    self.advancing_deployment(&recruit, target, &reserved, &fuel_sources)?
                };
                let stationary = FactoryDeploymentInput::stationary(unit.id, coordinate_input(p));
                // If moving conflicts with another order, try the same exit
                // without movement before trying the next exit.
                for deployment in advance.into_iter().chain([stationary]) {
                    let end = deployment
                        .path
                        .as_ref()
                        .and_then(|path| path.last())
                        .map(coordinate);
                    result.deployments.push(deployment);
                    if AcceptedTurnPlan::validate(
                        self.board,
                        self.player,
                        orders.to_vec(),
                        result.clone(),
                    )
                    .is_ok()
                    {
                        reserved.insert(p);
                        reserved.extend(end);
                        break 'exits;
                    }
                    result.deployments.pop();
                }
            }
        }
        Ok(())
    }

    fn open_slots(&self) -> BTreeMap<Coordinate, i32> {
        let mut slots: BTreeMap<_, _> = self
            .board
            .buildings
            .iter()
            .filter(|b| {
                b.owner == Some(self.player) && b.kind == BuildingKind::Factory && !b.is_destroyed()
            })
            .map(|b| (b.position, factory::PRODUCTION_SLOTS))
            .collect();
        for queued in self.board.factory_units.iter().filter(|u| u.turns_left > 0) {
            if let Some(room) = slots.get_mut(&queued.factory) {
                *room -= 1;
            }
        }

        slots
    }

    pub(super) fn buy(&mut self, result: &mut FactoryOrdersInput) {
        let mut forecast = Forecast::new(self.board, self.player);
        let mut slots = self.open_slots();
        let enemies: Vec<_> = self
            .board
            .units
            .iter()
            .filter(|u| u.player_number() != self.player)
            .collect();
        let max_force = if self.assault_wave().is_some() {
            12
        } else if self.policy.aggression >= 112 {
            10
        } else {
            9
        };
        let extra = if forecast.income >= FactoryProduct::FieldGun.cost() {
            2
        } else {
            0
        };
        while forecast.count.values().sum::<i32>() < max_force + extra {
            let Some((&factory, room)) = slots
                .iter_mut()
                .filter(|(_, room)| **room > 0)
                .min_by_key(|(p, room)| {
                    let siege = enemies
                        .iter()
                        .filter_map(|u| u.board_position())
                        .filter(|q| distance(**p, *q) <= 4)
                        .count() as i32;
                    let reach = self.enemy_factory(**p).map_or(0, |t| distance(**p, t));
                    let load = 10 * (factory::PRODUCTION_SLOTS - **room);
                    reach + load - 6 * siege
                })
            else {
                break;
            };

            let Some(product) = forecast.next_unit(self, factory) else {
                break;
            };
            *room -= 1;
            result.purchases.push(FactoryPurchaseInput {
                factory: coordinate_input(factory),
                product,
            });
        }
        if forecast.size(UnitKind::Truck) == 0 {
            return;
        }
        for p in slots.keys().copied() {
            let has_crates = self
                .board
                .factory_crates
                .iter()
                .any(|s| s.factory == p && (s.count > 0 || !s.turns_left.is_empty()));
            let price = FactoryProduct::SupplyCrate.cost();
            if !has_crates
                && forecast.money >= price + 512 * self.policy.reserve / 100
                && (forecast.money >= 4608
                    || self
                        .board
                        .factory_units
                        .iter()
                        .any(|u| u.kind == UnitKind::FieldGun))
            {
                result.purchases.push(FactoryPurchaseInput {
                    factory: coordinate_input(p),
                    product: FactoryProduct::SupplyCrate,
                });
                forecast.money -= price;
            }
        }
    }
}

impl super::Proposals<'_> {
    /// Score opening deployments with the final movement orders.
    /// Newly purchased units still need to finish production.
    pub(in crate::ai) fn deployments(
        &mut self,
        orders: &[UnitOrderInput],
    ) -> Result<Vec<FactoryChoice>, &'static str> {
        let planner = &mut self.0;
        let mut deploy = FactoryOrdersInput::default();
        planner.deploy(orders, &mut deploy)?;
        planner.drop_supplies(orders, &mut deploy);
        let mut plans = Vec::new();
        if !deploy.is_empty() {
            plans.push((DeploymentPriority::Wave, deploy.clone()));
            let mut guard = deploy.clone();
            for deployment in &mut guard.deployments {
                deployment.path = None;
                deployment.attack_direction = None;
                let exit = coordinate(&deployment.destination);
                let shooter = planner.board.factory_units.iter().any(|u| {
                    u.id.to_string() == deployment.unit_id
                        && matches!(u.kind, UnitKind::Infantry | UnitKind::Tank)
                });
                if shooter
                    && let Some(direction) = planner
                        .board
                        .units
                        .iter()
                        .filter(|u| u.player_number() != planner.player)
                        .filter_map(Unit::board_position)
                        .find_map(|p| Direction::between(exit, p))
                {
                    deployment.attack_direction = Some(direction);
                    deployment.path = Some(vec![deployment.destination.clone()]);
                }
            }
            // A large reserve need not choose between waiting and sending
            // everyone out. Compare a single sortie and a stationary guard.
            let mut singles = Vec::new();
            let combatant = |deployment: &FactoryDeploymentInput| {
                planner
                    .board
                    .factory_units
                    .iter()
                    .any(|u| u.id.to_string() == deployment.unit_id && u.kind.is_combat())
            };
            for (priority, wave) in [
                (DeploymentPriority::Single, &deploy),
                (DeploymentPriority::Other, &guard),
            ] {
                if let Some(unit) = wave.deployments.iter().max_by_key(|d| {
                    let ready = d.attack_direction.is_some();
                    let distance = d.path.as_ref().map_or(0, Vec::len);
                    (combatant(d), ready, distance)
                }) {
                    singles.push((
                        priority,
                        FactoryOrdersInput {
                            deployments: vec![unit.clone()],
                            ..FactoryOrdersInput::default()
                        },
                    ));
                }
            }
            plans.push((DeploymentPriority::Other, guard));
            plans.extend(singles);
        }
        planner.dispatch(orders, &mut plans)?;
        Ok(plans)
    }

    pub(in crate::ai) fn purchases(
        &mut self,
        deployed: &FactoryOrdersInput,
    ) -> Vec<FactoryOrdersInput> {
        let planner = &mut self.0;
        let mut plans = Vec::new();
        let mut combined = deployed.clone();
        planner.buy(&mut combined);
        if !combined.purchases.is_empty() {
            plans.push(combined);
        }
        let openings = planner.open_slots();
        let money = planner.board.purse(planner.player).dollars();
        // Crates use no unit slots. A full factory can still replenish stock.
        if money >= FactoryProduct::SupplyCrate.cost()
            && let Some(&factory) = openings.keys().find(|&&p| {
                let needs_stock = !planner
                    .board
                    .factory_crates
                    .iter()
                    .any(|s| s.factory == p && (s.count > 0 || !s.turns_left.is_empty()));
                needs_stock
                    && (planner
                        .board
                        .factory_units
                        .iter()
                        .any(|u| u.factory == p && u.kind == UnitKind::Truck)
                        || planner.board.units.iter().any(|u| {
                            u.player_number() == planner.player
                                && u.kind() == UnitKind::Truck
                                && u.board_position().is_some_and(|q| distance(p, q) <= 4)
                        }))
            })
        {
            let mut supply = deployed.clone();
            supply.purchases.push(FactoryPurchaseInput {
                factory: coordinate_input(factory),
                product: FactoryProduct::SupplyCrate,
            });
            plans.push(supply);
        }
        let mut factories: Vec<_> = openings.into_iter().filter(|(_, room)| *room > 0).collect();
        factories.sort_by_key(|(factory, _)| {
            planner
                .board
                .units
                .iter()
                .filter(|u| u.player_number() != planner.player)
                .filter_map(Unit::board_position)
                .map(|p| distance(*factory, p))
                .min()
        });
        let Some(&(factory, room)) = factories.first() else {
            return plans;
        };
        // At the checkpoint's usual field strength, continue to offer
        // replacements but avoid opening another four-unit wave every turn.
        let strength = planner
            .board
            .units
            .iter()
            .filter(|u| u.player_number() == planner.player)
            .count()
            + planner.board.factory_units.len();
        let reinforcements = if strength >= 12 {
            1
        } else {
            room.min(12 - strength as i32)
        };
        let sources = logistics::stationary_fuel_sources(planner.board, planner.player);
        for (product, quantity) in [
            (FactoryProduct::Infantry, 1),
            (FactoryProduct::FieldGun, 1),
            (FactoryProduct::Tank, 1),
            (FactoryProduct::Truck, 1),
            (FactoryProduct::Infantry, reinforcements),
        ] {
            if money < product.cost()
                || product.unit_kind().is_some_and(|kind| {
                    kind.uses_fuel()
                        && !has_refueling_exit(
                            planner.board,
                            planner.player,
                            &sources,
                            factory,
                            kind,
                        )
                })
            {
                continue;
            }
            let mut variant = deployed.clone();
            for _ in 0..quantity.min(money / product.cost()) {
                variant.purchases.push(FactoryPurchaseInput {
                    factory: coordinate_input(factory),
                    product,
                });
            }
            plans.push(variant);
        }
        plans
    }
}
