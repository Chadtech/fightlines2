//! Freight and refueling plans on the already projected board.
//! Ordinary settlement performs transfers from trucks and ground freight.
use super::{affordable_path, coordinate_input, distance, hold, transport};
use crate::{
    map::Coordinate,
    movement,
    player_number::PlayerNumber,
    scenario::{ResourceKind, Scenario, Unit, UnitId, UnitKind},
    supplies,
    turns::UnitOrderInput,
};
use std::collections::{BTreeMap, BTreeSet};

mod freight;

#[derive(Clone, Copy)]
pub(super) struct Destination {
    pub(super) position: Coordinate,
    // Loading requires the exact tile; replenishment includes cardinal neighbors.
    pub(super) range: i32,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum TruckMission {
    Deliver {
        resource: ResourceKind,
        recipient: UnitId,
    },
    Transport(UnitId),
    SelfResupply,
}

pub(super) struct TruckPlan {
    pub(super) mission: TruckMission,
    pub(super) score: i32,
    pub(super) order: UnitOrderInput,
    pub(super) dependent_orders: Vec<UnitOrderInput>,
}

pub(super) fn support(
    scenario: &Scenario,
    player: PlayerNumber,
    orders: &mut [UnitOrderInput],
) -> Result<(), &'static str> {
    support_with_freight(scenario, player, orders, false, None)
}

pub(super) fn support_with_freight(
    scenario: &Scenario,
    player: PlayerNumber,
    orders: &mut [UnitOrderInput],
    unload_freight: bool,
    resupplying_infantry: Option<UnitId>,
) -> Result<(), &'static str> {
    let mut assigned = Vec::new();
    for truck in scenario.units.iter().filter(|unit| {
        unit.player_number() == player
            && unit.kind() == UnitKind::Truck
            && unit.board_position().is_some()
    }) {
        let mut plans = Vec::new();
        if scenario.passenger_count(truck.unit_id()) > 0 {
            plans.push(transport::deployment(scenario, truck, orders)?);
        } else {
            plans.extend(freight_plans(scenario, truck, orders, &assigned)?);
            plans.extend(transport::pickups(scenario, truck, orders, &assigned)?);
        }
        if let Some(plan) = provisions_plan(scenario, truck, orders)? {
            if truck.supplies().current() * 4 <= truck.supplies().maximum() {
                plans.clear();
            }
            plans.push(plan);
        }
        // A last-chance move cannot wait on a truck or change rendezvous.
        let best = plans
            .into_iter()
            .filter(|plan| {
                resupplying_infantry.is_none_or(|infantry| {
                    plan.dependent_orders
                        .iter()
                        .all(|order| UnitId::parse(&order.unit_id) != Some(infantry))
                })
            })
            .max_by_key(|plan| plan.score);
        match best {
            Some(plan) => {
                replace_order(orders, truck, plan.order)?;
                // Fuel safety can redirect the carrier. Never retain passenger
                // orders or exits that depended on the abandoned route.
                if !protect_reserve(scenario, truck, orders)? {
                    assigned.push(plan.mission);
                    for passenger_order in plan.dependent_orders {
                        let passenger = scenario
                            .units
                            .iter()
                            .find(|unit| unit.id() == passenger_order.unit_id)
                            .ok_or("the AI transport passenger is missing.")?;
                        assigned.push(TruckMission::Transport(passenger.unit_id()));
                        replace_order(orders, passenger, passenger_order)?;
                    }
                }
            }
            None => {
                replace_order(
                    orders,
                    truck,
                    hold(
                        truck,
                        truck
                            .board_position()
                            .ok_or("the AI truck is not on the map.")?,
                    ),
                )?;
            }
        }
    }
    // Carriers are finalized before their destinations become tank refill sources.
    for vehicle in scenario.units.iter().filter(|unit| {
        unit.player_number() == player
            && unit.kind() == UnitKind::Tank
            && unit.board_position().is_some()
    }) {
        protect_reserve(scenario, vehicle, orders)?;
    }
    if unload_freight {
        freight::plan_unloads(scenario, player, orders)?;
    }
    Ok(())
}

pub(super) fn planned_destination(
    orders: &[UnitOrderInput],
    unit: &Unit,
) -> Result<Coordinate, &'static str> {
    let end = orders
        .iter()
        .find(|order| order.unit_id == unit.id())
        .and_then(|order| order.path.last())
        .ok_or("the AI unit has no destination.")?;
    Ok(Coordinate::new(end.x as u16, end.y as u16))
}

pub(super) fn replace_order(
    orders: &mut [UnitOrderInput],
    unit: &Unit,
    replacement: UnitOrderInput,
) -> Result<(), &'static str> {
    let order = orders
        .iter_mut()
        .find(|order| order.unit_id == unit.id())
        .ok_or("the AI unit has no order.")?;
    *order = replacement;
    Ok(())
}

pub(super) fn blocked_tiles(
    scenario: &Scenario,
    unit: &Unit,
    orders: &[UnitOrderInput],
) -> Result<BTreeSet<Coordinate>, &'static str> {
    let mut blocked: BTreeSet<_> = scenario
        .units
        .iter()
        .filter(|other| other.unit_id() != unit.unit_id())
        .filter_map(Unit::board_position)
        .collect();
    for other in scenario.units.iter().filter(|other| {
        other.player_number() == unit.player_number() && other.unit_id() != unit.unit_id()
    }) {
        blocked.insert(planned_destination(orders, other)?);
    }
    // Passenger holds still name the carrier's old position. Reserve explicit
    // unload exits too, including guns that cannot issue a dismount order.
    for order in orders.iter().filter(|order| order.unit_id != unit.id()) {
        for unload in order.unloads.iter().flatten() {
            blocked.insert(unload.destination_coordinate()?);
        }
    }
    Ok(blocked)
}

/// Cheapest fuel route accounts for road entry savings, not terrain half-points.
/// Terrain still determines passability and the affordable per-turn prefix.
pub(super) fn path_to(
    scenario: &Scenario,
    unit: &Unit,
    origin: Coordinate,
    destination: Destination,
    blocked: &BTreeSet<Coordinate>,
) -> Result<Option<Vec<Coordinate>>, &'static str> {
    let rule = movement::rules()
        .into_iter()
        .find(|rule| rule.kind == unit.kind())
        .ok_or("the AI unit has no movement rule.")?;
    let passengers = scenario.passenger_count(unit.unit_id());
    let mut parents = BTreeMap::from([(origin, origin)]);
    let mut costs = BTreeMap::from([(origin, 0)]);
    let mut sequence = 0;
    let mut pending = BTreeSet::from([(0, sequence, origin)]);
    while let Some((cost, _, position)) = pending.pop_first() {
        if costs.get(&position) != Some(&cost) {
            continue;
        }
        if distance(position, destination.position) <= destination.range {
            let mut path = vec![position];
            let mut cursor = position;
            while cursor != origin {
                cursor = *parents
                    .get(&cursor)
                    .ok_or("the AI fuel route is incomplete.")?;
                path.push(cursor);
            }
            path.reverse();
            return Ok(Some(path));
        }
        for (x, y) in [
            (position.x() - 1, position.y()),
            (position.x() + 1, position.y()),
            (position.x(), position.y() - 1),
            (position.x(), position.y() + 1),
        ] {
            if x < 0 || y < 0 {
                continue;
            }
            let next = Coordinate::new(x as u16, y as u16);
            if blocked.contains(&next) {
                continue;
            }
            let passable = scenario.map.tile_at(next).is_some_and(|terrain| {
                rule.terrain_costs
                    .iter()
                    .any(|entry| entry.terrain == terrain && entry.cost > 0)
            });
            if passable {
                let fuel_cost =
                    unit.fuel_movement_cost(&scenario.map, &[position, next], passengers);
                let next_cost = cost + fuel_cost.max(1);
                if costs.get(&next).is_none_or(|known| next_cost < *known) {
                    costs.insert(next, next_cost);
                    parents.insert(next, position);
                    sequence += 1;
                    pending.insert((next_cost, sequence, next));
                }
            }
        }
    }
    Ok(None)
}

fn pickup_targets(scenario: &Scenario, kind: ResourceKind) -> Vec<Destination> {
    scenario
        .buildings
        .iter()
        .filter(|depot| {
            !depot.is_destroyed()
                && depot.kind.resource_kind() == Some(kind)
                && (!depot.stock_visible || depot.stock.current > 0)
        })
        .map(|depot| Destination {
            position: depot.position,
            range: 0,
        })
        .chain(
            scenario
                .supply_crates
                .iter()
                .filter(|cargo| cargo.stock.kind == kind && cargo.stock.current > 0)
                .map(|cargo| Destination {
                    position: cargo.position,
                    range: 0,
                }),
        )
        .collect()
}

fn refinery_targets(
    scenario: &Scenario,
    player: PlayerNumber,
) -> impl Iterator<Item = Destination> {
    scenario.buildings.iter().filter_map(move |building| {
        supplies::refinery_fuel_available(building, player)
            .filter(|stock| *stock > 0)
            .map(|_| Destination {
                position: building.position,
                range: 0,
            })
    })
}

fn depot_stock(
    scenario: &Scenario,
    destination: Coordinate,
    resource: ResourceKind,
) -> Option<i32> {
    let depot = scenario.buildings.iter().find(|building| {
        building.position == destination
            && !building.is_destroyed()
            && building.kind.resource_kind() == Some(resource)
    })?;
    let stock = if depot.stock_visible {
        depot.stock.current
    } else {
        supplies::rules().depot_capacity_for(resource)
    };
    (stock > 0).then_some(stock)
}

fn freight_plans(
    scenario: &Scenario,
    truck: &Unit,
    orders: &[UnitOrderInput],
    assigned: &[TruckMission],
) -> Result<Vec<TruckPlan>, &'static str> {
    let mut plans = Vec::new();
    for resource in [ResourceKind::Fuel, ResourceKind::Supply] {
        let carrying = truck
            .supply_cargo
            .iter()
            .any(|cargo| cargo.kind == resource && cargo.current > 0);
        if !carrying
            && supplies::occupied_berths(scenario, truck) >= truck.cargo_capacity() as usize
        {
            continue;
        }
        let mut recipients = Vec::new();
        for recipient in scenario.units.iter().filter(|unit| {
            unit.player_number() == truck.player_number()
                && unit.unit_id() != truck.unit_id()
                && unit.board_position().is_some()
        }) {
            let mission = TruckMission::Deliver {
                resource,
                recipient: recipient.unit_id(),
            };
            if assigned.contains(&mission) {
                continue;
            }
            let (current, maximum) = match resource {
                ResourceKind::Supply => (
                    recipient.supplies().current(),
                    recipient.supplies().maximum(),
                ),
                ResourceKind::Fuel => match recipient.fuel() {
                    Some(fuel) => (fuel.current, fuel.maximum),
                    None => continue,
                },
            };
            let deficit = (maximum - current) * 100 / maximum;
            // Healthy tanks still benefit from a prepared escort. Otherwise,
            // proportionate shortages decide who needs a delivery most urgently.
            let escort = if resource == ResourceKind::Fuel && recipient.kind() == UnitKind::Tank {
                30
            } else {
                0
            };
            let emergency = if current * 4 <= maximum { 500 } else { 0 };
            let continuity = if carrying { 35 } else { 0 };
            let score = deficit * 2 + emergency + escort + continuity;
            if score > 0 {
                recipients.push((score, recipient));
            }
        }
        recipients
            .sort_by_key(|(score, recipient)| (std::cmp::Reverse(*score), recipient.unit_id()));
        // Bound source/route searches under the game store lock.
        for (score, recipient) in recipients.into_iter().take(4) {
            if let Some(plan) = freight_plan(scenario, truck, orders, resource, recipient, score)? {
                plans.push(plan);
            }
        }
    }
    Ok(plans)
}

pub(super) fn freight_plan(
    scenario: &Scenario,
    truck: &Unit,
    orders: &[UnitOrderInput],
    resource: ResourceKind,
    recipient: &Unit,
    score: i32,
) -> Result<Option<TruckPlan>, &'static str> {
    let origin = truck
        .board_position()
        .ok_or("the AI truck is not on the map.")?;
    let carrying = truck
        .supply_cargo
        .iter()
        .any(|cargo| cargo.kind == resource && cargo.current > 0);
    let recipient_origin = recipient
        .board_position()
        .ok_or("the AI recipient is not on the map.")?;
    let waiting_for_supplies = resource == ResourceKind::Supply
        // A carrier may already own boarding or dismount dependencies. Keep
        // its planned route intact and deliver to that rendezvous.
        && recipient.kind() != UnitKind::Truck
        && recipient.supplies().current() * 4 <= recipient.supplies().maximum();
    let recipient_destination = if waiting_for_supplies {
        recipient_origin
    } else {
        planned_destination(orders, recipient)?
    };
    let mut targets = if carrying {
        vec![Destination {
            position: recipient_destination,
            range: 1,
        }]
    } else {
        pickup_targets(scenario, resource)
    };
    if !carrying && resource == ResourceKind::Fuel {
        targets.extend(refinery_targets(scenario, truck.player_number()));
    }
    let blocked = blocked_tiles(scenario, truck, orders)?;
    let mut routes = Vec::new();
    for target in targets {
        if let Some(path) = path_to(scenario, truck, origin, target, &blocked)? {
            routes.push(path);
        }
    }
    routes.sort_by_key(|path| (path.len(), path.last().copied()));
    let Some(path) = routes.first() else {
        return Ok(None);
    };
    let mut journey = path.len().saturating_sub(1) as i32;
    if !carrying {
        let source = path
            .last()
            .copied()
            .ok_or("the AI freight route has no source.")?;
        let delivery = Destination {
            position: recipient_destination,
            range: 1,
        };
        let Some(delivery_path) = path_to(scenario, truck, source, delivery, &BTreeSet::new())?
        else {
            return Ok(None);
        };
        journey += delivery_path.len().saturating_sub(1) as i32;
    }
    let mut order = hold(truck, origin);
    order.path = affordable_path(scenario, truck, path, false)?
        .into_iter()
        .map(coordinate_input)
        .collect();
    let path_end = order
        .path
        .last()
        .ok_or("the AI truck has no destination.")?;
    let destination = Coordinate::new(path_end.x as u16, path_end.y as u16);
    if !carrying {
        if let Some(freight) = scenario
            .supply_crates
            .iter()
            .find(|cargo| cargo.position == destination && cargo.stock.kind == resource)
        {
            order.pickup_ground_freight = Some(freight.stock.kind);
        }
        let pickup = usize::from(order.pickup_ground_freight.is_some());
        let mut room = (truck.cargo_capacity() as usize)
            .saturating_sub(supplies::occupied_berths(scenario, truck) + pickup);
        // When troops could use a lift, leave a berth for mixed freight/transport.
        if transport::has_candidates(scenario, truck) {
            room = room.min(1);
        }
        if room > 0 && order.pickup_ground_freight.is_none() {
            let capacity = supplies::rules().cargo_capacity(resource);
            if resource == ResourceKind::Fuel
                && let Some(available) =
                    supplies::refinery_fuel_at(scenario, destination, truck.player_number())
                && available > 0
            {
                order.refinery_fuel = Some(available.min(room as i32 * capacity));
            }
            if let Some(stock) = order
                .refinery_fuel
                .or_else(|| depot_stock(scenario, destination, resource))
            {
                let loads = 1 + (stock - 1) / capacity;
                order.load_crates = Some((room as i32).min(loads));
            }
        }
    }
    Ok(Some(TruckPlan {
        mission: TruckMission::Deliver {
            resource,
            recipient: recipient.unit_id(),
        },
        score: score - journey * 2,
        order,
        dependent_orders: if waiting_for_supplies {
            vec![hold(recipient, recipient_origin)]
        } else {
            Vec::new()
        },
    }))
}

fn provisions_plan(
    scenario: &Scenario,
    truck: &Unit,
    orders: &[UnitOrderInput],
) -> Result<Option<TruckPlan>, &'static str> {
    if truck.supplies().current() >= truck.supplies().maximum() / 2
        || truck
            .supply_cargo
            .iter()
            .any(|cargo| cargo.kind == ResourceKind::Supply && cargo.current > 0)
    {
        return Ok(None);
    }
    let origin = truck
        .board_position()
        .ok_or("the AI truck is not on the map.")?;
    let blocked = blocked_tiles(scenario, truck, orders)?;
    let mut routes = Vec::new();
    for mut target in pickup_targets(scenario, ResourceKind::Supply) {
        target.range = 1;
        if let Some(path) = path_to(scenario, truck, origin, target, &blocked)? {
            routes.push(path);
        }
    }
    routes.sort_by_key(|path| (path.len(), path.last().copied()));
    let Some(path) = routes.first() else {
        return Ok(None);
    };
    let mut order = hold(truck, origin);
    order.path = affordable_path(scenario, truck, path, false)?
        .into_iter()
        .map(coordinate_input)
        .collect();
    Ok(Some(TruckPlan {
        mission: TruckMission::SelfResupply,
        score: 700,
        order,
        dependent_orders: Vec::new(),
    }))
}

pub(super) fn stationary_fuel_sources(
    scenario: &Scenario,
    player: PlayerNumber,
) -> Vec<Destination> {
    let mut sources = pickup_targets(scenario, ResourceKind::Fuel);
    for source in &mut sources {
        source.range = 1;
    }
    // Refineries produce before automatic refueling, so even an empty
    // refinery can supply vehicles. Drum loading happens earlier.
    for building in &scenario.buildings {
        if supplies::refinery_fuel_available(building, player).is_some() {
            sources.push(Destination {
                position: building.position,
                range: 1,
            });
        }
    }
    sources
}

fn fuel_sources(
    scenario: &Scenario,
    vehicle: &Unit,
    orders: &[UnitOrderInput],
) -> Result<Vec<Destination>, &'static str> {
    let player = vehicle.player_number();
    let mut sources = stationary_fuel_sources(scenario, player);
    for truck in scenario.units.iter().filter(|unit| {
        unit.player_number() == player
            && unit.kind() == UnitKind::Truck
            && unit.board_position().is_some()
    }) {
        let stock: i32 = truck
            .supply_cargo
            .iter()
            .filter(|cargo| cargo.kind == ResourceKind::Fuel)
            .map(|cargo| cargo.current)
            .sum();
        let order = orders
            .iter()
            .find(|order| order.unit_id == truck.id())
            .ok_or("the AI truck has no order.")?;
        let path: Vec<_> = order
            .path
            .iter()
            .map(|position| Coordinate::new(position.x as u16, position.y as u16))
            .collect();
        let cost = truck.fuel_movement_cost(
            &scenario.map,
            &path,
            scenario.passenger_count(truck.unit_id()),
        );
        let deficit = truck
            .fuel()
            .map_or(0, |fuel| fuel.maximum - fuel.current + cost);
        // Do not promise a delivery that the carrier itself will consume.
        if stock > deficit {
            sources.push(Destination {
                position: planned_destination(orders, truck)?,
                range: 1,
            });
        }
    }
    Ok(sources)
}

/// Check the return trip using actual road and terrain costs. Future
/// occupancy is unknown, so only terrain constrains that trip.
pub(super) fn can_refuel_after(
    scenario: &Scenario,
    vehicle: &Unit,
    path: &[Coordinate],
    sources: &[Destination],
) -> Result<bool, &'static str> {
    let fuel = vehicle.fuel().ok_or("the AI vehicle has no fuel.")?;
    let end = *path.last().ok_or("the AI vehicle has no destination.")?;
    let passengers = scenario.passenger_count(vehicle.unit_id());
    let remaining = fuel.current - vehicle.fuel_movement_cost(&scenario.map, path, passengers);
    for source in sources {
        if let Some(route) = path_to(scenario, vehicle, end, *source, &BTreeSet::new())?
            && vehicle.fuel_movement_cost(&scenario.map, &route, passengers) <= remaining
        {
            return Ok(true);
        }
    }
    Ok(false)
}

fn protect_reserve(
    scenario: &Scenario,
    vehicle: &Unit,
    orders: &mut [UnitOrderInput],
) -> Result<bool, &'static str> {
    let fuel = vehicle.fuel().ok_or("the AI vehicle has no fuel.")?;
    let origin = vehicle
        .board_position()
        .ok_or("the AI vehicle is not on the map.")?;
    let sources = fuel_sources(scenario, vehicle, orders)?;
    // Maps without fuel sources still allow combat; there is no return trip to reserve.
    if sources.is_empty() {
        return Ok(false);
    }
    let order = orders
        .iter()
        .find(|order| order.unit_id == vehicle.id())
        .ok_or("the AI vehicle has no order.")?;
    if vehicle.kind() == UnitKind::Truck && order.path.len() == 1 {
        return Ok(false);
    }
    let planned_path: Vec<_> = order
        .path
        .iter()
        .map(|position| Coordinate::new(position.x as u16, position.y as u16))
        .collect();
    let tank_needs_fuel = vehicle.kind() == UnitKind::Tank && fuel.current < fuel.maximum / 2;
    if can_refuel_after(scenario, vehicle, &planned_path, &sources)? && !tank_needs_fuel {
        return Ok(false);
    }
    let passengers = scenario.passenger_count(vehicle.unit_id());
    let blocked = blocked_tiles(scenario, vehicle, orders)?;
    let mut routes = Vec::new();
    for source in sources {
        if let Some(path) = path_to(scenario, vehicle, origin, source, &blocked)?
            && vehicle.fuel_movement_cost(&scenario.map, &path, passengers) <= fuel.current
        {
            routes.push(path);
        }
    }
    routes.sort_by_key(|path| {
        (
            vehicle.fuel_movement_cost(&scenario.map, path, passengers),
            path.len(),
            path.last().copied(),
        )
    });
    let mut replacement = hold(vehicle, origin);
    if let Some(path) = routes.first() {
        let return_path = affordable_path(scenario, vehicle, path, false)?;
        // Readiness spends supplies, so an affordable attack move can keep
        // its facing when it already follows the chosen fuel route.
        if order.attack_move == Some(true)
            && return_path == planned_path
            && affordable_path(scenario, vehicle, path, true)? == planned_path
        {
            return Ok(false);
        }
        replacement.path = return_path.into_iter().map(coordinate_input).collect();
    }
    replace_order(orders, vehicle, replacement)?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        ai::advancing_orders,
        map::{Coordinate, RoadShape, Terrain},
        map_definition::{MapDefinition, TerrainPlacement},
        scenario::Direction,
        supplies::{CargoStock, GroundSupplyCrate},
        test_support::{FixtureValue, TestResult},
        turns::Turns,
        visibility,
    };

    #[test]
    fn fuel_routing_prefers_an_affordable_road_detour() -> TestResult {
        let mut definition = MapDefinition::parse(r#"{
            "width": 5, "height": 2, "theme": "GreenForest", "features": [], "depots": [],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 2, "position": {"x": 4, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?;
        for x in 0..5 {
            definition.features.push(TerrainPlacement {
                position: Coordinate::new(x, 1),
                terrain: Terrain::Road(RoadShape::EastWest),
            });
        }
        definition.features.push(TerrainPlacement {
            position: Coordinate::new(4, 0),
            terrain: Terrain::Road(RoadShape::NorthSouth),
        });
        let mut scenario = definition.scenario().fixture()?;
        scenario.units.first_mut().fixture()?.set_fuel_for_test(24);
        let truck = scenario.units.first().fixture()?;
        let path = path_to(
            &scenario,
            truck,
            Coordinate::new(0, 0),
            Destination {
                position: Coordinate::new(4, 0),
                range: 0,
            },
            &BTreeSet::new(),
        )?
        .fixture()?;
        assert_eq!(path.len(), 7);
        assert_eq!(truck.fuel_movement_cost(&scenario.map, &path, 0), 24);
        assert_eq!(affordable_path(&scenario, truck, &path, false)?, path);
        Ok(())
    }

    fn convoy_fixture(player: PlayerNumber) -> TestResult<Scenario> {
        let mut definition = MapDefinition::parse(r#"{
            "width": 42, "height": 5, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 1, "y": 1}, "kind": "Fuel"},
                {"position": {"x": 30, "y": 2}, "kind": "Supply"}
            ],
            "units": [
                {"id": 1, "position": {"x": 2, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 3, "position": {"x": 41, "y": 4}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?;
        if player == PlayerNumber::Player2 {
            for unit in &mut definition.units {
                unit.player_number = unit.player_number.opponent();
                unit.position =
                    Coordinate::new(41 - unit.position.x() as u16, unit.position.y() as u16);
            }
            for depot in &mut definition.buildings {
                depot.position =
                    Coordinate::new(41 - depot.position.x() as u16, depot.position.y() as u16);
            }
        }
        definition.scenario().fixture()
    }

    fn resolve_turn(
        scenario: &mut Scenario,
        turns: &mut Turns,
        player: PlayerNumber,
    ) -> TestResult {
        let number = turns.number;
        let orders = advancing_orders(scenario, player).fixture()?;
        let enemy = player.opponent();
        let holds = scenario
            .units
            .iter()
            .filter(|unit| unit.player_number() == enemy)
            .map(|unit| Ok(hold(unit, unit.board_position().fixture()?)))
            .collect::<TestResult<Vec<_>>>()?;
        turns.submit(scenario, player, number, orders).fixture()?;
        turns.submit(scenario, enemy, number, holds).fixture()?;
        Ok(())
    }

    #[test]
    fn loads_fuel_and_refuels_a_tank_beyond_its_unassisted_range() -> TestResult {
        for player in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let mut scenario = convoy_fixture(player)?;
            let tank = scenario
                .units
                .iter()
                .find(|unit| unit.kind() == UnitKind::Tank)
                .fixture()?;
            let start = tank.board_position().fixture()?;
            let fuel = tank.fuel().fixture()?;
            let unassisted_range = fuel.current / fuel.movement_per_tile;
            let mut previous_fuel = fuel.current;
            let mut turns = Turns::default();
            let mut loaded = false;
            let mut delivered = false;
            let mut furthest = 0;
            for _ in 0..12 {
                resolve_turn(&mut scenario, &mut turns, player)?;
                let tank = scenario
                    .units
                    .iter()
                    .find(|unit| unit.kind() == UnitKind::Tank)
                    .fixture()?;
                let position = tank.board_position().fixture()?;
                let progress = match player {
                    PlayerNumber::Player1 => position.x() - start.x(),
                    PlayerNumber::Player2 => start.x() - position.x(),
                };
                furthest = furthest.max(progress);
                let remaining = tank.fuel().fixture()?.current;
                delivered |= progress > 0 && remaining > previous_fuel;
                previous_fuel = remaining;
                loaded |= scenario.units.iter().any(|unit| {
                    unit.kind() == UnitKind::Truck
                        && unit
                            .supply_cargo
                            .iter()
                            .any(|cargo| cargo.kind == ResourceKind::Fuel)
                });
                assert!(remaining > 0, "stranded its tank at {position:?}");
            }
            assert!(loaded, "never loaded fuel");
            assert!(delivered, "never refueled in the field");
            assert!(furthest > unassisted_range, "only reached {furthest}");
        }
        Ok(())
    }

    #[test]
    fn unsupported_tank_returns_before_spending_its_return_fuel() -> TestResult {
        let mut scenario = convoy_fixture(PlayerNumber::Player1)?;
        scenario.units.retain(|unit| unit.kind() != UnitKind::Truck);
        let mut turns = Turns::default();
        let mut advanced = false;
        let mut returned = false;
        for _ in 0..8 {
            resolve_turn(&mut scenario, &mut turns, PlayerNumber::Player1)?;
            let tank = scenario
                .units
                .iter()
                .find(|unit| unit.kind() == UnitKind::Tank)
                .fixture()?;
            let position = tank.board_position().fixture()?;
            advanced |= position.x() > 2;
            returned |= advanced && position.x() <= 2;
            assert!(tank.fuel().fixture()?.current > 0, "ran dry returning home");
        }
        assert!(advanced && returned, "did not make a safe sortie");
        Ok(())
    }

    #[test]
    fn tank_keeps_attack_move_when_already_following_the_fuel_route() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 6, "height": 4, "theme": "GreenForest", "features": [],
            "depots": [{"position": {"x": 4, "y": 2}, "kind": "Fuel"}],
            "units": [
                {"id": 1, "position": {"x": 1, "y": 2}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 3, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let tank = scenario.units.first_mut().fixture()?;
        tank.set_fuel_for_test(120);
        let origin = tank.board_position().fixture()?;
        let destination = Coordinate::new(3, 2);
        let mut order = hold(tank, origin);
        order.path = [origin, Coordinate::new(2, 2), destination]
            .into_iter()
            .map(coordinate_input)
            .collect();
        order.attack_move = Some(true);
        order.direction = Some(Direction::North);
        let mut orders = vec![order];
        support_with_freight(&scenario, PlayerNumber::Player1, &mut orders, true, None)?;
        let order = orders.first().fixture()?;
        assert_eq!(order.attack_move, Some(true));
        assert_eq!(order.direction, Some(Direction::North));

        let enemy = scenario.units.get(1).fixture()?;
        let enemy_order = hold(enemy, enemy.board_position().fixture()?);
        let mut turns = Turns::default();
        turns.submit(&mut scenario, PlayerNumber::Player1, 1, orders)?;
        turns.submit(&mut scenario, PlayerNumber::Player2, 1, vec![enemy_order])?;
        let tank = scenario.units.first().fixture()?;
        assert_eq!(tank.board_position(), Some(destination));
        let fuel = tank.fuel().fixture()?;
        assert_eq!(fuel.current, fuel.maximum);
        assert!(
            scenario
                .units
                .iter()
                .filter(|unit| unit.player_number() == PlayerNumber::Player2)
                .all(|unit| unit.hit_points().current() < unit.hit_points().maximum())
        );
        Ok(())
    }

    #[test]
    fn explicitly_collects_ground_fuel_or_loads_partial_depot_stock() -> TestResult {
        for ground_freight in [false, true] {
            let mut scenario = convoy_fixture(PlayerNumber::Player1)?;
            scenario.buildings.first_mut().fixture()?.stock.current = 19;
            if ground_freight {
                scenario.supply_crates.push(GroundSupplyCrate {
                    position: Coordinate::new(1, 1),
                    stock: CargoStock::new(ResourceKind::Fuel, 23),
                });
            }
            let orders = advancing_orders(&scenario, PlayerNumber::Player1).fixture()?;
            let truck_order = orders.iter().find(|order| order.unit_id == "2").fixture()?;
            if ground_freight {
                assert_eq!(truck_order.pickup_ground_freight, Some(ResourceKind::Fuel));
                assert_eq!(truck_order.load_crates, None);
            } else {
                assert_eq!(truck_order.pickup_ground_freight, None);
                assert_eq!(truck_order.load_crates, Some(1));
            }
            let mut turns = Turns::default();
            resolve_turn(&mut scenario, &mut turns, PlayerNumber::Player1)?;
            let truck = scenario
                .units
                .iter()
                .find(|unit| unit.kind() == UnitKind::Truck)
                .fixture()?;
            assert_eq!(truck.supply_cargo.len(), 1);
            let stock = truck.supply_cargo.first().fixture()?;
            assert_eq!(stock.kind, ResourceKind::Fuel);
            assert_eq!(stock.current, if ground_freight { 23 } else { 19 });
            assert!(scenario.supply_crates.is_empty());
        }
        Ok(())
    }

    #[test]
    fn tank_and_truck_return_for_same_turn_refinery_production() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 12, "height": 6, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 4, "y": 0}, "kind": "Refinery", "owner": "Player1"},
                {"position": {"x": 1, "y": 1}, "kind": "Refinery", "owner": "Player1"},
                {"position": {"x": 1, "y": 5}, "kind": "Refinery", "owner": "Player2"},
                {"position": {"x": 7, "y": 4}, "kind": "Supply"}
            ],
            "units": [
                {"id": 1, "position": {"x": 4, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 1, "y": 4}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 3, "position": {"x": 11, "y": 5}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let player = PlayerNumber::Player1;
        scenario.buildings.first_mut().fixture()?.sabotage();
        scenario.buildings.get_mut(1).fixture()?.stock.current = 0;

        // Both can just reach the friendly refinery's neighbors. The truck
        // would otherwise spend its last fuel heading for the supply depot.
        let tank = scenario.units.first_mut().fixture()?;
        tank.set_fuel_for_test(2 * tank.fuel().fixture()?.movement_per_tile);
        let truck = scenario.units.get_mut(1).fixture()?;
        truck.set_fuel_for_test(16);
        truck.set_supplies_for_test(24);
        resolve_turn(&mut scenario, &mut Turns::default(), player)?;

        let tank = scenario.units.first().fixture()?;
        let truck = scenario.units.get(1).fixture()?;
        assert_eq!(tank.board_position(), Some(Coordinate::new(2, 1)));
        assert_eq!(truck.board_position(), Some(Coordinate::new(1, 2)));
        assert_eq!(tank.fuel().fixture()?.current, 32);
        assert_eq!(truck.fuel().fixture()?.current, 32);
        Ok(())
    }

    #[test]
    fn truck_loads_an_escort_drum_at_its_own_refinery() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 12, "height": 5, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 1, "y": 1}, "kind": "Refinery", "owner": "Player1"},
                {"position": {"x": 2, "y": 2}, "kind": "Refinery", "owner": "Player2"}
            ],
            "units": [
                {"id": 1, "position": {"x": 2, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 3, "position": {"x": 11, "y": 4}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let player = PlayerNumber::Player1;
        let targets: Vec<_> = refinery_targets(&scenario, player)
            .map(|destination| destination.position)
            .collect();
        assert_eq!(targets, [Coordinate::new(1, 1)]);
        let mut turns = Turns::default();
        resolve_turn(&mut scenario, &mut turns, player)?;
        let truck = scenario
            .units
            .iter()
            .find(|unit| unit.kind() == UnitKind::Truck)
            .fixture()?;
        let drum = truck.supply_cargo.first().fixture()?;
        assert_eq!(drum.kind, ResourceKind::Fuel);
        assert!(drum.current > 0 && drum.current <= 256);
        assert_eq!(scenario.buildings.first().fixture()?.stock.current, 64);
        assert_eq!(scenario.buildings.get(1).fixture()?.stock.current, 320);
        Ok(())
    }

    #[test]
    fn trucks_reserve_only_the_stock_at_their_own_destinations() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 12, "height": 5, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 1, "y": 1}, "kind": "Refinery", "owner": "Player1"},
                {"position": {"x": 1, "y": 3}, "kind": "Refinery", "owner": "Player1"}
            ],
            "units": [
                {"id": 1, "position": {"x": 2, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 3, "position": {"x": 2, "y": 3}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 4, "position": {"x": 1, "y": 3}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 5, "position": {"x": 11, "y": 4}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let player = PlayerNumber::Player1;
        scenario.buildings.get_mut(1).fixture()?.stock.current = 41;
        let orders = advancing_orders(&scenario, player)?;
        let first = orders.iter().find(|order| order.unit_id == "2").fixture()?;
        let second = orders.iter().find(|order| order.unit_id == "4").fixture()?;
        assert_eq!(first.refinery_fuel, Some(256));
        assert_eq!(second.refinery_fuel, Some(41));
        assert_eq!(first.load_crates, Some(1));
        assert_eq!(second.load_crates, Some(1));
        Turns::default().submit(&mut scenario, player, 1, orders)?;
        Ok(())
    }

    #[test]
    fn carries_supplies_to_infantry_when_no_tanks_need_an_escort() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 20, "height": 5, "theme": "GreenForest", "features": [],
            "depots": [{"position": {"x": 1, "y": 1}, "kind": "Supply"}],
            "units": [
                {"id": 1, "position": {"x": 10, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 1, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 3, "position": {"x": 19, "y": 4}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        scenario
            .units
            .first_mut()
            .fixture()?
            .set_supplies_for_test(64);
        let mut turns = Turns::default();
        resolve_turn(&mut scenario, &mut turns, PlayerNumber::Player1)?;
        let before = scenario.units.first().fixture()?.supplies().current();
        let mut delivered = false;
        for _ in 0..3 {
            resolve_turn(&mut scenario, &mut turns, PlayerNumber::Player1)?;
            let infantry = scenario.units.first().fixture()?;
            delivered |= infantry.board_position().fixture()?.x() > 2
                && infantry.supplies().current() > before;
        }
        assert!(delivered, "did not deliver provisions");
        Ok(())
    }

    #[test]
    fn unreachable_fuel_across_mountains_does_not_justify_an_advance() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 8, "height": 5, "theme": "GreenForest",
            "features": [
                {"position": {"x": 4, "y": 0}, "terrain": "Mountains"},
                {"position": {"x": 4, "y": 1}, "terrain": "Mountains"},
                {"position": {"x": 4, "y": 2}, "terrain": "Mountains"},
                {"position": {"x": 4, "y": 3}, "terrain": "Mountains"}
            ],
            "depots": [{"position": {"x": 6, "y": 1}, "kind": "Fuel"}],
            "units": [
                {"id": 1, "position": {"x": 2, "y": 1}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 7, "y": 4}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        scenario.units.first_mut().fixture()?.set_fuel_for_test(128);
        let orders = advancing_orders(&scenario, PlayerNumber::Player1).fixture()?;
        assert_eq!(orders.first().fixture()?.path.len(), 1);
        Ok(())
    }

    #[test]
    fn hidden_ground_fuel_does_not_change_logistics_orders() -> TestResult {
        let scenario = convoy_fixture(PlayerNumber::Player1)?;
        let mut changed = scenario.clone();
        let hidden = Coordinate::new(35, 0);
        assert!(!visibility::visible_tiles(&scenario, PlayerNumber::Player1).contains(&hidden));
        changed.supply_crates.push(GroundSupplyCrate {
            position: hidden,
            stock: CargoStock::new(ResourceKind::Fuel, 1024),
        });
        let original = advancing_orders(&scenario, PlayerNumber::Player1).fixture()?;
        let other = advancing_orders(&changed, PlayerNumber::Player1).fixture()?;
        assert_eq!(
            serde_json::to_value(original).fixture()?,
            serde_json::to_value(other).fixture()?
        );
        Ok(())
    }

    #[test]
    fn fuel_escort_replenishes_its_own_provisions_before_resuming_delivery() -> TestResult {
        let mut scenario = convoy_fixture(PlayerNumber::Player1)?;
        let truck = scenario
            .units
            .iter_mut()
            .find(|unit| unit.kind() == UnitKind::Truck)
            .fixture()?;
        truck.move_to(Coordinate::new(29, 2));
        truck.set_supplies_for_test(8);
        truck
            .supply_cargo
            .push(CargoStock::new(ResourceKind::Fuel, 1024));
        let mut turns = Turns::default();
        resolve_turn(&mut scenario, &mut turns, PlayerNumber::Player1)?;
        let truck = scenario
            .units
            .iter()
            .find(|unit| unit.kind() == UnitKind::Truck)
            .fixture()?;
        assert_eq!(
            truck.supplies().current(),
            truck.supplies().maximum() - truck.supplies().upkeep_per_turn()
        );
        assert!(
            truck
                .supply_cargo
                .iter()
                .any(|cargo| cargo.kind == ResourceKind::Fuel && cargo.current > 0)
        );
        Ok(())
    }

    #[test]
    fn urgent_provisions_outrank_a_healthy_tank_and_other_trucks_take_other_jobs() -> TestResult {
        let mut scenario = MapDefinition::parse(r#"{
            "width": 24, "height": 7, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 1, "y": 3}, "kind": "Supply"},
                {"position": {"x": 1, "y": 2}, "kind": "Fuel"}
            ],
            "units": [
                {"id": 1, "position": {"x": 1, "y": 3}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 2, "position": {"x": 1, "y": 2}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 3, "position": {"x": 5, "y": 3}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 4, "position": {"x": 9, "y": 3}, "playerNumber": "Player1", "kind": "FieldGun", "direction": "East"},
                {"id": 5, "position": {"x": 23, "y": 6}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "4")
            .fixture()?
            .set_supplies_for_test(28);
        let orders = advancing_orders(&scenario, PlayerNumber::Player1).fixture()?;
        assert!(
            orders
                .iter()
                .find(|order| order.unit_id == "1")
                .fixture()?
                .load_crates
                .is_some()
        );
        assert!(
            orders
                .iter()
                .find(|order| order.unit_id == "2")
                .fixture()?
                .load_crates
                .is_some()
        );
        assert_eq!(
            orders
                .iter()
                .find(|order| order.unit_id == "4")
                .fixture()?
                .path
                .len(),
            1
        );
        let mut turns = Turns::default();
        for _ in 0..5 {
            resolve_turn(&mut scenario, &mut turns, PlayerNumber::Player1)?;
        }
        assert!(
            scenario
                .units
                .iter()
                .find(|unit| unit.id() == "4")
                .fixture()?
                .supplies()
                .current()
                > 28
        );
        Ok(())
    }
}
