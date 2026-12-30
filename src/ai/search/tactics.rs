//! Rank local edits using the proposal network, keeping one legal
//! intervention per category on top of the best complete turn.
mod actions;
use super::highest;
use crate::{
    ai::{memory::Contact, spatial},
    game_log::Submission,
    scenario::Scenario,
    turns::AcceptedTurnPlan,
};
use rand::rngs::StdRng;
use std::collections::BTreeSet;

pub(super) struct Search<'a> {
    pub board: &'a Scenario,
    pub teacher: &'a Submission,
    pub contacts: &'a [Contact],
    pub turn: i32,
    pub model: &'a spatial::Model,
}

impl Search<'_> {
    fn features(&self, plans: &[Submission]) -> spatial::Example {
        spatial::encode(
            self.board,
            self.teacher.player_number,
            self.turn,
            self.contacts,
            plans,
        )
    }

    /// Rank actions before the more expensive complete-plan search. A truck
    /// is represented by its own path and exits, with dependent passenger
    /// orders added back before checking whether the full turn is legal.
    fn propose(&self, moves: &mut [actions::Edit]) -> Result<(), &'static str> {
        if moves.is_empty() {
            return Ok(());
        }
        let actions: Vec<_> = moves
            .iter()
            .map(|m| Submission {
                player_number: self.teacher.player_number,
                orders: vec![m.primary.clone()],
                factory_orders: Default::default(),
            })
            .collect();
        let scores = self.model.proposals(&self.features(&actions))?;
        highest(&scores, moves.len())?;
        for (edit, logit) in moves.iter_mut().zip(scores) {
            edit.prior = logit;
        }
        moves.sort_by(|a, b| b.prior.total_cmp(&a.prior));
        Ok(())
    }

    pub(super) fn tactics(
        &self,
        base: &Submission,
        rng: &mut StdRng,
    ) -> Result<Vec<Submission>, &'static str> {
        let mut edits: Vec<_> = actions::groups(self, rng)?.into_iter().flatten().collect();
        self.propose(&mut edits)?;
        let mut kept = Vec::new();
        let mut used = BTreeSet::new();
        for edit in edits {
            if used.contains(&edit.category) {
                continue;
            }
            let plan = edit.apply(base)?;
            if AcceptedTurnPlan::validate(
                self.board,
                plan.player_number,
                plan.orders.clone(),
                plan.factory_orders.clone(),
            )
            .is_ok()
            {
                kept.push(plan);
                used.insert(edit.category);
            }
        }
        Ok(kept)
    }
}
