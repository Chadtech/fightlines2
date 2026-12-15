//! Position evaluation fitted to simulated games.
mod features;
mod industry_features;
#[cfg(test)]
mod resupply_tests;

use super::{
    EnemyMemory,
    artillery_spotters::{self, ForecastPurpose, PlanningMode},
    industry,
};
use crate::{
    player::IndustryCheckpoint, player_number::PlayerNumber, scenario::Scenario,
    turns::UnitOrderInput, visibility,
};
use features::Territory;
use serde::Deserialize;
use std::sync::OnceLock;

const SCORE_SCALE: f64 = 1400.0;

struct Checkpoint {
    json: &'static str,
    feature_names: &'static [&'static str],
    model: OnceLock<Result<NeuralModel, &'static str>>,
}

// Checkpoint r049-fit-01, paired with the withdrawal reply in the November 24
// tournament follow-up.
static HARD: Checkpoint = Checkpoint {
    json: include_str!("learned/coordinated-resupply.json"),
    feature_names: features::NAMES,
    model: OnceLock::new(),
};

// November 23's replay-feedback run used the shared tactical search before
// the withdrawal reply and the five trailing resupply features were added.
static CHECKPOINT_040: Checkpoint = Checkpoint {
    json: include_str!("learned/checkpoint-040.json"),
    feature_names: features::NAMES.split_at(38).0,
    model: OnceLock::new(),
};

// Generation five's 05h retained the 03f network through 04a and
// changed the factory policy. Its last 12 inputs describe industry.
static CHECKPOINT_05H: Checkpoint = Checkpoint {
    json: include_str!("learned/checkpoint-05h.json"),
    feature_names: industry_features::NAMES,
    model: OnceLock::new(),
};

// Industry League II's 05b retained 04e's network.
static CHECKPOINT_05B: Checkpoint = Checkpoint {
    json: include_str!("learned/checkpoint-05b.json"),
    feature_names: industry_features::NAMES,
    model: OnceLock::new(),
};

#[derive(Deserialize)]
struct NeuralModel {
    feature_names: Vec<String>,
    weights: Vec<f64>,
    intercept: f64,
    hidden: HiddenLayer,
}

#[derive(Deserialize)]
struct HiddenLayer {
    weights: Vec<Vec<f64>>,
    biases: Vec<f64>,
}

impl NeuralModel {
    fn load(checkpoint: &Checkpoint) -> Result<Self, &'static str> {
        let model: Self = serde_json::from_str(checkpoint.json)
            .map_err(|_| "the embedded learned AI model is invalid")?;
        if model.feature_names != checkpoint.feature_names {
            return Err("the learned AI model feature layout is incompatible");
        }

        let hidden_neurons = model.hidden.weights.len();
        if hidden_neurons == 0
            || model.hidden.biases.len() != hidden_neurons
            || model.weights.len() != hidden_neurons
            || model
                .hidden
                .weights
                .iter()
                .any(|weights| weights.len() != checkpoint.feature_names.len())
        {
            return Err("the learned AI model layer dimensions are incompatible");
        }

        let finite_weights_and_biases = model
            .weights
            .iter()
            .chain(&model.hidden.biases)
            .chain(model.hidden.weights.iter().flatten())
            .all(|value| value.is_finite());
        if !model.intercept.is_finite() || !finite_weights_and_biases {
            return Err("the learned AI model contains a non-finite parameter");
        }
        Ok(model)
    }

    fn score<const N: usize>(&self, features: [f64; N]) -> i64 {
        let hidden_score: f64 = self
            .hidden
            .weights
            .iter()
            .zip(&self.hidden.biases)
            .zip(&self.weights)
            .map(|((input_weights, bias), output_weight)| {
                // Each row consumes exactly the feature prefix validated at load.
                let weighted_input: f64 = features
                    .iter()
                    .zip(input_weights)
                    .map(|(feature, weight)| feature * weight)
                    .sum();
                (weighted_input + bias).tanh() * output_weight
            })
            .sum();
        let log_odds = self.intercept + hidden_score;
        ((log_odds / 2.0).tanh() * SCORE_SCALE).round() as i64
    }
}

pub(crate) fn plan(
    scenario: &Scenario,
    player: PlayerNumber,
    enemy: &EnemyMemory,
    turn: i32,
    collision_seed: u64,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    HARD.plan(
        scenario,
        player,
        enemy,
        turn,
        collision_seed,
        PlanningMode::Learned,
    )
}

pub(crate) fn plan_checkpoint_040(
    scenario: &Scenario,
    player: PlayerNumber,
    enemy: &EnemyMemory,
    turn: i32,
    collision_seed: u64,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    CHECKPOINT_040.plan(
        scenario,
        player,
        enemy,
        turn,
        collision_seed,
        PlanningMode::ArtillerySpotters,
    )
}

pub(crate) fn plan_industry(
    scenario: &Scenario,
    player: PlayerNumber,
    enemy: &EnemyMemory,
    turn: i32,
    collision_seed: u64,
    profile: industry::Profile,
) -> Result<Vec<UnitOrderInput>, &'static str> {
    let model = match profile.checkpoint {
        IndustryCheckpoint::Checkpoint05h => &CHECKPOINT_05H,
        IndustryCheckpoint::Checkpoint05b => &CHECKPOINT_05B,
    };
    model.plan(
        scenario,
        player,
        enemy,
        turn,
        collision_seed,
        PlanningMode::Industry(profile),
    )
}

impl Checkpoint {
    fn plan(
        &self,
        scenario: &Scenario,
        player: PlayerNumber,
        enemy: &EnemyMemory,
        turn: i32,
        collision_seed: u64,
        mode: PlanningMode,
    ) -> Result<Vec<UnitOrderInput>, &'static str> {
        let model = self
            .model
            .get_or_init(|| NeuralModel::load(self))
            .as_ref()
            .map_err(|error| *error)?;
        let forecast_turn = turn.saturating_add(1);
        let territory = match mode {
            PlanningMode::ArtillerySpotters | PlanningMode::Learned => Territory::MapHalf,
            PlanningMode::Industry(profile) => match profile.checkpoint {
                IndustryCheckpoint::Checkpoint05h => Territory::MapHalf,
                IndustryCheckpoint::Checkpoint05b => Territory::NearestFactory,
            },
        };
        let score_forecast = |board: &Scenario, contacts, purpose| {
            let visible = visibility::visible_tiles(board, player);
            let tactical = features::values(
                board,
                player,
                &visible,
                contacts,
                forecast_turn,
                purpose,
                territory,
            );
            match mode {
                PlanningMode::ArtillerySpotters | PlanningMode::Learned => model.score(tactical),
                PlanningMode::Industry(_) => {
                    model.score(industry_features::extend(tactical, board, player, &visible))
                }
            }
        };
        artillery_spotters::plan_with_forecast_score(
            scenario,
            player,
            enemy,
            turn,
            collision_seed,
            mode,
            score_forecast,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map::Coordinate,
        map_definition::MapDefinition,
        test_support::{FixtureValue, TestResult},
    };

    #[test]
    fn checkpoint_matches_reference_scores() -> TestResult {
        let model = NeuralModel::load(&HARD)?;
        // Reference scores from the tournament checkpoint.
        assert_eq!(model.score([0.0; features::COUNT]), -1322);
        let mut input = [0.0; features::COUNT];
        let (base, resupply) = input.split_last_chunk_mut::<5>().fixture()?;
        for (index, feature) in base.iter_mut().enumerate() {
            *feature = index as f64 / 100.0;
        }
        *resupply = [1.0, 0.0, 1.0, 0.0, 1.0 / 192.0];
        assert_eq!(model.score(input), -1309);
        Ok(())
    }

    #[test]
    fn checkpoint_040_matches_the_original_38_input_evaluator() -> TestResult {
        let model = NeuralModel::load(&CHECKPOINT_040)?;
        assert_eq!(model.score([0.0; features::COUNT]), -1302);
        let mut input: [f64; features::COUNT] = std::array::from_fn(|index| index as f64 / 100.0);
        assert_eq!(model.score(input), -1278);
        input.get_mut(38..).fixture()?.fill(0.0);
        assert_eq!(model.score(input), -1278);
        Ok(())
    }

    #[test]
    fn checkpoint_05h_matches_the_55_input_league_evaluator() -> TestResult {
        let model = NeuralModel::load(&CHECKPOINT_05H)?;
        let mut input = [0.0; industry_features::COUNT];
        assert_eq!(model.score(input), -745);
        for (index, value) in input.iter_mut().enumerate() {
            *value = index as f64 / 100.0;
        }
        assert_eq!(model.score(input), -563);
        input.get_mut(features::COUNT..).fixture()?.fill(0.0);
        assert_eq!(model.score(input), -779);
        Ok(())
    }

    #[test]
    fn checkpoint_05b_matches_the_55_input_league_evaluator() -> TestResult {
        let model = NeuralModel::load(&CHECKPOINT_05B)?;
        let mut input = [0.0; industry_features::COUNT];
        assert_eq!(model.score(input), -532);
        for (index, value) in input.iter_mut().enumerate() {
            *value = index as f64 / 100.0;
        }
        assert_eq!(model.score(input), -887);
        input.get_mut(features::COUNT..).fixture()?.fill(0.0);
        assert_eq!(model.score(input), -832);
        Ok(())
    }

    #[test]
    fn features_ignore_hidden_units_and_private_enemy_resources() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 16, "height": 4, "theme": "GreenForest", "features": [],
                "depots": [
                    {"kind": "Supply", "position": {"x": 14, "y": 1}}
                ],
                "units": [
                    {
                        "id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1",
                        "kind": "Infantry", "direction": "East"
                    },
                    {
                        "id": 2, "position": {"x": 2, "y": 1}, "playerNumber": "Player2",
                        "kind": "Tank", "direction": "West"
                    },
                    {
                        "id": 3, "position": {"x": 15, "y": 1}, "playerNumber": "Player2",
                        "kind": "FieldGun", "direction": "West"
                    }
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let extract = |board: &Scenario| {
            let player = PlayerNumber::Player1;
            let visible = visibility::visible_tiles(board, player);
            features::values(
                board,
                player,
                &visible,
                0,
                1,
                ForecastPurpose::Resupply,
                Territory::MapHalf,
            )
        };
        let before = extract(&board);
        let visible_enemy = board.units.get_mut(1).fixture()?;
        visible_enemy.take_damage(5);
        visible_enemy.set_fuel_for_test(1);
        visible_enemy.set_supplies_for_test(1);
        board.buildings.first_mut().fixture()?.stock.current = 0;
        board.units.pop().fixture()?;
        let after = extract(&board);
        assert_eq!(after, before);
        assert!(after.iter().all(|feature| feature.is_finite()));

        board
            .units
            .get_mut(1)
            .fixture()?
            .move_to(Coordinate::new(15, 1));
        assert_ne!(extract(&board), after);
        Ok(())
    }
}
