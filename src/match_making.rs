//! Session-owned, first-in-first-out pairing. A ticket identifies one queue visit,
//! so a delayed poll or cancellation cannot alter a later visit.
use crate::{
    deployment::{self, CurrentReleaseLock},
    game::{Game, generate_collision_seed},
    graphql::Context,
    lobby_id::LobbyId,
    lobby_name::LobbyName,
    map_definition::NamedMap,
    map_id::CatalogAccess,
    matchmaking_data::{CodeRequest, MatchmakingChatInput, MatchmakingRoom, MatchmakingTextAlert},
    matchmaking_sms::{self, PhoneNumber, VerificationCode},
    player::{AiOpponent, Player, PlayerController},
    player_name::PlayerName,
    player_number::PlayerNumber,
    server_log,
    session_token::SessionToken,
    store::{GameRegistry, Store},
};
use juniper::{FieldError, FieldResult, GraphQLUnion, graphql_object, graphql_value};
use std::{
    collections::BTreeMap,
    num::NonZeroUsize,
    sync::{Arc, MutexGuard, TryLockError},
    time::{Duration, Instant},
};

const PRESENCE_TIMEOUT: Duration = Duration::from_secs(30);
const GET_READY_DURATION: Duration = Duration::from_secs(16);
const FOLLOW_UP_DELAY: Duration = Duration::from_secs(30);
pub(crate) const ROOM_CLOSED_CODE: &str = "MATCHMAKING_ROOM_CLOSED";

#[derive(Clone, PartialEq, Eq)]
struct Ticket(String);

struct WaitingPlayer {
    session: SessionToken,
    ticket: Ticket,
    name: PlayerName,
    joined_at: Instant,
    last_seen: Instant,
}

#[derive(Clone)]
struct Match {
    ticket: Ticket,
    game_id: LobbyId,
    map: Arc<NamedMap>,
    opponent: PlayerName,
    ready_at: Instant,
}

#[derive(Default)]
pub(crate) struct Queue {
    // A single two-player queue can have at most one unmatched player.
    waiting: Option<WaitingPlayer>,
    matches: BTreeMap<SessionToken, Match>,
    last_game_started: Option<Instant>,
}

/// Each GraphQL variant requires exactly the fields belonging to its queue state.
#[derive(GraphQLUnion)]
#[graphql(name = "MatchMakingSnapshot", context = Context)]
pub enum Snapshot {
    Idle(IdleSnapshot),
    Waiting(WaitingSnapshot),
    Matched(MatchedSnapshot),
}

struct Join {
    snapshot: Snapshot,
    outcome: JoinOutcome,
}

#[derive(Debug, PartialEq, Eq)]
enum JoinOutcome {
    AlreadyJoined,
    StartedWaiting,
    Paired,
}

#[derive(Clone, Copy)]
struct RecentActivity {
    last_game_started: Option<Instant>,
    observed_at: Instant,
}

impl RecentActivity {
    fn seconds_ago(&self) -> Option<i32> {
        self.last_game_started.map(|started| {
            self.observed_at
                .saturating_duration_since(started)
                .as_secs()
                .min(i32::MAX as u64) as i32
        })
    }
}

pub struct IdleSnapshot {
    activity: RecentActivity,
}

#[graphql_object(name = "MatchMakingIdle")]
impl IdleSnapshot {
    fn last_game_started_seconds_ago(&self) -> Option<i32> {
        self.activity.seconds_ago()
    }
}

pub struct WaitingSnapshot {
    ticket: Ticket,
    joined_at: Instant,
    activity: RecentActivity,
}

#[graphql_object(name = "MatchMakingWaiting")]
impl WaitingSnapshot {
    fn ticket(&self) -> &str {
        &self.ticket.0
    }

    fn last_game_started_seconds_ago(&self) -> Option<i32> {
        self.activity.seconds_ago()
    }

    fn waited_milliseconds(&self) -> i32 {
        self.activity
            .observed_at
            .saturating_duration_since(self.joined_at)
            .as_millis()
            .min(i32::MAX as u128) as i32
    }
}

pub struct MatchedSnapshot {
    result: Match,
    activity: RecentActivity,
}

#[graphql_object(name = "MatchMakingMatched", context = Context)]
impl MatchedSnapshot {
    fn ticket(&self) -> &str {
        &self.result.ticket.0
    }

    fn game_id(&self) -> String {
        self.result.game_id.to_string()
    }

    fn map(&self) -> &NamedMap {
        &self.result.map
    }

    fn opponent_name(&self) -> String {
        self.result.opponent.to_string()
    }

    fn ready_remaining_milliseconds(&self) -> i32 {
        self.result
            .ready_at
            .saturating_duration_since(self.activity.observed_at)
            .as_millis()
            .min(i32::MAX as u128) as i32
    }

    fn last_game_started_seconds_ago(&self) -> Option<i32> {
        self.activity.seconds_ago()
    }
}

impl Queue {
    fn handoff_if_unmatched(
        &mut self,
        snapshot: Snapshot,
        draining: bool,
    ) -> FieldResult<Snapshot> {
        match snapshot {
            Snapshot::Matched(_) => Ok(snapshot),
            Snapshot::Idle(_) | Snapshot::Waiting(_) => {
                if draining {
                    self.waiting = None;
                    Err(deployment::draining_error())
                } else {
                    Ok(snapshot)
                }
            }
        }
    }

    pub(crate) fn remove_absent_players(&mut self, now: Instant) {
        if self.waiting.as_ref().is_some_and(|player| {
            now.saturating_duration_since(player.last_seen) >= PRESENCE_TIMEOUT
        }) {
            self.waiting = None;
        }
    }

    pub(crate) fn remove_games(&mut self, removed: &[LobbyId]) {
        self.matches
            .retain(|_, found| !removed.contains(&found.game_id));
    }

    fn snapshot(
        &self,
        session: Option<&SessionToken>,
        ticket: Option<&Ticket>,
        now: Instant,
    ) -> Snapshot {
        let activity = RecentActivity {
            last_game_started: self.last_game_started,
            observed_at: now,
        };
        if let Some(session) = session {
            if let Some(found) = self.matches.get(session)
                && ticket.is_none_or(|ticket| ticket == &found.ticket)
            {
                return Snapshot::Matched(MatchedSnapshot {
                    result: found.clone(),
                    activity,
                });
            }
            if let Some(player) = self
                .waiting
                .iter()
                .find(|player| &player.session == session)
                && ticket.is_none_or(|ticket| ticket == &player.ticket)
            {
                return Snapshot::Waiting(WaitingSnapshot {
                    ticket: player.ticket.clone(),
                    joined_at: player.joined_at,
                    activity,
                });
            }
        }
        Snapshot::Idle(IdleSnapshot { activity })
    }

    /// Only initial loads and explicit joins retire completed match receipts.
    /// Poll/cancel retries still recover the game, even if it just ended.
    fn retire_finished_match(&mut self, store: &Store, session: &SessionToken) -> FieldResult<()> {
        let Some(found) = self.matches.get(session) else {
            return Ok(());
        };
        let finished = match store.entry(&found.game_id)? {
            None => true,
            Some(entry) => match entry.try_lock() {
                Ok(game) => match &*game {
                    GameRegistry::Game(game) => game.has_ended(),
                    _ => true,
                },
                Err(TryLockError::WouldBlock) => false,
                Err(TryLockError::Poisoned(_)) => {
                    tracing::error!(event = "server_state_lock_unavailable", game_id = %found.game_id, "game state lock is poisoned");
                    return Err(server_log::internal_error("the game is unavailable."));
                }
            },
        };
        if finished {
            self.matches.remove(session);
        }
        Ok(())
    }

    fn join(
        &mut self,
        store: &Store,
        session: SessionToken,
        name: PlayerName,
        maps: Vec<NamedMap>,
        now: Instant,
    ) -> FieldResult<Join> {
        self.remove_absent_players(now);
        self.retire_finished_match(store, &session)?;
        if self.matches.contains_key(&session) {
            return Ok(Join {
                snapshot: self.snapshot(Some(&session), None, now),
                outcome: JoinOutcome::AlreadyJoined,
            });
        }
        if let Some(waiting) = self
            .waiting
            .iter_mut()
            .find(|player| player.session == session)
        {
            waiting.last_seen = now;
            return Ok(Join {
                snapshot: self.snapshot(Some(&session), None, now),
                outcome: JoinOutcome::AlreadyJoined,
            });
        }
        if maps.is_empty() {
            return Err("no maps are available for match making.".into());
        }
        let ticket = Ticket(store.next_token()?);
        let outcome = if let Some(opponent) = self.waiting.as_ref() {
            if name.matches(&opponent.name) {
                return Err(
                    "another waiting player has that name. choose a different user name.".into(),
                );
            }
            // Keep the waiting player and both receipts unchanged if recording fails.
            let (found, started) = create_match(
                store,
                maps,
                opponent,
                PlayerController::Human(session.clone()),
                name,
            )?;
            self.matches.insert(
                session.clone(),
                Match {
                    ticket,
                    opponent: opponent.name.clone(),
                    ..found.clone()
                },
            );
            self.matches.insert(opponent.session.clone(), found);
            self.waiting = None;
            self.last_game_started = Some(started);
            JoinOutcome::Paired
        } else {
            self.waiting = Some(WaitingPlayer {
                session: session.clone(),
                ticket,
                name,
                joined_at: now,
                last_seen: now,
            });
            JoinOutcome::StartedWaiting
        };
        Ok(Join {
            snapshot: self.snapshot(Some(&session), None, Instant::now()),
            outcome,
        })
    }

    fn waiting_player(
        &self,
        session: &SessionToken,
        ticket: &Ticket,
    ) -> FieldResult<&WaitingPlayer> {
        self.waiting
            .as_ref()
            .filter(|player| &player.session == session && &player.ticket == ticket)
            .ok_or_else(|| "this matchmaking visit is no longer waiting.".into())
    }

    fn match_ai(
        &mut self,
        store: &Store,
        session: &SessionToken,
        ticket: &Ticket,
        maps: Vec<NamedMap>,
        now: Instant,
    ) -> FieldResult<Snapshot> {
        self.remove_absent_players(now);
        if self
            .matches
            .get(session)
            .is_some_and(|found| &found.ticket == ticket)
        {
            return Ok(self.snapshot(Some(session), Some(ticket), now));
        }
        let player = self.waiting_player(session, ticket)?;
        require_follow_up(player, now)?;
        let name = PlayerName::parse("ai").ok_or("invalid ai opponent name.")?;
        let (found, started) = create_match(
            store,
            maps,
            player,
            PlayerController::Ai(AiOpponent::ArtillerySpotters),
            name,
        )?;
        self.matches.insert(session.clone(), found);
        self.waiting = None;
        self.last_game_started = Some(started);
        Ok(self.snapshot(Some(session), Some(ticket), Instant::now()))
    }

    fn poll(&mut self, session: &SessionToken, ticket: &Ticket, now: Instant) -> Snapshot {
        self.remove_absent_players(now);
        if let Some(player) = self
            .waiting
            .iter_mut()
            .find(|player| &player.session == session && &player.ticket == ticket)
        {
            player.last_seen = now;
        }
        self.snapshot(Some(session), Some(ticket), now)
    }

    fn leave(&mut self, session: &SessionToken, ticket: &Ticket, now: Instant) -> Snapshot {
        self.remove_absent_players(now);
        if self
            .waiting
            .as_ref()
            .is_some_and(|player| &player.session == session && &player.ticket == ticket)
        {
            self.waiting = None;
        }
        self.snapshot(Some(session), Some(ticket), now)
    }
}

fn require_follow_up(player: &WaitingPlayer, now: Instant) -> FieldResult<()> {
    if now.saturating_duration_since(player.joined_at) < FOLLOW_UP_DELAY {
        return Err("this option is available after 30 seconds in matchmaking.".into());
    }
    Ok(())
}

fn create_match(
    store: &Store,
    maps: Vec<NamedMap>,
    player: &WaitingPlayer,
    opponent_controller: PlayerController,
    opponent: PlayerName,
) -> FieldResult<(Match, Instant)> {
    let length = NonZeroUsize::new(maps.len()).ok_or("no maps are available for match making.")?;
    let map = maps
        .into_iter()
        .nth(store.choose_index(length)?)
        .ok_or("the match making map is unavailable.")?;
    let side_count =
        NonZeroUsize::new(PlayerNumber::ALL.len()).ok_or("no player sides are available.")?;
    let side = PlayerNumber::ALL
        .get(store.choose_index(side_count)?)
        .copied()
        .ok_or("the player side is unavailable.")?;
    let id = LobbyId::from_token(store.next_token()?);
    let game = Game::new(
        id.clone(),
        LobbyName::parse(&format!("match making {:.8}", id.to_string()))
            .ok_or("invalid match making name")?,
        map.map_type.clone(),
        player.session.clone(),
        vec![
            Player {
                player_number: side,
                controller: PlayerController::Human(player.session.clone()),
                name: player.name.clone(),
            },
            Player {
                player_number: side.opponent(),
                controller: opponent_controller,
                name: opponent.clone(),
            },
        ],
        map.definition
            .playable_scenario()
            .map_err(|error| error.to_string())?,
        generate_collision_seed()?,
    );
    store.insert_match(id.clone(), game)?;
    let started = Instant::now();
    Ok((
        Match {
            ticket: player.ticket.clone(),
            game_id: id,
            map: Arc::new(map),
            opponent,
            ready_at: started + GET_READY_DURATION,
        },
        started,
    ))
}

fn maps() -> FieldResult<Vec<NamedMap>> {
    // Local editor access never changes the public matchmaking pool.
    let maps = CatalogAccess::Public.catalog().map_err(|error| {
        tracing::error!(event = "match_making_maps_unavailable", error = %error, "could not read match making maps");
        server_log::internal_error("the match making maps are unavailable.")
    })?;
    Ok(maps
        .into_iter()
        .filter(|map| map.definition.match_making)
        .collect())
}

fn queue(context: &Context) -> FieldResult<MutexGuard<'_, Queue>> {
    context.store.match_making.lock().map_err(|_| {
        tracing::error!(
            event = "match_making_unavailable",
            "match making lock is poisoned"
        );
        server_log::internal_error("match making is unavailable.")
    })
}

pub fn get(context: &Context) -> FieldResult<Snapshot> {
    let draining = context.store.is_draining()?;
    let mut queue = queue(context)?;
    let session = context.identity();
    let now = Instant::now();
    queue.remove_absent_players(now);
    if let Some(session) = &session {
        queue.retire_finished_match(&context.store, session)?;
    }
    let snapshot = queue.snapshot(session.as_ref(), None, now);
    queue.handoff_if_unmatched(snapshot, draining)
}

pub fn join(context: &Context, input: &str) -> FieldResult<Snapshot> {
    let session = context.join_identity()?;
    let admission = match context.store.admit_session() {
        Ok(admission) => admission,
        Err(error) => {
            // A retry after a committed pairing must recover its original game,
            // even if cutover happened before the browser received the response.
            if context.store.is_draining()? {
                let recovered = get(context)?;
                context.confirm_player(session);
                return Ok(recovered);
            }
            return Err(error);
        }
    };
    let name = PlayerName::parse(input).ok_or("enter a name between 1 and 40 characters.")?;
    let maps = maps()?;
    let mut queue = queue(context)?;
    let Join { snapshot, outcome } =
        queue.join(&context.store, session.clone(), name, maps, Instant::now())?;
    if let JoinOutcome::StartedWaiting | JoinOutcome::Paired = outcome
        && let Err(error) = context
            .store
            .matchmaking_data
            .player_arrived(&session.matchmaking_key())
    {
        tracing::error!(
            event = "matchmaking_alert_trigger_failed",
            message = error.message(),
            "could not schedule player text alerts"
        );
    }
    drop(queue);
    context.confirm_player(session);
    drop(admission);
    if let JoinOutcome::StartedWaiting = outcome
        && let Some(sms) = &context.matchmaking_sms
    {
        sms.player_waiting();
    }
    Ok(snapshot)
}

pub fn poll(context: &Context, ticket: String) -> FieldResult<Snapshot> {
    let draining = context.store.is_draining()?;
    let session = context.identity().ok_or("join match making first.")?;
    let mut queue = queue(context)?;
    let snapshot = queue.poll(&session, &Ticket(ticket), Instant::now());
    queue.handoff_if_unmatched(snapshot, draining)
}

pub fn leave(context: &Context, ticket: String) -> FieldResult<Snapshot> {
    let session = context.identity().ok_or("join match making first.")?;
    Ok(queue(context)?.leave(&session, &Ticket(ticket), Instant::now()))
}

pub fn match_ai(context: &Context, ticket: String) -> FieldResult<Snapshot> {
    let admission = match context.store.admit_session() {
        Ok(admission) => admission,
        Err(error) => {
            if context.store.is_draining()? {
                return poll(context, ticket);
            }
            return Err(error);
        }
    };
    let session = context.identity().ok_or("join match making first.")?;
    let result = queue(context)?.match_ai(
        &context.store,
        &session,
        &Ticket(ticket),
        maps()?,
        Instant::now(),
    );
    drop(admission);
    result
}

pub fn room(context: &Context, ticket: String) -> FieldResult<MatchmakingRoom> {
    let session = context.identity().ok_or("join match making first.")?;
    let ticket = Ticket(ticket);
    let mut queue = queue(context)?;
    queue.remove_absent_players(Instant::now());
    // The room read may observe a committed match before the queue poll does.
    if queue
        .matches
        .get(&session)
        .is_some_and(|found| found.ticket == ticket)
    {
        return Err(FieldError::new(
            "this matchmaking chat room is closed.",
            graphql_value!({"code": ROOM_CLOSED_CODE}),
        ));
    }
    queue.waiting_player(&session, &ticket)?;
    context.store.matchmaking_data.room(
        &session.matchmaking_key(),
        context.store.matchmaking_alerts.is_some(),
    )
}

pub fn send_chat(context: &Context, input: MatchmakingChatInput) -> FieldResult<MatchmakingRoom> {
    let session = context.identity().ok_or("join match making first.")?;
    with_waiting_player(context, &session, input.ticket.clone(), |player, _| {
        context.store.matchmaking_data.send(
            session.matchmaking_key(),
            &player.name,
            &input,
            context.store.matchmaking_alerts.is_some(),
        )
    })
}

pub fn request_text_alert_code(
    context: &Context,
    ticket: String,
    number: String,
) -> FieldResult<MatchmakingTextAlert> {
    let provider = context
        .store
        .matchmaking_alerts
        .as_ref()
        .ok_or("text alerts are unavailable.")?;
    let session = context.identity().ok_or("join match making first.")?;
    let phone = PhoneNumber::parse(&number)?;
    let code = VerificationCode::generate();
    let digest = code.digest(&session)?;
    let key = session.matchmaking_key();
    let data = &context.store.matchmaking_data;
    // Reserve and send with the same provider key. Cutover waits until
    // an in-progress verification finishes, just as for pending alerts.
    let current_release = match &context.store.deployment {
        Some(deployment) => match deployment.try_lock_current()? {
            CurrentReleaseLock::Held(lock) => Some(lock),
            CurrentReleaseLock::Busy => {
                return Err("matchmaking is updating. try again in a moment.".into());
            }
            CurrentReleaseLock::OtherRelease => return Err(deployment::draining_error()),
        },
        None => None,
    };
    let request = with_waiting_player(context, &session, ticket, |player, now| {
        require_follow_up(player, now)?;
        data.request_code(&key, &phone, &digest)
    })?;
    if let CodeRequest::SendCode = request {
        match provider.send_code(&phone, &code) {
            // The provider might have received the request before the timeout.
            Ok(()) | Err(matchmaking_sms::Error::Transport) => {}
            Err(_) => {
                data.discard_code(&key, &digest)?;
                return Err(
                    "couldn’t send a verification text. check the number or try again later."
                        .into(),
                );
            }
        }
    }
    drop(current_release);
    data.text_alert(Some(&key), true)
}

pub fn confirm_text_alert(context: &Context, code: String) -> FieldResult<MatchmakingTextAlert> {
    if context.store.matchmaking_alerts.is_none() {
        return Err("text alerts are unavailable.".into());
    }
    let session = context.identity().ok_or("join match making first.")?;
    let code = VerificationCode::parse(&code)?;
    context
        .store
        .matchmaking_data
        .confirm_code(&session, &code)?;
    context
        .store
        .matchmaking_data
        .text_alert(Some(&session.matchmaking_key()), true)
}

pub fn text_alert(context: &Context) -> FieldResult<MatchmakingTextAlert> {
    let key = context.identity().map(|session| session.matchmaking_key());
    context
        .store
        .matchmaking_data
        .text_alert(key.as_ref(), context.store.matchmaking_alerts.is_some())
}

pub fn clear_text_alert(context: &Context) -> FieldResult<MatchmakingTextAlert> {
    let session = context.identity().ok_or("join match making first.")?;
    let key = session.matchmaking_key();
    context.store.matchmaking_data.unsubscribe(&key)?;
    context
        .store
        .matchmaking_data
        .text_alert(Some(&key), context.store.matchmaking_alerts.is_some())
}

fn with_waiting_player<T>(
    context: &Context,
    session: &SessionToken,
    ticket: String,
    action: impl FnOnce(&WaitingPlayer, Instant) -> FieldResult<T>,
) -> FieldResult<T> {
    let mut queue = queue(context)?;
    let now = Instant::now();
    queue.remove_absent_players(now);
    let player = queue.waiting_player(session, &Ticket(ticket))?;
    let result = action(player, now);
    drop(queue);
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        environment::Environment,
        game_log::Directory,
        graphql,
        map_definition::MapDefinition,
        map_id::MapId,
        seed::Seed,
        test_support::{FixtureValue, TestResult},
    };
    use actix_web::{App, test as web_test, web};
    use serde_json::{Value, json};
    use std::{
        fs,
        time::{SystemTime, UNIX_EPOCH},
    };

    fn pool() -> TestResult<Vec<NamedMap>> {
        let definition = MapDefinition::parse(r#"{
            "width":2,"height":2,"theme":"GreenForest","features":[],"depots":[],
            "units":[
                {"id":1,"position":{"x":0,"y":0},"playerNumber":"Player1","kind":"Infantry","direction":"East"},
                {"id":2,"position":{"x":1,"y":1},"playerNumber":"Player2","kind":"Infantry","direction":"West"}
            ]
        }"#).map_err(|error| error.to_string())?;
        ["fixture-a", "fixture-b"]
            .into_iter()
            .map(|name| {
                Ok(NamedMap {
                    map_type: MapId::parse(name.into())?,
                    definition: definition.clone(),
                })
            })
            .collect::<TestResult<_>>()
    }

    fn name(value: &str) -> TestResult<PlayerName> {
        PlayerName::parse(value).fixture()
    }

    fn ticket(snapshot: Snapshot) -> TestResult<Ticket> {
        match snapshot {
            Snapshot::Waiting(waiting) => Ok(waiting.ticket),
            _ => Err("expected a waiting player".into()),
        }
    }

    fn game_id(snapshot: Snapshot) -> TestResult<LobbyId> {
        match snapshot {
            Snapshot::Matched(matched) => Ok(matched.result.game_id),
            _ => Err("expected a matched game".into()),
        }
    }

    fn assert_idle(snapshot: Snapshot) -> TestResult {
        match snapshot {
            Snapshot::Idle(_) => Ok(()),
            _ => Err("expected an idle queue".into()),
        }
    }

    #[test]
    fn ai_match_requires_the_wait_and_recovers_the_committed_match() -> TestResult {
        let store = Store::new(Seed::new([26; 32]));
        let mut queue = Queue::default();
        let first = SessionToken::from_token("first".into());
        let now = Instant::now();
        let visit = ticket(
            queue
                .join(&store, first.clone(), name("first")?, pool()?, now)
                .fixture()?
                .snapshot,
        )?;
        let before = now + FOLLOW_UP_DELAY - Duration::from_secs(1);
        queue.poll(&first, &visit, before);
        assert!(
            queue
                .match_ai(&store, &first, &visit, pool()?, before)
                .is_err()
        );
        let after = now + FOLLOW_UP_DELAY;
        let id = game_id(
            queue
                .match_ai(&store, &first, &visit, pool()?, after)
                .fixture()?,
        )?;
        assert!(queue.waiting.is_none());
        assert_eq!(
            queue.matches.get(&first).fixture()?.opponent.to_string(),
            "ai"
        );
        assert_eq!(
            game_id(
                queue
                    .match_ai(&store, &first, &visit, pool()?, after)
                    .fixture()?
            )?,
            id
        );
        assert_eq!(game_id(queue.leave(&first, &visit, after))?, id);
        Ok(())
    }

    #[test]
    fn ready_countdown_is_shared_and_refreshes_and_retries_do_not_restart_it() -> TestResult {
        let store = Store::new(Seed::new([95; 32]));
        let mut queue = Queue::default();
        let first = SessionToken::from_token("first".into());
        let second = SessionToken::from_token("second".into());
        let stranger = SessionToken::from_token("stranger".into());
        let now = Instant::now();
        let first_ticket = ticket(
            queue
                .join(&store, first.clone(), name("first")?, pool()?, now)
                .fixture()?
                .snapshot,
        )?;
        queue
            .join(&store, second.clone(), name("second")?, pool()?, now)
            .fixture()?;
        let receipt = queue.matches.get(&first).fixture()?.clone();
        let other = queue.matches.get(&second).fixture()?;
        assert_eq!(receipt.ready_at, other.ready_at);
        assert!(Arc::ptr_eq(&receipt.map, &other.map));
        assert_eq!(receipt.opponent.to_string(), "second");
        assert_eq!(other.opponent.to_string(), "first");
        assert_eq!(
            game_id(
                queue
                    .match_ai(&store, &first, &first_ticket, pool()?, now)
                    .fixture()?
            )?,
            receipt.game_id
        );
        assert_idle(queue.snapshot(Some(&stranger), None, now))?;
        assert_idle(queue.snapshot(Some(&first), Some(&Ticket("stale".into())), now))?;

        let started = receipt.ready_at - GET_READY_DURATION;
        for (elapsed, expected_remaining) in [(0, 16000), (7, 9000), (16, 0), (30, 0)] {
            let observed_at = started + Duration::from_secs(elapsed);
            // Initial load/refresh and the existing poll/cancel paths share the deadline.
            for snapshot in [
                queue.snapshot(Some(&first), None, observed_at),
                queue.poll(&first, &first_ticket, observed_at),
                queue.leave(&first, &first_ticket, observed_at),
            ] {
                match snapshot {
                    Snapshot::Matched(matched) => {
                        assert_eq!(matched.ready_remaining_milliseconds(), expected_remaining);
                        assert_eq!(matched.result.game_id, receipt.game_id);
                    }
                    _ => return Err("expected the matched countdown to survive a retry".into()),
                }
            }
        }
        queue
            .join(&store, first.clone(), name("first")?, pool()?, started)
            .fixture()?;
        assert_eq!(
            queue.matches.get(&first).fixture()?.ready_at,
            receipt.ready_at
        );
        Ok(())
    }

    #[test]
    fn concurrent_duplicate_joins_create_exactly_one_game_per_pair() -> TestResult {
        let store = Store::new(Seed::new([94; 32]));
        std::thread::scope(|scope| -> TestResult {
            let mut handles = Vec::new();
            for index in 0..8 {
                let store = &store;
                handles.push(scope.spawn(move || -> Result<(), String> {
                    let session = SessionToken::from_token(format!("player-{}", index / 2));
                    let name = PlayerName::parse(&format!("player-{}", index / 2))
                        .ok_or("invalid test name")?;
                    let maps = pool().map_err(|error| error.to_string())?;
                    store
                        .match_making
                        .lock()
                        .map_err(|_| "queue lock unavailable")?
                        .join(store, session, name, maps, Instant::now())
                        .map_err(|error| format!("{error:?}"))?;
                    Ok(())
                }));
            }
            for handle in handles {
                handle.join().fixture()?.fixture()?;
            }
            Ok(())
        })?;
        let queue = store.match_making.lock().fixture()?;
        assert!(queue.waiting.is_none());
        assert_eq!(queue.matches.len(), 4);
        let mut participants = BTreeMap::new();
        for found in queue.matches.values() {
            *participants.entry(found.game_id.clone()).or_insert(0) += 1;
        }
        assert_eq!(participants.len(), 2);
        assert!(participants.values().all(|count| *count == 2));
        Ok(())
    }

    #[test]
    fn presence_tickets_and_cancellation_preserve_later_visits() -> TestResult {
        let store = Store::new(Seed::new([90; 32]));
        let mut queue = Queue::default();
        let session = SessionToken::from_token("first".into());
        let stranger = SessionToken::from_token("stranger".into());
        let now = Instant::now();
        let joined = queue
            .join(&store, session.clone(), name("first")?, pool()?, now)
            .fixture()?;
        assert_eq!(joined.outcome, JoinOutcome::StartedWaiting);
        let first = ticket(joined.snapshot)?;
        let retried = queue
            .join(&store, session.clone(), name("first")?, pool()?, now)
            .fixture()?;
        assert_eq!(retried.outcome, JoinOutcome::AlreadyJoined);
        let duplicate = ticket(retried.snapshot)?;
        assert!(first == duplicate);
        assert!(queue.waiting.is_some());
        assert_idle(queue.leave(&stranger, &first, now))?;
        assert!(queue.waiting.is_some());
        assert_idle(queue.poll(&stranger, &first, now))?;
        let refreshed = now + Duration::from_secs(25);
        queue.poll(&session, &first, refreshed);
        queue.remove_absent_players(now + PRESENCE_TIMEOUT);
        assert!(
            queue.waiting.is_some(),
            "heartbeats keep the player eligible"
        );
        queue.remove_absent_players(refreshed + PRESENCE_TIMEOUT);
        assert!(queue.waiting.is_none());
        assert_idle(queue.poll(&session, &first, refreshed + PRESENCE_TIMEOUT))?;
        let second = ticket(
            queue
                .join(&store, session.clone(), name("first")?, pool()?, now)
                .fixture()?
                .snapshot,
        )?;
        assert!(first != second);
        queue.leave(&session, &first, now);
        assert!(
            queue.waiting.is_some(),
            "a stale cancellation cannot remove a new visit"
        );
        queue.leave(&session, &second, now);
        assert!(queue.waiting.is_none());
        Ok(())
    }

    #[actix_web::test]
    async fn pairing_is_atomic_recovers_retries_and_randomizes_maps_and_sides() -> TestResult {
        let store = web::Data::new(Store::new(Seed::new([91; 32])));
        let app = web_test::init_service(
            App::new()
                .app_data(store.clone())
                .app_data(web::Data::new(graphql::endpoint(Environment::Development)))
                .route("/graphql", web::post().to(graphql::handle)),
        )
        .await;
        let mut queue = Queue::default();
        let mut observed_maps = std::collections::BTreeSet::new();
        let mut observed_sides = std::collections::BTreeSet::new();
        let mut observed_names = std::collections::BTreeSet::new();
        for index in 0..24 {
            let first = SessionToken::from_token(format!("first-{index}"));
            let second = SessionToken::from_token(format!("second-{index}"));
            let now = Instant::now();
            let first_ticket = ticket(
                queue
                    .join(&store, first.clone(), name("first")?, pool()?, now)
                    .fixture()?
                    .snapshot,
            )?;
            let paired = queue
                .join(&store, second.clone(), name("second")?, pool()?, now)
                .fixture()?;
            assert_eq!(paired.outcome, JoinOutcome::Paired);
            let id = game_id(paired.snapshot)?;
            assert_eq!(game_id(queue.poll(&first, &first_ticket, now))?, id);
            assert_eq!(
                game_id(queue.leave(&first, &first_ticket, now))?,
                id,
                "a match wins a cancellation race"
            );
            let retried = queue
                .join(&store, second.clone(), name("second")?, pool()?, now)
                .fixture()?;
            assert_eq!(retried.outcome, JoinOutcome::AlreadyJoined);
            assert_eq!(game_id(retried.snapshot)?, id);
            assert!(queue.waiting.is_none());
            let response = web_test::call_service(&app, web_test::TestRequest::post().uri("/graphql")
                .cookie(first.cookie(Environment::Development))
                .set_json(json!({"query": format!("{{ game(id: {:?}) {{ name mapType players {{ name playerNumber isYou }} }} }}", id.to_string())})).to_request()).await;
            let snapshot: Value = web_test::read_body_json(response).await;
            assert!(snapshot.get("errors").is_none(), "{snapshot}");
            let snapshot = &snapshot["data"]["game"];
            let game_name = snapshot["name"].as_str().fixture()?;
            let id_text = id.to_string();
            assert_eq!(
                game_name,
                format!("match making {}", id_text.get(..8).fixture()?)
            );
            assert!(observed_names.insert(game_name.to_owned()));
            observed_maps.insert(snapshot["mapType"].as_str().fixture()?.to_owned());
            let players = snapshot["players"].as_array().fixture()?;
            assert_eq!(players.len(), 2);
            let own = players
                .iter()
                .find(|player| player["isYou"] == true)
                .fixture()?;
            observed_sides.insert(own["playerNumber"].as_str().fixture()?.to_owned());
            let entry = store.entry(&id).fixture()?.fixture()?;
            let mut entry = entry.lock().fixture()?;
            let game = match &mut *entry {
                GameRegistry::Game(game) => game,
                _ => return Err("expected a game without a lobby".into()),
            };
            assert!(
                game.resign(Some(&SessionToken::from_token("outsider".into())))
                    .is_err()
            );
            game.resign(Some(&first)).fixture()?;
            drop(entry);
            queue.retire_finished_match(&store, &first).fixture()?;
            assert_idle(queue.snapshot(Some(&first), None, now))?;
        }
        assert_eq!(observed_maps.len(), 2);
        assert_eq!(observed_sides.len(), 2);
        assert!(queue.last_game_started.is_some());
        Ok(())
    }

    #[test]
    fn invalid_pool_names_and_failed_recording_leave_the_opponent_waiting() -> TestResult {
        let root = std::env::temp_dir().join(format!(
            "fightlines-match-failure-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        let directory = Directory::open(root.clone())?;
        let store = Store::new(Seed::new([92; 32])).with_game_logs(directory);
        let mut queue = Queue::default();
        let first = SessionToken::from_token("first".into());
        let second = SessionToken::from_token("second".into());
        let now = Instant::now();
        assert!(
            queue
                .join(&store, first.clone(), name("first")?, Vec::new(), now)
                .is_err()
        );
        assert!(queue.waiting.is_none());
        let original = ticket(
            queue
                .join(&store, first.clone(), name("first")?, pool()?, now)
                .fixture()?
                .snapshot,
        )?;
        assert!(
            queue
                .join(&store, second.clone(), name("FIRST")?, pool()?, now)
                .is_err()
        );
        fs::remove_dir_all(&root)?;
        fs::write(&root, "block archive creation")?;
        assert!(
            queue
                .join(&store, second.clone(), name("second")?, pool()?, now)
                .is_err()
        );
        assert!(ticket(queue.snapshot(Some(&first), None, now))? == original);
        assert!(queue.matches.is_empty());
        assert!(queue.last_game_started.is_none());
        fs::remove_file(&root)?;
        Ok(())
    }

    macro_rules! execute {
        ($app:expr, $query:expr, $cookie:expr) => {{
            let mut request=web_test::TestRequest::post().uri("/graphql").set_json(json!({"query":$query}));
            if let Some(cookie)=$cookie {request=request.cookie(cookie);}
            let response=web_test::call_service($app,request.to_request()).await;
            let cookie=response.response().cookies().next().map(|cookie|cookie.into_owned());
            let body:Value=web_test::read_body_json(response).await;
            (body,cookie)
        }};
    }

    #[actix_web::test]
    async fn graphql_pairs_sessions_privately_and_excludes_unmarked_and_draft_maps() -> TestResult {
        let store = web::Data::new(Store::new(Seed::new([93; 32])));
        let app = web_test::init_service(
            App::new()
                .app_data(store.clone())
                .app_data(web::Data::new(graphql::endpoint(Environment::Development)))
                .route("/graphql", web::post().to(graphql::handle)),
        )
        .await;
        let fields = "__typename
            ... on MatchMakingIdle { lastGameStartedSecondsAgo }
            ... on MatchMakingWaiting { ticket lastGameStartedSecondsAgo }
            ... on MatchMakingMatched {
                ticket gameId lastGameStartedSecondsAgo opponentName
                readyRemainingMilliseconds map { mapType thumbnailUrl }
            }";
        let load = format!("{{ matchMaking {{ {fields} }} }}");
        let join =
            |name: &str| format!("mutation {{ joinMatchMaking(name: {name:?}) {{ {fields} }} }}");
        let (idle, first) = execute!(&app, &load, None);
        assert_eq!(
            idle["data"]["matchMaking"],
            json!({"__typename": "MatchMakingIdle", "lastGameStartedSecondsAgo": null}),
            "{idle}"
        );
        let first = first.fixture()?;
        // Both players retry with only the cookie from their initial page load.
        let (joined, _) = execute!(&app, join("First"), Some(first.clone()));
        assert!(joined.get("errors").is_none(), "{joined}");
        let ticket = joined["data"]["joinMatchMaking"]["ticket"]
            .as_str()
            .fixture()?;
        assert_eq!(
            joined["data"]["joinMatchMaking"],
            json!({
                "__typename": "MatchMakingWaiting",
                "ticket": ticket,
                "lastGameStartedSecondsAgo": null
            }),
            "{joined}"
        );
        let (retried, _) = execute!(&app, join("First"), Some(first.clone()));
        assert_eq!(retried["data"]["joinMatchMaking"]["ticket"], ticket);
        let (anonymous, second) = execute!(&app, &load, None);
        assert_eq!(
            anonymous["data"]["matchMaking"],
            idle["data"]["matchMaking"]
        );
        let (recovered, _) = execute!(&app, &load, Some(first.clone()));
        assert_eq!(recovered["data"]["matchMaking"]["ticket"], ticket);
        let room_query =
            format!("{{ matchmakingRoom(ticket: {ticket:?}) {{ messages {{ id }} }} }}");
        let (open_room, _) = execute!(&app, &room_query, Some(first.clone()));
        assert_eq!(open_room["data"]["matchmakingRoom"]["messages"], json!([]));

        let second = second.fixture()?;
        let (paired, _) = execute!(&app, join("Second"), Some(second.clone()));
        assert!(paired.get("errors").is_none(), "{paired}");
        assert_eq!(
            paired["data"]["joinMatchMaking"]["__typename"],
            "MatchMakingMatched"
        );
        assert!(paired["data"]["joinMatchMaking"]["ticket"].is_string());
        assert_eq!(paired["data"]["joinMatchMaking"]["opponentName"], "First");
        let remaining = paired["data"]["joinMatchMaking"]["readyRemainingMilliseconds"]
            .as_i64()
            .fixture()?;
        assert!((1..=16000).contains(&remaining));
        assert!(paired["data"]["joinMatchMaking"]["map"]["thumbnailUrl"].is_string());
        let id = paired["data"]["joinMatchMaking"]["gameId"]
            .as_str()
            .fixture()?;
        let (retried, _) = execute!(&app, join("Second"), Some(second.clone()));
        assert_eq!(retried["data"]["joinMatchMaking"]["gameId"], id);
        assert_eq!(
            retried["data"]["joinMatchMaking"]["ticket"],
            paired["data"]["joinMatchMaking"]["ticket"]
        );
        // The room read can finish after pairing but before the first player's poll.
        let (closed_room, _) = execute!(&app, &room_query, Some(first.clone()));
        assert_eq!(
            closed_room["errors"][0]["extensions"]["code"],
            ROOM_CLOSED_CODE
        );
        assert!(closed_room["data"].is_null(), "{closed_room}");

        let (foreign_visit, _) = execute!(&app, &room_query, Some(second.clone()));
        assert_eq!(
            foreign_visit["errors"][0]["message"],
            "this matchmaking visit is no longer waiting."
        );
        assert!(foreign_visit["errors"][0]["extensions"].is_null());
        assert!(foreign_visit["data"].is_null(), "{foreign_visit}");

        for cookie in [first.clone(), second] {
            let (snapshot, _) = execute!(
                &app,
                format!(
                    "{{ game(id: {id:?}) {{ turnNumber mapType players {{ name playerNumber isYou isAi }} }} }}"
                ),
                Some(cookie)
            );
            assert!(snapshot.get("errors").is_none(), "{snapshot}");
            assert_eq!(snapshot["data"]["game"]["turnNumber"], 1);
            assert_eq!(
                paired["data"]["joinMatchMaking"]["map"]["mapType"],
                snapshot["data"]["game"]["mapType"]
            );
            let map_id = MapId::parse(
                snapshot["data"]["game"]["mapType"]
                    .as_str()
                    .fixture()?
                    .into(),
            )?;
            let definition = CatalogAccess::Public
                .definition(&map_id)
                .map_err(|error| error.to_string())?;
            assert!(definition.match_making);
        }
        let (poll, _) = execute!(
            &app,
            format!("mutation {{ pollMatchMaking(ticket: {ticket:?}) {{ {fields} }} }}"),
            Some(first)
        );
        assert_eq!(poll["data"]["pollMatchMaking"]["gameId"], id);
        assert_eq!(poll["data"]["pollMatchMaking"]["opponentName"], "Second");
        let (activity, _) = execute!(&app, &load, None);
        assert_eq!(
            activity["data"]["matchMaking"]["__typename"],
            "MatchMakingIdle"
        );
        assert!(activity["data"]["matchMaking"].get("gameId").is_none());
        assert!(activity["data"]["matchMaking"].get("ticket").is_none());
        assert!(activity["data"]["matchMaking"]["lastGameStartedSecondsAgo"].is_number());
        Ok(())
    }
}
