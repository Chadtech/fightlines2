//! Judge an alternative against the selected parent plan. Only private
//! friendly stock and observable enemies enter these features. Distances
//! approximate travel, while the actual route uses terrain and fuel rules.
use super::operations::{self, Intent, Operation};
use crate::{
    ai::{coordinate_input, distance, industry::Proposals, search::end},
    factory::{self, FactoryProduct, FactoryPurchaseInput},
    game_log::Submission,
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{BuildingKind, ResourceKind, Scenario, UnitId, UnitKind},
    turns::{AcceptedTurnPlan, CoordinateInput},
};
type Assignment = Option<(UnitId, UnitId)>;
pub(super) struct Alternative {
    pub assignment: Assignment,
    pub plan: Submission,
    pub values: [f32; 24],
}
fn tile(p: &CoordinateInput) -> Coordinate {
    Coordinate::new(p.x as u16, p.y as u16)
}
fn fraction(n: i32, d: i32) -> f32 {
    (n as f32 / d.max(1) as f32).clamp(0., 1.)
}
fn front(board: &Scenario, side: PlayerNumber, p: Coordinate) -> i32 {
    board
        .units
        .iter()
        .filter(|u| u.player_number() != side)
        .filter_map(|u| u.board_position())
        .chain(
            board
                .buildings
                .iter()
                .filter(|b| b.owner == Some(side.opponent()) && !b.is_destroyed())
                .map(|b| b.position),
        )
        .map(|q| distance(p, q))
        .min()
        .unwrap_or(48)
}
fn describe(
    board: &Scenario,
    op: Operation,
    prior: Assignment,
) -> Result<Alternative, &'static str> {
    let side = op.plan.player_number;
    let mut x = [0.; 24];
    x[match op.intent() {
        Intent::Supply => 0,
        Intent::Fuel => 1,
        Intent::Transport => 2,
    }] = 1.;
    let pair = Some((op.truck, op.target));
    x[4] = f32::from(prior == pair);
    let deploy = op
        .plan
        .factory_orders
        .deployments
        .iter()
        .find(|d| d.unit_id == op.truck.to_string());
    let route = op
        .plan
        .orders
        .iter()
        .find(|o| o.unit_id == op.truck.to_string());
    let endpoint = route
        .and_then(end)
        .or_else(|| {
            deploy.map(|d| {
                d.path
                    .as_ref()
                    .and_then(|p| p.last())
                    .map_or_else(|| tile(&d.destination), tile)
            })
        })
        .ok_or("missing truck route")?;
    let own = |id| {
        board
            .units
            .iter()
            .find(|u| u.player_number() == side && u.unit_id() == id)
    };
    let reserve = |id| {
        board
            .factory_units
            .iter()
            .find(|u| u.id == id && u.belongs_to(&board.buildings, side))
    };
    let mut destination = reserve(op.target).map(|u| u.factory);
    let mut kind = reserve(op.target).map(|u| u.kind);
    if let Some(target) = own(op.target) {
        kind = Some(target.kind());
        destination = target.board_position().or_else(|| {
            target
                .carrier_id()
                .and_then(own)
                .and_then(|u| u.board_position())
        });
        x[8] = fraction(target.supplies().current(), target.supplies().maximum());
        x[9] = target.fuel().map_or(1., |f| fraction(f.current, f.maximum));
        x[10] = fraction(target.hit_points().current(), 16);
        x[11] = f32::from(target.carrier_id() == Some(op.truck));
    }
    match kind {
        Some(UnitKind::FieldGun) => x[5] = 1.,
        Some(UnitKind::Tank) => x[6] = 1.,
        Some(UnitKind::Infantry) => x[7] = 1.,
        _ => {}
    }
    if let Some(truck) = own(op.truck) {
        x[12] = truck.fuel().map_or(0., |f| fraction(f.current, f.maximum));
        for stock in &truck.supply_cargo {
            let i = if stock.kind == ResourceKind::Supply {
                13
            } else {
                14
            };
            x[i] += fraction(stock.current, stock.maximum) / 2.;
        }
        if let Some(origin) = truck.board_position() {
            x[15] = fraction(distance(origin, endpoint), 12);
            if let Some(p) = destination {
                x[16] = fraction(distance(origin, p), 32);
            }
            if let Some(order) = route {
                let path = order.path.iter().map(tile).collect::<Vec<_>>();
                let cost =
                    truck.fuel_movement_cost(&board.map, &path, board.passenger_count(op.truck));
                x[23] = fraction(cost, truck.fuel().map_or(0, |f| f.current));
            }
        }
    }
    if let Some(p) = destination {
        x[17] = fraction(distance(endpoint, p), 32);
    }
    x[18] = fraction(front(board, side, endpoint), 32);
    x[19] = f32::from(
        board
            .units
            .iter()
            .filter(|u| u.player_number() != side)
            .any(|u| {
                u.board_position()
                    .is_some_and(|p| distance(p, endpoint) <= 3)
            }),
    );
    x[20] = f32::from(deploy.is_some());
    x[21] = f32::from(
        route.is_some_and(|o| o.unloads.is_some() || o.crate_unloads.is_some())
            || deploy.is_some_and(|d| d.unloads.is_some()),
    );
    x[22] = f32::from(
        route.is_some_and(|o| {
            o.factory_cargo.is_some()
                || o.load_crates.is_some()
                || o.refinery_fuel.is_some()
                || o.pickup_ground_freight.is_some()
        }) || deploy.is_some_and(|d| d.preload.is_some()),
    );
    Ok(Alternative {
        plan: op.plan,
        values: x,
        assignment: pair,
    })
}

fn production(board: &Scenario, base: &Submission, out: &mut Vec<Alternative>) {
    use FactoryProduct::{FieldGun, SupplyCrate, Truck};
    let side = base.player_number;
    let cash = board.purse(side).dollars();
    if cash < Truck.cost() {
        return;
    }
    let mut factories = board
        .buildings
        .iter()
        .filter(|b| b.owner == Some(side) && b.kind == BuildingKind::Factory && !b.is_destroyed())
        .map(|b| (front(board, side, b.position), b.position))
        .collect::<Vec<_>>();
    factories.sort();
    for (range, p) in factories.into_iter().take(3) {
        let available = board
            .buildings
            .iter()
            .filter(|b| {
                b.owner == Some(side)
                    && b.kind == BuildingKind::Refinery
                    && !b.is_destroyed()
                    && factory::refinery_in_range(p, b.position)
            })
            .map(|b| b.stock.current)
            .sum::<i32>();
        let nearby = |k| {
            board
                .units
                .iter()
                .filter(|u| {
                    u.player_number() == side
                        && u.kind() == k
                        && u.board_position().is_some_and(|q| distance(p, q) <= 6)
                })
                .count()
                + board
                    .factory_units
                    .iter()
                    .filter(|u| u.factory == p && u.kind == k)
                    .count()
        };
        let guns = nearby(UnitKind::FieldGun);
        let trucks = nearby(UnitKind::Truck);
        let products = if available > 0 && trucks <= guns {
            if guns > trucks || cash < Truck.cost() + FieldGun.cost() + SupplyCrate.cost() {
                vec![Truck, SupplyCrate]
            } else {
                vec![Truck, FieldGun, SupplyCrate]
            }
        } else {
            vec![FieldGun, SupplyCrate]
        };
        let cost = products.iter().map(|k| k.cost()).sum::<i32>();
        if cost > cash {
            continue;
        }
        let mut plan = base.clone();
        let mut x = [0.; 24];
        x[3] = 1.;
        x[5] = f32::from(products.contains(&FieldGun));
        x[6] = f32::from(products.contains(&Truck));
        x[8] = fraction(guns as i32, 4);
        x[9] = fraction(trucks as i32, 4);
        x[12] = fraction(available, 512);
        x[18] = fraction(range, 32);
        x[19] = f32::from(range <= 3);
        x[23] = fraction(cost, cash);
        let purchases = &mut plan.factory_orders.purchases;
        // Keep other factories' purchases where affordable. Never invalidate
        // existing deployments or borrow from the next turn's income.
        let mut left = cash - cost;
        purchases.retain(|q| {
            if tile(&q.factory) == p || q.product.cost() > left {
                return false;
            }
            left -= q.product.cost();
            true
        });
        purchases.extend(products.into_iter().map(|product| FactoryPurchaseInput {
            product,
            factory: coordinate_input(p),
        }));
        if AcceptedTurnPlan::validate(
            board,
            side,
            plan.orders.clone(),
            plan.factory_orders.clone(),
        )
        .is_ok()
        {
            out.push(Alternative {
                plan,
                assignment: None,
                values: x,
            });
        }
    }
}

pub(super) fn alternatives(
    board: &Scenario,
    base: &Submission,
    proposals: &mut Proposals<'_>,
    prior: Assignment,
) -> Result<Vec<Alternative>, &'static str> {
    let mut out = operations::generate(board, base, proposals, prior)?
        .into_iter()
        .map(|op| describe(board, op, prior))
        .collect::<Result<Vec<_>, _>>()?;
    production(board, base, &mut out);
    Ok(out)
}
