//! Reserve a vehicle's opening fuel when planning. Only a successful spawn
//! spends it, before ambushes and movement.
use super::{
    FactoryDeploymentInput, FactoryOrdersInput, FactoryUnit, coordinate, refinery_in_range,
};
use crate::{
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{Fuel, Scenario, UnitId},
    supplies,
    turns::UnitOrderInput,
};
use std::collections::BTreeMap;

/// The exact sources of a single deployment's fuel. A blocked earlier exit
/// must not change a later vehicle's accepted route or refinery deductions.
#[derive(Clone, Debug, Default)]
pub(super) struct FuelDraw(BTreeMap<Coordinate, i32>);

impl FuelDraw {
    pub(super) fn total(&self) -> i32 {
        self.0.values().sum()
    }

    pub(super) fn withdraw(
        &self,
        board: &mut Scenario,
        player: PlayerNumber,
        factory: Coordinate,
    ) -> bool {
        if self.0.is_empty() {
            return true;
        }
        // Check every source before spending any of an accepted reservation.
        let available = self.0.iter().all(|(&position, &amount)| {
            refinery_in_range(factory, position)
                && supplies::refinery_fuel_at(board, position, player)
                    .is_some_and(|stock| stock >= amount)
        });
        if !available {
            return false;
        }
        for building in &mut board.buildings {
            if let Some(amount) = self.0.get(&building.position) {
                building.stock.current -= amount;
            }
        }
        true
    }
}

/// Remaining opening fuel by friendly refinery, in coordinate (x, y) order.
pub(super) struct RefineryStock(BTreeMap<Coordinate, i32>);

impl RefineryStock {
    pub(super) fn for_plan(
        board: &Scenario,
        player: PlayerNumber,
        orders: &[UnitOrderInput],
        deployments: &[FactoryDeploymentInput],
    ) -> Result<Self, &'static str> {
        let mut stock: BTreeMap<_, _> = board
            .buildings
            .iter()
            .filter_map(|building| {
                supplies::refinery_fuel_available(building, player)
                    .map(|fuel| (building.position, fuel))
            })
            .collect();
        // Drums are explicit orders. Protect their exact amounts even though
        // trucks won't collect them until after movement and combat.
        let trucks = orders.iter().filter_map(|order| {
            Some((order.path.last()?, order.load_crates?, order.refinery_fuel))
        });
        let deployments = deployments.iter().filter_map(|order| {
            // The deployment destination is the exit. A moving truck
            // collects its drums at the end of its route.
            let pickup = match &order.path {
                Some(path) => path.last()?,
                None => &order.destination,
            };
            Some((pickup, order.load_crates?, order.refinery_fuel))
        });
        for (destination, count, requested) in trucks.chain(deployments) {
            if count > 0
                && let Some(available) = stock.get_mut(&coordinate(destination)?)
            {
                *available -= supplies::drum_fuel(*available, count, requested)?;
            }
        }
        Ok(Self(stock))
    }

    pub(super) fn draw(&mut self, unit: &FactoryUnit) -> FuelDraw {
        let mut draw = FuelDraw::default();
        let Some(fuel) = Fuel::for_kind(unit.kind) else {
            return draw;
        };
        self.draw_from(unit.factory, fuel.maximum, &mut draw);
        draw
    }

    /// The truck's tank has first claim. The selected drums use the remaining
    /// linked stock, with the same all-or-nothing debit on successful placement.
    pub(super) fn fill_drums(
        &mut self,
        factory: Coordinate,
        draw: &mut FuelDraw,
        drums: &[i32],
    ) -> Result<(), &'static str> {
        for &amount in drums {
            if self.draw_from(factory, amount, draw) != 0 {
                return Err("the factory does not have enough fuel left for these drums.");
            }
        }
        Ok(())
    }

    fn draw_from(&mut self, factory: Coordinate, mut room: i32, draw: &mut FuelDraw) -> i32 {
        for (&position, stock) in &mut self.0 {
            if *stock > 0 && refinery_in_range(factory, position) {
                let amount = room.min(*stock);
                *draw.0.entry(position).or_default() += amount;
                *stock -= amount;
                room -= amount;
                if room == 0 {
                    break;
                }
            }
        }
        room
    }
}

/// Preview the next vehicle in the AI's partially assembled factory plan.
pub(crate) fn deployment_fuel(
    board: &Scenario,
    player: PlayerNumber,
    orders: &[UnitOrderInput],
    plan: &FactoryOrdersInput,
    unit: &FactoryUnit,
) -> Result<i32, &'static str> {
    let mut stock = RefineryStock::for_plan(board, player, orders, &plan.deployments)?;
    for deployment in &plan.deployments {
        let id = UnitId::parse(&deployment.unit_id).ok_or("invalid factory unit id.")?;
        let queued = board
            .factory_units
            .iter()
            .find(|queued| queued.id == id)
            .ok_or("the planned factory unit is missing.")?;
        let mut draw = stock.draw(queued);
        if let Some(cargo) = &deployment.preload {
            stock.fill_drums(queued.factory, &mut draw, &cargo.drums)?;
        }
    }
    Ok(stock.draw(unit).total())
}
