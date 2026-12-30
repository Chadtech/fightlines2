//! Sparse 3×3 convolution over the projected board. Each distinct square used
//! by an order gets a shared embedding. A second network encodes its action.
//! No candidate identifier, generator, ordering index or label is an input.
mod encode;
pub(super) use encode::encode;
use serde::Deserialize;
use std::sync::OnceLock;

const PATCH: usize = 9 * 48;
const GLOBAL: usize = 16;
const ACTION: usize = 48;

pub(super) struct Example {
    pub(super) operations: Vec<Option<[f32; 24]>>,
    context: [u8; GLOBAL],
    patches: Vec<[u8; PATCH]>,
    events: Vec<(usize, [u8; ACTION])>,
    counts: Vec<usize>,
}

#[derive(Deserialize)]
struct Layer {
    weight: Vec<Vec<f32>>,
    bias: Vec<f32>,
}
impl Layer {
    fn valid(&self, input: usize, output: usize) -> bool {
        self.weight.len() == output
            && self.bias.len() == output
            && self.weight.iter().all(|row| row.len() == input)
            && self
                .weight
                .iter()
                .flatten()
                .chain(&self.bias)
                .all(|q| q.is_finite())
    }
    fn affine<const N: usize>(&self, x: &[f32]) -> [f32; N] {
        let mut result = [0.; N];
        for ((row, b), out) in self.weight.iter().zip(&self.bias).zip(&mut result) {
            *out = row
                .iter()
                .zip(x)
                .fold(*b, |acc, (w, input)| acc + w * input);
        }
        result
    }
    fn relu<const N: usize>(&self, x: &[f32]) -> [f32; N] {
        self.affine(x).map(|v| v.max(0.))
    }
}

#[derive(Deserialize)]
pub(super) struct Model {
    #[serde(flatten)]
    plans: Network,
    proposal: Network,
    logistics: Logistics,
}

#[derive(Deserialize)]
struct Network {
    format: String,
    spatial: Layer,
    event: Layer,
    joint: Layer,
    score: Layer,
}

#[derive(Deserialize)]
struct Logistics {
    hidden: Layer,
    output: Layer,
}

impl Logistics {
    fn adjust(&self, values: &[f32; 24], gap: f32) -> f32 {
        let mut x = [0.; 25];
        x[..24].copy_from_slice(values);
        x[24] = gap;
        self.output.affine::<1>(&self.hidden.relu::<16>(&x))[0]
    }
}
static FRONTIER: OnceLock<Result<Model, &'static str>> = OnceLock::new();

pub(super) fn frontier() -> Result<&'static Model, &'static str> {
    FRONTIER
        .get_or_init(Model::load)
        .as_ref()
        .map_err(|err| *err)
}

impl Model {
    fn load() -> Result<Self, &'static str> {
        let model: Self = serde_json::from_slice(include_bytes!("spatial/frontier-3.json"))
            .map_err(|_| "invalid Frontier-3 checkpoint")?;
        if !model.plans.valid()
            || !model.proposal.valid()
            || !model.logistics.hidden.valid(25, 16)
            || !model.logistics.output.valid(16, 1)
        {
            return Err("incompatible Frontier-3 layers");
        }
        Ok(model)
    }

    pub(super) fn proposals(&self, example: &Example) -> Result<Vec<f32>, &'static str> {
        self.proposal.scores(example)
    }

    pub(super) fn scores(&self, example: &Example) -> Result<Vec<f32>, &'static str> {
        let mut scores = self.plans.scores(example)?;
        if !example.operations.is_empty() {
            if scores.len() != example.operations.len() {
                return Err("missing logistics features");
            }
            // Keep the parent's choices and their ordering intact. Compare
            // operations only against the best complete parent plan.
            let best = scores
                .iter()
                .zip(&example.operations)
                .filter_map(|(&score, mission)| mission.is_none().then_some(score))
                .fold(f32::NEG_INFINITY, f32::max);
            for (value, mission) in scores.iter_mut().zip(&example.operations) {
                if let Some(x) = mission {
                    let gap = (*value - best).clamp(-2., 2.);
                    let adjustment = self.logistics.adjust(x, gap);
                    *value = best + 0.2 * gap + adjustment;
                }
            }
        }
        Ok(scores)
    }
}

impl Network {
    fn valid(&self) -> bool {
        self.format == "VI-spatial-1"
            && self.spatial.valid(PATCH, 24)
            && self.event.valid(24 + GLOBAL + ACTION, 32)
            && self.joint.valid(32, 16)
            && self.score.valid(16, 1)
    }

    fn scores(&self, example: &Example) -> Result<Vec<f32>, &'static str> {
        let scale = |&v: &u8| f32::from(v) / 255.;
        let features: Vec<[f32; 24]> = example
            .patches
            .iter()
            .map(|p| self.spatial.relu(&p.map(|v| scale(&v))))
            .collect();
        let mut events = example.events.iter();
        let mut input = [0.; 24 + GLOBAL + ACTION];
        for (v, slot) in example.context.iter().map(scale).zip(&mut input[24..]) {
            *slot = v;
        }
        let mut scores = Vec::with_capacity(example.counts.len());
        for &count in &example.counts {
            let mut plan = [0.; 32];
            for _ in 0..count {
                let (patch, actions) = events.next().ok_or("missing spatial action")?;
                let tile = features.get(*patch).ok_or("missing action location")?;
                input[..24].copy_from_slice(tile);
                for (v, slot) in actions.iter().map(scale).zip(&mut input[24 + GLOBAL..]) {
                    *slot = v;
                }
                for (sum, v) in plan.iter_mut().zip(self.event.relu::<32>(&input)) {
                    *sum += v;
                }
            }
            let [score] = self.score.affine(&self.joint.relu::<16>(&plan));
            scores.push(score);
        }
        Ok(scores)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_support::TestResult;

    #[test]
    fn frontier_3_matches_the_league_proposal_plan_and_logistics_scores() -> TestResult {
        // Reference values evaluated independently from Industry IX's
        // frontier-3.json. Both plans act on the same patch.
        let model = frontier()?;
        let mut example = Example {
            context: [102; GLOBAL],
            patches: vec![[51; PATCH]],
            events: vec![(0, [0; ACTION]), (0, [153; ACTION])],
            counts: vec![1, 1],
            operations: Vec::new(),
        };
        let check = |scores: Vec<f32>, expected: [f32; 2]| {
            assert_eq!(scores.len(), expected.len());
            for (actual, reference) in scores.into_iter().zip(expected) {
                assert!((actual - reference).abs() < 1e-5, "{actual} vs {reference}");
            }
        };
        check(model.proposals(&example)?, [0.07933162, 0.7864182]);
        check(model.scores(&example)?, [-1.1212866, -0.301502]);
        example.operations = vec![None, Some([0.25; 24])];
        check(model.scores(&example)?, [-1.1212866, -1.1948698]);
        Ok(())
    }
}
