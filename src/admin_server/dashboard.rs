//! Credential-free read models. They never grant player membership or change activity.
use crate::{
    app_version,
    deployment::DeploymentObservation,
    graphql::Context,
    lobby_id::LobbyId,
    map_id::MapId,
    player::{Controller, Player},
    player_number::PlayerNumber,
    turns::GameOutcome,
};
use juniper::{FieldResult, GraphQLEnum, GraphQLObject};
use serde::{Deserialize, Serialize};
use std::time::Instant;

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum EntryStatus {
    WaitingLobby,
    Planning,
    WaitingForPlayer,
    InactivityWarning,
    Finished,
}

#[derive(Clone, GraphQLObject, Serialize, Deserialize)]
#[serde(from = "DeploymentPlayer", into = "DeploymentPlayer")]
pub struct AdminPlayer {
    name: String,
    controller: Controller,
    player_number: PlayerNumber,
    orders_submitted: bool,
}

#[derive(Serialize, Deserialize)]
struct DeploymentPlayer {
    name: String,
    controller: Controller,
    recorded_controller: Option<Controller>,
    player_number: PlayerNumber,
    orders_submitted: bool,
}

impl From<AdminPlayer> for DeploymentPlayer {
    fn from(player: AdminPlayer) -> Self {
        // A draining v31 dashboard can read the generic AI kind from this field.
        let (controller, recorded_controller) = match player.controller {
            Controller::ArtillerySpotters => (Controller::Ai, Some(player.controller)),
            // Earlier dashboards also decode recorded_controller as an enum.
            Controller::Learned
            | Controller::Checkpoint040
            | Controller::Checkpoint05h
            | Controller::Checkpoint05b => (Controller::Ai, None),
            Controller::Human | Controller::Ai => (player.controller, None),
        };
        Self {
            name: player.name,
            controller,
            recorded_controller,
            player_number: player.player_number,
            orders_submitted: player.orders_submitted,
        }
    }
}

impl From<DeploymentPlayer> for AdminPlayer {
    fn from(player: DeploymentPlayer) -> Self {
        Self {
            name: player.name,
            controller: player.recorded_controller.unwrap_or(player.controller),
            player_number: player.player_number,
            orders_submitted: player.orders_submitted,
        }
    }
}

impl AdminPlayer {
    pub(crate) fn new(player: &Player, orders_submitted: bool) -> Self {
        Self {
            name: player.name.to_string(),
            controller: player.controller.kind(),
            player_number: player.player_number,
            orders_submitted,
        }
    }
}

/// A cached projection, updated while the owning entry is locked. Instants stay
/// internal so elapsed times can continue advancing without acquiring game locks.
#[derive(Clone)]
pub struct EntrySnapshot {
    pub id: LobbyId,
    pub name: String,
    pub map_type: MapId,
    pub status: EntryStatus,
    pub turn_number: Option<i32>,
    pub outcome: Option<GameOutcome>,
    pub players: Vec<AdminPlayer>,
    pub started_at: Option<Instant>,
    pub last_activity: Instant,
    pub warning_deadline: Option<Instant>,
}

#[derive(Clone, GraphQLObject, Serialize, Deserialize)]
pub struct AdminEntry {
    id: String,
    name: String,
    map_type: MapId,
    status: EntryStatus,
    turn_number: Option<i32>,
    outcome: Option<GameOutcome>,
    players: Vec<AdminPlayer>,
    started_seconds_ago: Option<i32>,
    last_activity_seconds_ago: i32,
    warning_seconds_remaining: Option<i32>,
    busy: bool,
}

impl EntrySnapshot {
    pub fn project(self, busy: bool, now: Instant) -> AdminEntry {
        let elapsed = |at| {
            now.saturating_duration_since(at)
                .as_secs()
                .min(i32::MAX as u64) as i32
        };
        AdminEntry {
            id: self.id.to_string(),
            name: self.name,
            map_type: self.map_type,
            status: self.status,
            turn_number: self.turn_number,
            outcome: self.outcome,
            players: self.players,
            started_seconds_ago: self.started_at.map(elapsed),
            last_activity_seconds_ago: elapsed(self.last_activity),
            warning_seconds_remaining: self.warning_deadline.map(|deadline| {
                deadline
                    .saturating_duration_since(now)
                    .as_millis()
                    .div_ceil(1000)
                    .min(i32::MAX as u128) as i32
            }),
            busy,
        }
    }
}

#[derive(GraphQLObject)]
pub struct Dashboard {
    deployments: Vec<DeploymentObservation>,
    server_version: String,
    concurrent_games: i32,
    waiting_lobbies: i32,
    retained_finished_games: i32,
    matchmaking_sms_enabled: bool,
    entries: Vec<AdminEntry>,
}

pub fn get(context: &Context) -> FieldResult<Dashboard> {
    context.require_admin()?;
    let entries = context.store.admin_entries(Instant::now())?;
    let counts = counts(&entries);
    Ok(Dashboard {
        deployments: context
            .store
            .deployment
            .as_ref()
            .map(|deployment| deployment.observations())
            .transpose()?
            .unwrap_or_default(),
        server_version: app_version::current().into(),
        concurrent_games: counts.concurrent_games,
        waiting_lobbies: counts.waiting_lobbies,
        retained_finished_games: counts.retained_finished_games,
        matchmaking_sms_enabled: context.matchmaking_sms.is_some(),
        entries,
    })
}

pub struct Counts {
    pub concurrent_games: i32,
    pub waiting_lobbies: i32,
    pub retained_finished_games: i32,
}

pub fn counts(entries: &[AdminEntry]) -> Counts {
    let waiting = entries
        .iter()
        .filter(|entry| entry.status == EntryStatus::WaitingLobby)
        .count() as i32;
    let finished = entries
        .iter()
        .filter(|entry| entry.status == EntryStatus::Finished)
        .count() as i32;
    Counts {
        concurrent_games: entries.len() as i32 - waiting - finished,
        waiting_lobbies: waiting,
        retained_finished_games: finished,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_support::TestResult;
    use serde_json::json;

    #[test]
    fn deployment_players_keep_status_readable_across_releases() -> TestResult<()> {
        let legacy = json!({
            "name": "Opponent",
            "controller": "Ai",
            "player_number": "Player2",
            "orders_submitted": false
        });
        let mut player: AdminPlayer = serde_json::from_value(legacy)?;
        assert_eq!(player.controller, Controller::Ai);

        player.controller = Controller::ArtillerySpotters;
        let published = serde_json::to_value(&player)?;
        assert_eq!(published["controller"], "Ai");
        let decoded: AdminPlayer = serde_json::from_value(published)?;
        assert_eq!(decoded.controller, Controller::ArtillerySpotters);

        for controller in [
            Controller::Learned,
            Controller::Checkpoint040,
            Controller::Checkpoint05h,
            Controller::Checkpoint05b,
        ] {
            player.controller = controller;
            let published = serde_json::to_value(&player)?;
            assert_eq!(published["controller"], "Ai");
            assert!(published["recorded_controller"].is_null());
        }
        Ok(())
    }
}
