use crate::{
    factory::FactoryCargo,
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
        let kind = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == order.unit_id)
            .map(|unit| unit.kind())
            .or_else(|| {
                scenario
                    .factory_units
                    .iter()
                    .find(|unit| unit.id == order.unit_id)
                    .map(|unit| unit.kind)
            })
            .ok_or("an accepted order references a missing unit.")?;
        let movement_cost = rules
            .iter()
            .find(|rule| rule.kind == kind)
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
            | Some(SupplyOrder::UnloadAndLoadFactory { unloads, .. })
            | Some(SupplyOrder::UnloadFuelAndLoadSupplies { unloads, .. }) => unloads,
            _ => &[],
        }
    }

    fn load_crates(&self) -> i32 {
        self.order.supply().map_or(0, SupplyOrder::load_count) as i32
    }

    fn refinery_fuel(&self) -> Option<i32> {
        self.order.supply().and_then(SupplyOrder::refinery_fuel)
    }

    fn pickup_ground_freight(&self) -> Option<ResourceKind> {
        self.order.supply().and_then(SupplyOrder::ground_freight)
    }

    fn factory_cargo(&self) -> Option<&FactoryCargo> {
        self.order.supply().and_then(SupplyOrder::factory_cargo)
    }
}

#[graphql_object]
impl FactoryCargo {
    fn crates(&self) -> i32 {
        self.crates as i32
    }

    fn passengers(&self) -> Vec<String> {
        self.passengers.iter().map(ToString::to_string).collect()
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        scenario::UnitId,
        supplies::BuildingLoad,
        test_support::{FixtureValue, TestResult},
        unit_order::{Journey, TransportPlan},
    };

    #[test]
    fn mixed_pickup_preserves_both_sources_on_the_waiting_screen() -> TestResult {
        let position = Coordinate::new(2, 1);
        let unit_id = UnitId::parse("4").fixture()?;
        let passenger = UnitId::parse("21").fixture()?;
        for source in [
            BuildingLoad::Depot(1),
            BuildingLoad::Refinery { fuel: 512 },
            BuildingLoad::Factory(FactoryCargo {
                crates: 0,
                passengers: vec![passenger],
            }),
        ] {
            let supply = SupplyOrder::PickUpGroundFreight {
                position,
                kind: ResourceKind::Supply,
                building: Some(source.clone()),
            };
            let accepted = AcceptedUnitOrder {
                order: UnitOrder {
                    unit_id,
                    action: OrderAction::Transport(TransportPlan {
                        journey: Journey::Stationary(position),
                        unloads: vec![],
                        supply,
                    }),
                },
                movement_cost: 0,
            };
            assert_eq!(accepted.pickup_ground_freight(), Some(ResourceKind::Supply));
            match source {
                BuildingLoad::Depot(_) => {
                    assert_eq!(accepted.load_crates(), 1);
                    assert_eq!(accepted.refinery_fuel(), None);
                    assert!(accepted.factory_cargo().is_none());
                }
                BuildingLoad::Refinery { fuel } => {
                    assert_eq!(accepted.load_crates(), 1);
                    assert_eq!(accepted.refinery_fuel(), Some(fuel));
                    assert!(accepted.factory_cargo().is_none());
                }
                BuildingLoad::Factory(_) => {
                    assert_eq!(accepted.load_crates(), 0);
                    assert_eq!(
                        accepted.factory_cargo().fixture()?.passengers,
                        vec![passenger]
                    );
                }
            }
        }
        Ok(())
    }
}
