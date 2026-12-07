use crate::{
    map::Coordinate,
    movement::MovementRule,
    scenario::{Direction, ResourceKind, Scenario},
    supplies::{CrateUnload, SupplyOrder},
    unit_order::{OrderAction, UnitOrder, UnitOrderKind, UnloadOrder},
};
use juniper::{FieldResult, graphql_object};

/// The order locked for the viewer's unit in the current turn.
pub(crate) struct AcceptedUnitOrder {
    order: UnitOrder,
    movement_cost: i32,
}

impl AcceptedUnitOrder {
    pub(crate) fn new(
        scenario: &Scenario,
        rules: &[MovementRule],
        order: &UnitOrder,
    ) -> FieldResult<Self> {
        let unit = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == order.unit_id)
            .ok_or("an accepted order references a missing unit.")?;
        let movement_cost = rules
            .iter()
            .find(|rule| rule.kind == unit.kind())
            .and_then(|rule| rule.path_cost(&scenario.map, order.path()))
            .ok_or("an accepted order has an invalid movement cost.")?;
        Ok(Self {
            order: order.clone(),
            movement_cost,
        })
    }
}

#[graphql_object]
impl AcceptedUnitOrder {
    fn unit_id(&self) -> String {
        self.order.unit_id.to_string()
    }

    fn kind(&self) -> UnitOrderKind {
        self.order.kind()
    }

    fn path(&self) -> &[Coordinate] {
        self.order.path()
    }

    /// The route's movement cost in half-points.
    fn movement_cost(&self) -> i32 {
        self.movement_cost
    }

    fn direction(&self) -> Option<Direction> {
        self.order.direction().or(self.order.arrival_direction())
    }

    fn target(&self) -> Option<Coordinate> {
        match self.order.action {
            OrderAction::IndirectFire { target, .. } => Some(target),
            _ => None,
        }
    }

    fn unloads(&self) -> &[UnloadOrder] {
        self.order.unloads()
    }

    fn crate_unloads(&self) -> &[CrateUnload] {
        match self.order.supply() {
            Some(SupplyOrder::UnloadCrates(unloads))
            | Some(SupplyOrder::UnloadFuelAndLoadSupplies { unloads, .. }) => unloads,
            _ => &[],
        }
    }

    fn load_crates(&self) -> i32 {
        match self.order.supply() {
            Some(SupplyOrder::LoadCrates(count))
            | Some(SupplyOrder::UnloadFuelAndLoadSupplies {
                load_crates: count, ..
            }) => *count as i32,
            _ => 0,
        }
    }

    fn pickup_ground_freight(&self) -> Option<ResourceKind> {
        match self.order.supply() {
            Some(SupplyOrder::PickUpGroundFreight { kind, .. }) => Some(*kind),
            _ => None,
        }
    }
}

#[graphql_object]
impl UnloadOrder {
    fn unit_id(&self) -> String {
        self.unit_id.to_string()
    }

    fn destination(&self) -> Coordinate {
        self.destination
    }
}

#[graphql_object]
impl CrateUnload {
    fn cargo_index(&self) -> i32 {
        self.cargo_index as i32
    }

    fn destination(&self) -> Coordinate {
        self.destination
    }
}
