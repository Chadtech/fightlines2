//! Replay inspection is derived from accepted orders and recorded snapshots, never re-simulation.
use crate::{
    combat,
    factory::{self, FactoryDeploymentInput},
    game_log::Archive,
    map::Coordinate,
    player_number::PlayerNumber,
    scenario::{Direction, Unit, UnitId},
    turns::{CoordinateInput, TurnEventKind, TurnResolution, UnitOrderInput},
    unit_order::{ArrivalFacing, Journey, OrderAction, UnitOrder, UnitOrderKind},
};
use juniper::{GraphQLObject, graphql_object};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, GraphQLObject)]
pub struct RecordedUnload {
    destination: Coordinate,
}

#[derive(Clone)]
pub struct RecordedOrder {
    pub unit_id: UnitId,
    pub player_number: PlayerNumber,
    pub kind: UnitOrderKind,
    path: Vec<Coordinate>,
    direction: Option<Direction>,
    target: Option<Coordinate>,
    unloads: Vec<RecordedUnload>,
    stopped_at: Option<Coordinate>,
}

#[graphql_object]
impl RecordedOrder {
    fn unit_id(&self) -> String {
        self.unit_id.to_string()
    }
    fn player_number(&self) -> PlayerNumber {
        self.player_number
    }
    fn kind(&self) -> UnitOrderKind {
        self.kind
    }
    fn path(&self) -> &[Coordinate] {
        &self.path
    }
    fn direction(&self) -> Option<Direction> {
        self.direction
    }
    fn target(&self) -> Option<Coordinate> {
        self.target
    }
    fn unloads(&self) -> &[RecordedUnload] {
        &self.unloads
    }
    fn stopped_at(&self) -> Option<Coordinate> {
        self.stopped_at
    }
}

fn coordinate(input: &CoordinateInput) -> Result<Coordinate, &'static str> {
    Ok(Coordinate::new(
        u16::try_from(input.x).map_err(|_| "invalid recorded x coordinate")?,
        u16::try_from(input.y).map_err(|_| "invalid recorded y coordinate")?,
    ))
}

impl RecordedOrder {
    fn from_input(
        player_number: PlayerNumber,
        input: &UnitOrderInput,
    ) -> Result<Self, &'static str> {
        let unit_id = UnitId::parse(&input.unit_id).ok_or("invalid recorded unit id")?;
        let path = input
            .path
            .iter()
            .map(coordinate)
            .collect::<Result<Vec<_>, _>>()?;
        if path.is_empty() {
            return Err("recorded order has no origin");
        }
        let kind = if input.attack_move == Some(true) {
            UnitOrderKind::AttackMove
        } else if input.ambush == Some(true) {
            UnitOrderKind::Ambush
        } else if input.stand_ground == Some(true) {
            UnitOrderKind::StandGround
        } else if input.sabotage == Some(true) {
            UnitOrderKind::Sabotage
        } else if input.dig_in == Some(true) {
            UnitOrderKind::DigIn
        } else if input.indirect_fire.is_some() {
            UnitOrderKind::IndirectFire
        } else if path.len() > 1 {
            UnitOrderKind::Move
        } else {
            UnitOrderKind::Hold
        };
        let direction = match kind {
            UnitOrderKind::AttackMove | UnitOrderKind::Ambush | UnitOrderKind::StandGround => {
                input.direction
            }
            _ => None,
        };
        let unloads = input
            .unloads
            .iter()
            .flatten()
            .map(|unload| {
                unload
                    .destination_coordinate()
                    .map(|destination| RecordedUnload { destination })
            })
            .collect::<Result<_, _>>()?;
        let mut unloads: Vec<RecordedUnload> = unloads;
        for unload in input.crate_unloads.iter().flatten() {
            unloads.push(RecordedUnload {
                destination: coordinate(&unload.destination)?,
            });
        }
        Ok(Self {
            unit_id,
            player_number,
            kind,
            path,
            direction,
            target: input.indirect_fire.as_ref().map(coordinate).transpose()?,
            unloads,
            stopped_at: None,
        })
    }

    fn from_deployment(
        player_number: PlayerNumber,
        unit_id: UnitId,
        destination: Coordinate,
        input: &FactoryDeploymentInput,
    ) -> Result<Self, &'static str> {
        let order = match &input.path {
            None => None,
            Some(path) => {
                let journey =
                    Journey::from_path(path.iter().map(coordinate).collect::<Result<_, _>>()?)?;
                let action = match input.attack_direction {
                    Some(direction) => OrderAction::AttackMove {
                        journey,
                        facing: ArrivalFacing::Face(direction),
                    },
                    None => match journey {
                        Journey::Stationary(position) => OrderAction::Hold(position),
                        Journey::Moving(route) => OrderAction::Move(route),
                    },
                };
                Some(UnitOrder { unit_id, action })
            }
        };
        let order = factory::normalize_deployment_order(unit_id, destination, order)?;
        Ok(Self {
            unit_id,
            player_number,
            kind: order.kind(),
            path: order.path().to_vec(),
            direction: order.arrival_direction(),
            target: None,
            unloads: Vec::new(),
            stopped_at: None,
        })
    }
}

pub fn orders(archive: &Archive, turn: i32) -> Result<Vec<RecordedOrder>, &'static str> {
    let mut orders = BTreeMap::new();
    let submissions = archive
        .submissions
        .iter()
        .filter(|result| result.turn_number == turn);
    let resolution = submissions
        .clone()
        .find_map(|result| result.resolution.as_ref());
    // The opening frame includes units that deploy successfully, including those
    // that die before turn end. A submitted deployment alone records only intent.
    let opening_units = resolution
        .and_then(|resolution| resolution.frames.first())
        .map_or(&[][..], |frame| frame.units.as_slice());
    for result in submissions {
        for submission in &result.submissions {
            for input in &submission.orders {
                let order = RecordedOrder::from_input(submission.player_number, input)?;
                orders.insert(order.unit_id, order);
            }
            for input in &submission.factory_orders.deployments {
                let unit_id = UnitId::parse(&input.unit_id).ok_or("invalid recorded unit id")?;
                let destination = coordinate(&input.destination)?;
                if opening_units.iter().any(|unit| {
                    unit.unit_id() == unit_id
                        && unit.player_number() == submission.player_number
                        && unit.physical_position(opening_units) == Some(destination)
                }) {
                    let order = RecordedOrder::from_deployment(
                        submission.player_number,
                        unit_id,
                        destination,
                        input,
                    )?;
                    orders.insert(unit_id, order);
                }
            }
        }
    }
    if let Some(resolution) = resolution {
        for order in orders.values_mut().filter(|order| order.path.len() > 1) {
            let actual = resolution
                .events
                .iter()
                .filter(|event| {
                    event.unit_id == order.unit_id
                        && (event.kind == TurnEventKind::Move
                            || event.kind == TurnEventKind::MovementStopped)
                })
                .filter_map(|event| event.path.last())
                .next_back()
                .copied();
            order.stopped_at = actual.filter(|position| Some(position) != order.path.last());
        }
    }
    Ok(orders.into_values().collect())
}

fn inspect_unit(unit: &mut Unit, orders: &[RecordedOrder], fired: &BTreeSet<UnitId>) {
    unit.combat_state = orders
        .iter()
        .find(|order| order.unit_id == unit.unit_id())
        .map(|order| combat::combat_state(unit, order.kind, fired.contains(&unit.unit_id())));
}

/// Theater participants retain their pre-volley resources internally, even with gauges concealed.
/// Inspect them before counting this frame's shots; board units show the state after the volley.
pub fn inspect_resolution(resolution: &mut TurnResolution, orders: &[RecordedOrder]) {
    let mut fired = BTreeSet::new();
    for frame in &mut resolution.frames {
        for loss in &mut frame.losses {
            loss.for_each_unit_mut(&mut |unit| inspect_unit(unit, orders, &fired));
        }
        for shot in &mut frame.shots {
            inspect_unit(&mut shot.attacker, orders, &fired);
            inspect_unit(&mut shot.target, orders, &fired);
        }
        for impact in &mut frame.indirect_impacts {
            if let Some(attacker) = &mut impact.attacker {
                inspect_unit(&mut attacker.unit, orders, &fired);
            }
            if let Some(target) = &mut impact.target {
                inspect_unit(&mut target.unit, orders, &fired);
            }
        }
        fired.extend(frame.shots.iter().map(|shot| shot.attacker.unit_id()));
        fired.extend(frame.indirect_impacts.iter().filter_map(|impact| {
            impact
                .attacker
                .as_ref()
                .map(|attacker| attacker.unit.unit_id())
        }));
        for unit in &mut frame.units {
            inspect_unit(unit, orders, &fired);
        }
    }
}

pub fn conceal_enemy_states(resolution: &mut TurnResolution, player: PlayerNumber) {
    fn conceal(unit: &mut Unit, player: PlayerNumber) {
        if unit.player_number() != player {
            unit.combat_state = None;
        }
    }
    for frame in &mut resolution.frames {
        for loss in &mut frame.losses {
            loss.for_each_unit_mut(&mut |unit| conceal(unit, player));
        }
        for unit in &mut frame.units {
            conceal(unit, player);
        }
        for shot in &mut frame.shots {
            conceal(&mut shot.attacker, player);
            conceal(&mut shot.target, player);
        }
        for impact in &mut frame.indirect_impacts {
            if let Some(attacker) = &mut impact.attacker {
                conceal(&mut attacker.unit, player);
            }
            if let Some(target) = &mut impact.target {
                conceal(&mut target.unit, player);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        combat::{DefenseReadiness, WeaponReadiness},
        game_log::{GameStarted, Submission, SubmissionResult},
        lobby_id::LobbyId,
        map_definition::MapDefinition,
        map_id::MapId,
        scenario::Scenario,
        test_support::{FixtureValue, TestResult},
        turns::Turns,
    };
    use serde_json::json;

    fn scenario() -> TestResult<Scenario> {
        MapDefinition::parse(r#"{
            "width":5,"height":3,"theme":"GreenForest","features":[],"depots":[],
            "units":[
                {"id":1,"position":{"x":1,"y":1},"playerNumber":"Player1","kind":"Infantry","direction":"East"},
                {"id":2,"position":{"x":2,"y":1},"playerNumber":"Player2","kind":"Infantry","direction":"West"}
            ]
        }"#).fixture()?.scenario().fixture()
    }

    #[test]
    fn replay_only_shows_chosen_facing_for_orders_that_use_it() -> TestResult<()> {
        let input: UnitOrderInput = serde_json::from_value(json!({
            "unit_id": "1",
            "path": [{"x": 1, "y": 1}],
            "direction": "East"
        }))?;
        let hold = RecordedOrder::from_input(PlayerNumber::Player1, &input)?;
        assert_eq!(hold.kind, UnitOrderKind::Hold);
        assert_eq!(hold.direction, None);
        let ambush = RecordedOrder::from_input(
            PlayerNumber::Player1,
            &UnitOrderInput {
                ambush: Some(true),
                ..input
            },
        )?;
        assert_eq!(ambush.kind, UnitOrderKind::Ambush);
        assert_eq!(ambush.direction, Some(Direction::East));
        Ok(())
    }

    #[test]
    fn replay_inspects_only_reinforcements_that_deployed() -> TestResult<()> {
        let mut board = MapDefinition::parse(
            r#"{
                "width":8,"height":5,"theme":"GreenForest","features":[],
                "depots":[
                    {"position":{"x":1,"y":1},"kind":"Factory","owner":"Player1"},
                    {"position":{"x":4,"y":1},"kind":"Factory","owner":"Player1"},
                    {"position":{"x":5,"y":2},"kind":"Refinery","owner":"Player1"},
                    {"position":{"x":6,"y":1},"kind":"Factory","owner":"Player2"}
                ],
                "units":[
                    {"id":1,"position":{"x":0,"y":4},"playerNumber":"Player1","kind":"Infantry","direction":"East"},
                    {"id":2,"position":{"x":2,"y":2},"playerNumber":"Player2","kind":"FieldGun","direction":"West"},
                    {"id":3,"position":{"x":4,"y":0},"playerNumber":"Player1","kind":"Truck","direction":null}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        board.factory_units = serde_json::from_value(json!([
            {"id":10, "factory":{"x":1,"y":1}, "kind":"Tank", "turns_left":0},
            {"id":11, "factory":{"x":1,"y":1}, "kind":"Infantry", "turns_left":0},
            {"id":12, "factory":{"x":4,"y":1}, "kind":"Infantry", "turns_left":0},
            {"id":13, "factory":{"x":6,"y":1}, "kind":"Infantry", "turns_left":0},
            {"id":14, "factory":{"x":1,"y":1}, "kind":"Infantry", "turns_left":0},
            {"id":15, "factory":{"x":4,"y":1}, "kind":"Infantry", "turns_left":0},
            {"id":16, "factory":{"x":4,"y":1}, "kind":"Truck", "turns_left":0}
        ]))?;
        let mut archive = Archive {
            started: GameStarted {
                chat: Vec::new(),
                game_id: LobbyId::from_token("01".repeat(16)),
                name: "Reinforcement replay".into(),
                map_type: MapId::default(),
                players: Vec::new(),
                scenario: board.clone(),
                collision_seed: None,
                server_version: "test".into(),
                build_revision: None,
            },
            recorded_at_unix_ms: 0,
            submissions: Vec::new(),
            chat: Vec::new(),
        };
        let red: Submission = serde_json::from_value(json!({
            "player_number":"Player1",
            "orders":[
                {"unit_id":"1", "path":[{"x":0,"y":4}]},
                {"unit_id":"3", "path":[{"x":4,"y":0}]}
            ],
            "factory_orders":{"purchases":[], "deployments":[
                {"unit_id":"10", "destination":{"x":1,"y":2}, "attack_direction":"East",
                 "path":[{"x":1,"y":1},{"x":1,"y":2}]},
                {"unit_id":"11", "destination":{"x":1,"y":0}},
                {"unit_id":"12", "destination":{"x":5,"y":1}},
                {"unit_id":"14", "destination":{"x":1,"y":1}, "path":[{"x":1,"y":1},{"x":0,"y":1}]},
                {"unit_id":"15", "destination":{"x":4,"y":0}},
                {"unit_id":"16", "destination":{"x":4,"y":2},
                 "path":[{"x":4,"y":2},{"x":5,"y":2}], "load_crates":1, "refinery_fuel":64}
            ]}
        }))?;
        let blue: Submission = serde_json::from_value(json!({
            "player_number":"Player2",
            "orders":[{"unit_id":"2", "path":[{"x":2,"y":2}], "ambush":true, "direction":"West"}],
            "factory_orders":{"purchases":[], "deployments":[
                {"unit_id":"13", "destination":{"x":5,"y":1}}
            ]}
        }))?;
        let mut turns = Turns::default();
        for input in [red, blue] {
            turns.submit_with_factories(
                &mut board,
                input.player_number,
                1,
                input.orders.clone(),
                input.factory_orders.clone(),
            )?;
            archive
                .submissions
                .push(SubmissionResult::new(1, vec![input], &board, &turns));
        }

        let orders = orders(&archive, 1)?;
        let tank = UnitId::parse("10").fixture()?;
        assert!(board.units.iter().all(|unit| unit.unit_id() != tank));
        let attack = orders
            .iter()
            .find(|order| order.unit_id == tank)
            .fixture()?;
        assert_eq!(attack.kind, UnitOrderKind::AttackMove);
        assert_eq!(attack.path, [Coordinate::new(1, 2)]);
        assert_eq!(attack.direction, Some(Direction::East));
        assert_eq!(
            orders
                .iter()
                .map(|order| order.unit_id.to_string())
                .collect::<Vec<_>>(),
            ["1", "2", "3", "10", "11", "14", "15", "16"]
        );
        let holding_unit = UnitId::parse("11").fixture()?;
        let hold = orders
            .iter()
            .find(|order| order.unit_id == holding_unit)
            .fixture()?;
        assert_eq!(hold.kind, UnitOrderKind::Hold);
        assert_eq!(hold.path, [Coordinate::new(1, 0)]);
        let moving_unit = UnitId::parse("14").fixture()?;
        let movement = orders
            .iter()
            .find(|order| order.unit_id == moving_unit)
            .fixture()?;
        assert_eq!(movement.kind, UnitOrderKind::Move);
        assert_eq!(
            movement.path,
            [Coordinate::new(1, 1), Coordinate::new(0, 1)]
        );
        assert_eq!(movement.stopped_at, None);
        let truck = UnitId::parse("16").fixture()?;
        let pickup = orders
            .iter()
            .find(|order| order.unit_id == truck)
            .fixture()?;
        assert_eq!(pickup.kind, UnitOrderKind::Move);
        assert_eq!(pickup.path, [Coordinate::new(4, 2), Coordinate::new(5, 2)]);
        assert_eq!(pickup.stopped_at, None);

        let mut resolution = turns.last_resolution.fixture()?;
        inspect_resolution(&mut resolution, &orders);
        let firing_tank = |resolution: &TurnResolution| {
            resolution
                .frames
                .iter()
                .flat_map(|frame| &frame.shots)
                .find(|shot| shot.attacker.unit_id() == tank)
                .and_then(|shot| shot.attacker.combat_state)
        };
        assert_eq!(
            firing_tank(&resolution).fixture()?.weapon,
            WeaponReadiness::CanFire
        );
        conceal_enemy_states(&mut resolution, PlayerNumber::Player2);
        assert!(firing_tank(&resolution).is_none());
        Ok(())
    }

    #[test]
    fn readiness_distinguishes_defense_shots_and_supplies() -> TestResult<()> {
        let mut board = scenario()?;
        let unit = board.units.first_mut().fixture()?;
        for (order, defense, weapon) in [
            (
                UnitOrderKind::Hold,
                DefenseReadiness::Unready,
                WeaponReadiness::NotOrdered,
            ),
            (
                UnitOrderKind::Move,
                DefenseReadiness::Unready,
                WeaponReadiness::NotOrdered,
            ),
            (
                UnitOrderKind::StandGround,
                DefenseReadiness::Ready,
                WeaponReadiness::NotOrdered,
            ),
            (
                UnitOrderKind::Ambush,
                DefenseReadiness::Ready,
                WeaponReadiness::CanFire,
            ),
            (
                UnitOrderKind::AttackMove,
                DefenseReadiness::Ready,
                WeaponReadiness::CanFire,
            ),
        ] {
            let state = combat::combat_state(unit, order, false);
            assert_eq!((state.defense, state.weapon), (defense, weapon));
        }
        let state = combat::combat_state(unit, UnitOrderKind::AttackMove, true);
        assert_eq!(
            (state.defense, state.weapon),
            (DefenseReadiness::Ready, WeaponReadiness::CanFire)
        );
        unit.set_supplies_for_test(unit.supplies().upkeep_per_turn());
        let state = combat::combat_state(unit, UnitOrderKind::AttackMove, false);
        assert_eq!(
            (state.defense, state.weapon),
            (
                DefenseReadiness::Unready,
                WeaponReadiness::InsufficientSupplies
            )
        );
        let state = combat::combat_state(unit, UnitOrderKind::AttackMove, true);
        assert_eq!(
            (state.defense, state.weapon),
            (
                DefenseReadiness::Ready,
                WeaponReadiness::InsufficientSupplies
            )
        );
        Ok(())
    }

    #[test]
    fn inspection_preserves_pre_volley_state_archive_bytes_and_fog() -> TestResult<()> {
        let mut board = scenario()?;
        let mut turns = Turns::default();
        let mut orders = Vec::new();
        for (player, id, x, facing) in [
            (PlayerNumber::Player1, "1", 1, "East"),
            (PlayerNumber::Player2, "2", 2, "West"),
        ] {
            let input: UnitOrderInput = serde_json::from_value(json!({
                "unit_id":id, "path":[{"x":x,"y":1}], "ambush":true, "direction":facing
            }))?;
            orders.push(RecordedOrder::from_input(player, &input)?);
            turns.submit(&mut board, player, 1, vec![input])?;
        }
        let mut resolution = turns.last_resolution.fixture()?;
        let saved = serde_json::to_value(&resolution)?;
        inspect_resolution(&mut resolution, &orders);
        assert_eq!(saved, serde_json::to_value(&resolution)?);
        let volley = resolution
            .frames
            .iter()
            .find(|frame| !frame.shots.is_empty())
            .fixture()?;
        assert_eq!(volley.shots.len(), 2);
        for shot in &volley.shots {
            assert_eq!(
                shot.attacker.combat_state.fixture()?.weapon,
                WeaponReadiness::CanFire
            );
            assert_eq!(
                shot.target.combat_state.fixture()?.defense,
                DefenseReadiness::Ready
            );
        }
        for unit in &volley.units {
            let state = unit.combat_state.fixture()?;
            assert_eq!(
                (state.defense, state.weapon),
                (DefenseReadiness::Ready, WeaponReadiness::AlreadyFired)
            );
        }
        conceal_enemy_states(&mut resolution, PlayerNumber::Player1);
        for frame in &resolution.frames {
            for unit in &frame.units {
                assert_eq!(
                    unit.combat_state.is_some(),
                    unit.player_number() == PlayerNumber::Player1
                );
            }
            for shot in &frame.shots {
                assert_eq!(
                    shot.attacker.combat_state.is_some(),
                    shot.attacker.player_number() == PlayerNumber::Player1
                );
                assert_eq!(
                    shot.target.combat_state.is_some(),
                    shot.target.player_number() == PlayerNumber::Player1
                );
            }
        }
        Ok(())
    }
}
