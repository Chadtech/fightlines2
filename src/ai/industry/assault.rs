//! Track visible factory damage and coordinate assaults and reinforcements.
use super::{Planner, coordinate, destination};
use crate::{
    ai::{coordinate_input, neighbors},
    factory::{FactoryCrateDeploymentInput, FactoryOrdersInput, FactoryProduct},
    map::Coordinate,
    scenario::{BuildingKind, UnitId},
    supplies,
    turns::{AcceptedTurnPlan, UnitOrderInput},
};

#[derive(Clone, Debug)]
pub(super) struct Progress {
    factory_health: i32,
    turn: i32,
}

impl Planner<'_> {
    pub(super) fn observe_progress(&mut self) {
        let factory_health = self
            .board
            .buildings
            .iter()
            .filter(|b| b.owner == Some(self.player.opponent()) && b.kind == BuildingKind::Factory)
            .map(|b| b.hit_points().current)
            .sum();
        if self
            .memory
            .progress
            .as_ref()
            .is_none_or(|p| factory_health < p.factory_health)
        {
            self.memory.progress = Some(Progress {
                factory_health,
                turn: self.turn,
            });
        }
    }

    // Only the bot changes tactics. The match can continue indefinitely.
    pub(super) fn assault_wave(&self) -> Option<usize> {
        let progress = self.memory.progress.as_ref()?;
        let stalled = self.turn - progress.turn;
        if stalled < 42 || progress.factory_health == 0 {
            return None;
        }
        Some(((stalled - 42) / 23) as usize)
    }

    pub(super) fn approach(&self, target: Coordinate, distance_to_factory: i32) -> Coordinate {
        let mut goal = target;
        if let Some(wave) = self.assault_wave()
            && wave % 2 == 1
            && distance_to_factory > 8
        {
            // Vary approaches on alternating waves. Hold a common waypoint within a wave.
            let flanks: Vec<_> = neighbors(target)
                .filter(|&p| self.board.map.contains(p))
                .collect();
            if let Some(&flank) = flanks.get((wave / 2) % flanks.len().max(1)) {
                let dx = flank.x() - target.x();
                let dy = flank.y() - target.y();
                let x = (target.x() + dx * 4).max(0);
                let y = (target.y() + dy * 4).max(0);
                let waypoint = Coordinate::new(x as u16, y as u16);
                if self.board.map.contains(waypoint) {
                    goal = waypoint;
                }
            }
        }
        goal
    }

    // Avoid wasting a crate on full reinforcements. Supply the largest deficit
    // covered by each exit after movement and let planned truck loads go first.
    pub(super) fn drop_supplies(&self, orders: &[UnitOrderInput], result: &mut FactoryOrdersInput) {
        let stored = self
            .board
            .factory_crates
            .iter()
            .filter(|s| s.count > 0)
            .map(|s| s.factory);
        let purchased = result
            .purchases
            .iter()
            .filter(|p| p.product == FactoryProduct::SupplyCrate)
            .map(|p| coordinate(&p.factory))
            .collect::<Vec<_>>();
        for factory in stored.chain(purchased) {
            let need = |exit: Coordinate| {
                orders
                    .iter()
                    .filter(|o| destination(o).is_some_and(|p| supplies::adjacent(p, exit)))
                    .filter_map(|o| UnitId::parse(&o.unit_id))
                    .filter_map(|id| self.board.units.iter().find(|u| u.unit_id() == id))
                    .map(|u| u.supplies().maximum() - u.supplies().current())
                    .sum::<i32>()
            };
            let best = neighbors(factory)
                .filter(|&p| supplies::legal_crate_exit(self.board, self.player, factory, p))
                .filter(|&p| {
                    !self.board.units.iter().any(|u| {
                        u.player_number() != self.player
                            && u.board_position().is_some_and(|q| supplies::adjacent(p, q))
                    })
                })
                .map(|p| (need(p), p))
                .max();
            if let Some((deficit, exit)) = best
                && deficit >= 64
            {
                let mut proposal = result.clone();
                proposal
                    .crate_deployments
                    .get_or_insert_with(Vec::new)
                    .push(FactoryCrateDeploymentInput {
                        factory: coordinate_input(factory),
                        destination: coordinate_input(exit),
                    });
                if AcceptedTurnPlan::validate(
                    self.board,
                    self.player,
                    orders.to_vec(),
                    proposal.clone(),
                )
                .is_ok()
                {
                    *result = proposal;
                }
            }
        }
    }
}
