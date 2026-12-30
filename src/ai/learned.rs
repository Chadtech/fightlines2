//! Position evaluation fitted to simulated games.
mod features;
mod industry_features;
#[cfg(test)]
mod resupply_tests;

use super::{
    EnemyMemory,
    artillery_spotters::{self, ForecastPurpose},
    industry,
};
use crate::{player_number::PlayerNumber, scenario::Scenario, turns::UnitOrderInput, visibility};
use serde::Deserialize;
use std::sync::OnceLock;

const SCORE_SCALE: f64 = 1400.0;

// Frontier-3 uses 05d to propose a full turn before ranking alternatives.
static MODEL: OnceLock<Result<NeuralModel, &'static str>> = OnceLock::new();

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
    fn load() -> Result<Self, &'static str> {
        let model: Self = serde_json::from_str(include_str!("learned/05d.json"))
            .map_err(|_| "the embedded learned AI model is invalid")?;
        if model.feature_names != industry_features::NAMES {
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
                .any(|weights| weights.len() != industry_features::NAMES.len())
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
    let profile = industry::Profile::for_game(player, collision_seed);
    let model = MODEL
        .get_or_init(NeuralModel::load)
        .as_ref()
        .map_err(|error| *error)?;
    let forecast_turn = turn.saturating_add(1);
    let score_forecast = |board: &Scenario, contacts, purpose| {
        let visible = visibility::visible_tiles(board, player);
        let tactical = features::values(board, player, &visible, contacts, forecast_turn, purpose);
        model.score(industry_features::extend(tactical, board, player, &visible))
    };
    artillery_spotters::plan_with_forecast_score(
        scenario,
        player,
        enemy,
        turn,
        collision_seed,
        profile,
        score_forecast,
    )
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
    fn checkpoint_05d_matches_the_55_input_league_evaluator() -> TestResult {
        let model = NeuralModel::load()?;
        let mut input = [0.0; industry_features::COUNT];
        assert_eq!(model.score(input), -599);
        for (index, value) in input.iter_mut().enumerate() {
            *value = index as f64 / 100.0;
        }
        assert_eq!(model.score(input), -948);
        input.get_mut(features::COUNT..).fixture()?.fill(0.0);
        assert_eq!(model.score(input), -764);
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
            features::values(board, player, &visible, 0, 1, ForecastPurpose::Resupply)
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
