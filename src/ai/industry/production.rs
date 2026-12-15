//! Spend the shared cash and fuel budget across all friendly factories.
use super::{IndustryCheckpoint, Planner, coordinate, destination};
use crate::{
    ai::{coordinate_input, distance, neighbors, route},
    factory::{
        self, FactoryDeploymentInput, FactoryOrdersInput, FactoryProduct, FactoryPurchaseInput,
        FactoryUnit,
    },
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{BuildingKind, Direction, Scenario, Unit, UnitKind},
    turns::{AcceptedTurnPlan, UnitOrderInput},
};
use std::collections::{BTreeMap, BTreeSet};

/// Forecast cash and fuel when new units will be ready. Include existing orders
/// and new choices so factories share one budget and one force target.
struct Forecast {
    count: BTreeMap<UnitKind, i32>,
    money: i32,
    income: i32,
    fuel: i32,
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
        let queued_fuel: i32 = board
            .factory_units
            .iter()
            .map(|u| u.kind.starting_fuel())
            .sum();
        let fuel = board
            .fuel_reserve(player)
            .unwrap_or_default()
            .saturating_add(2 * board.refinery_income(player).unwrap_or_default())
            - queued_fuel;
        Self {
            count,
            money,
            income,
            fuel,
        }
    }

    fn size(&self, kind: UnitKind) -> i32 {
        self.count.get(&kind).copied().unwrap_or_default()
    }

    fn next_unit(&mut self, planner: &mut Planner<'_>) -> Option<FactoryProduct> {
        let guns = self.size(UnitKind::FieldGun);
        let troops = self.size(UnitKind::Infantry);
        let tanks = self.size(UnitKind::Tank);
        let trucks = self.size(UnitKind::Truck);
        let defenders = troops + guns + tanks;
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
            let required = kind.starting_fuel();
            if required > 0
                && (self.fuel < required
                    || (self.fuel < required * planner.policy.reserve / 100 && defenders > 1))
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
            if planner.policy.profile.checkpoint == IndustryCheckpoint::Checkpoint05h {
                if candidate.cost() <= self.income * 2 {
                    score += 23;
                }
                if required > 0 && self.fuel < 2 * required {
                    score -= 36;
                }
                if guns < 2 && kind == UnitKind::FieldGun {
                    score += 25;
                }
            } else if let Some(wave) = planner.assault_wave() {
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
            if candidate.cost() > self.money
                && (defenders == 0 || candidate.cost() > self.money.saturating_add(2 * self.income))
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
        self.fuel -= kind.starting_fuel();
        Some(product)
    }
}

impl Planner<'_> {
    fn advancing_deployment(
        &self,
        unit: &FactoryUnit,
        exit: Coordinate,
        target: Option<Coordinate>,
        reserved: &BTreeSet<Coordinate>,
    ) -> Result<Option<FactoryDeploymentInput>, &'static str> {
        if self.policy.profile.checkpoint == IndustryCheckpoint::Checkpoint05h
            || (unit.kind != UnitKind::Infantry && unit.kind != UnitKind::Tank)
        {
            return Ok(None);
        }
        let Some(goal) = target else {
            return Ok(None);
        };
        let recruit = Unit::starting(unit.id, self.player, unit.kind, exit, None);
        let path = route(self.board, &recruit, goal, reserved, true)?;
        let Some(&[from, to]) = path.last_chunk::<2>() else {
            return Ok(None);
        };
        let Some(direction) = Direction::between(from, to) else {
            return Ok(None);
        };
        Ok(Some(FactoryDeploymentInput {
            unit_id: unit.id.to_string(),
            destination: coordinate_input(exit),
            path: Some(path.into_iter().map(coordinate_input).collect()),
            attack_direction: Some(direction),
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
        let drums: i32 = orders.iter().filter_map(|o| o.refinery_fuel).sum();
        let mut reserve = self.board.fuel_reserve(self.player).map(|v| v - drums);
        for unit in self.board.factory_units.iter().filter(|u| {
            u.turns_left == 0
                && !orders
                    .iter()
                    .filter_map(|o| o.factory_cargo.as_ref())
                    .any(|cargo| cargo.passengers.contains(&u.id.to_string()))
        }) {
            let fuel = unit.kind.starting_fuel();
            if reserve.is_some_and(|v| v < fuel) {
                continue;
            }
            let target = self.enemy_factory(unit.factory);
            let mut exits = neighbors(unit.factory)
                .chain(std::iter::once(unit.factory))
                .filter(|p| !reserved.contains(p) && factory::passable(self.board, unit.kind, *p))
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
                let advance = self.advancing_deployment(unit, p, target, &reserved)?;
                let stationary = FactoryDeploymentInput {
                    unit_id: unit.id.to_string(),
                    destination: coordinate_input(p),
                    path: None,
                    attack_direction: None,
                };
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
                        if let Some(balance) = &mut reserve {
                            *balance -= fuel;
                        }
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
        while forecast.count.values().sum::<i32>() < max_force {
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

            let Some(product) = forecast.next_unit(self) else {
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
