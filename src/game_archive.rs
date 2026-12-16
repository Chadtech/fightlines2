//! Read-only archives for authenticated Admin or explicitly enabled local DevTools.
pub mod review;
use crate::{
    chat::ChatMessage,
    game::{ArchivedView, GameSnapshot},
    game_log::{Archive, ArchiveSummary, RecordedGame, RecordedPlayer},
    graphql::Context,
    map_id::MapId,
    player::Controller,
    player_number::PlayerNumber,
    server_log,
    turns::GameOutcome,
    visibility::PlayerObservation,
};
use actix_web::web;
use juniper::{FieldError, FieldResult, GraphQLEnum, GraphQLObject, GraphQLUnion, graphql_object};
use std::{fs, io, path::PathBuf, sync::Arc};

pub struct Browser {
    pub directory: PathBuf,
}

pub enum Access {
    Disabled,
    Enabled(Arc<Browser>),
    Admin(Arc<Browser>),
}

impl Access {
    pub fn from_browser(browser: Option<web::Data<Browser>>) -> Self {
        match browser {
            None => Self::Disabled,
            Some(browser) => Self::Enabled(browser.into_inner()),
        }
    }

    fn browser<'a>(&'a self, context: &Context) -> FieldResult<&'a Browser> {
        match self {
            Self::Disabled => {
                Err("logged games are disabled. start the server with --game-logs.".into())
            }
            Self::Enabled(browser) => Ok(browser),
            Self::Admin(browser) => {
                context.require_admin()?;
                Ok(browser)
            }
        }
    }
}

/// A directory basename, distinct from a live LobbyId (which may be reused).
struct ArchiveId(String);

impl ArchiveId {
    fn parse(value: String) -> io::Result<Self> {
        let valid = value.split_once('-').is_some_and(|(id, timestamp)| {
            id.len() == 32
                && id
                    .bytes()
                    .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(&byte))
                && !timestamp.is_empty()
                && timestamp.bytes().all(|byte| byte.is_ascii_digit())
        });
        if !valid {
            return Err(io::Error::other("invalid logged game id"));
        }
        Ok(Self(value))
    }

    fn path_in(&self, roots: &[PathBuf]) -> io::Result<PathBuf> {
        let mut candidates = Vec::new();
        for root in roots {
            let path = root.join(&self.0);
            if path.exists() {
                candidates.push(path);
            }
        }
        if candidates.len() != 1 {
            return Err(io::Error::other("recorded game is missing or ambiguous"));
        }
        let path = candidates.remove(0);
        // Operator-controlled archives still must not follow links outside the root.
        if fs::symlink_metadata(&path)?.file_type().is_symlink() {
            return Err(io::Error::other(
                "logged game directories cannot be symbolic links",
            ));
        }
        Ok(path)
    }

    fn read(&self, browser: &Browser) -> io::Result<Archive> {
        let roots = crate::deployment::storage_roots(&browser.directory, "game-logs")?;
        Archive::read(&self.path_in(&roots)?)
    }
}

#[derive(GraphQLObject)]
#[graphql(context = Context)]
pub struct ArchivePlayer {
    name: String,
    player_number: PlayerNumber,
    controller: Controller,
}

impl From<RecordedPlayer> for ArchivePlayer {
    fn from(player: RecordedPlayer) -> Self {
        Self {
            name: player.name,
            player_number: player.player_number,
            controller: player.controller,
        }
    }
}

#[derive(Clone, Copy)]
pub enum LoggedGameStatus {
    Unfinished,
    PlayerWon(PlayerNumber),
    Draw,
}

#[derive(Clone, Copy, GraphQLEnum)]
enum LoggedGameStatusKind {
    Unfinished,
    PlayerWon,
    Draw,
}

#[graphql_object]
impl LoggedGameStatus {
    fn kind(&self) -> LoggedGameStatusKind {
        match self {
            Self::Unfinished => LoggedGameStatusKind::Unfinished,
            Self::PlayerWon(_) => LoggedGameStatusKind::PlayerWon,
            Self::Draw => LoggedGameStatusKind::Draw,
        }
    }

    fn winner(&self) -> Option<PlayerNumber> {
        match self {
            Self::PlayerWon(player) => Some(*player),
            Self::Unfinished | Self::Draw => None,
        }
    }
}

enum ArchiveChat {
    Loaded(Vec<ChatMessage>),
    OnDemand(PathBuf),
}

pub struct LoggedGame {
    chat: ArchiveChat,
    id: String,
    name: String,
    map_type: MapId,
    started_at: String,
    players: Vec<ArchivePlayer>,
    turn_count: i32,
    status: LoggedGameStatus,
}

impl LoggedGame {
    fn from_summary(id: ArchiveId, summary: ArchiveSummary, chat: ArchiveChat) -> Self {
        let status = match summary.outcome {
            Some(
                GameOutcome::Victory(player)
                | GameOutcome::Resignation(player)
                | GameOutcome::Inactivity(Some(player)),
            ) => LoggedGameStatus::PlayerWon(player),
            Some(GameOutcome::Draw | GameOutcome::Inactivity(None)) => LoggedGameStatus::Draw,
            None => LoggedGameStatus::Unfinished,
        };
        Self {
            chat,
            id: id.0,
            name: summary.game.name,
            map_type: summary.game.map_type,
            started_at: summary.recorded_at_unix_ms.to_string(),
            players: summary
                .game
                .players
                .into_iter()
                .map(ArchivePlayer::from)
                .collect(),
            turn_count: summary.turn_count,
            status,
        }
    }
}

#[graphql_object(context = Context)]
impl LoggedGame {
    fn chat(&self) -> FieldResult<Vec<ChatMessage>> {
        match &self.chat {
            ArchiveChat::Loaded(chat) => Ok(chat.clone()),
            ArchiveChat::OnDemand(path) => Ok(Archive::read(path)?.chat),
        }
    }

    fn id(&self) -> &str {
        &self.id
    }

    fn name(&self) -> &str {
        &self.name
    }

    fn map_type(&self) -> &MapId {
        &self.map_type
    }

    fn started_at(&self) -> &str {
        &self.started_at
    }

    fn players(&self) -> &[ArchivePlayer] {
        &self.players
    }

    fn turn_count(&self) -> i32 {
        self.turn_count
    }

    fn status(&self) -> LoggedGameStatus {
        self.status
    }
}

#[derive(GraphQLObject)]
#[graphql(context = Context)]
pub struct ArchiveReadError {
    id: String,
    message: String,
}

#[derive(GraphQLUnion)]
#[graphql(context = Context)]
pub enum LoggedGameEntry {
    Game(LoggedGame),
    Unreadable(ArchiveReadError),
}

impl LoggedGameEntry {
    fn id(&self) -> &str {
        match self {
            Self::Game(game) => &game.id,
            Self::Unreadable(error) => &error.id,
        }
    }

    fn started_at(&self) -> Option<&str> {
        match self {
            Self::Game(game) => Some(&game.started_at),
            Self::Unreadable(_) => None,
        }
    }
}

fn read_archive_ids(roots: &[PathBuf]) -> io::Result<Vec<ArchiveId>> {
    let mut ids = Vec::new();
    for root in roots {
        for entry in fs::read_dir(root)? {
            let entry = entry?;
            if !entry.file_type()?.is_dir() {
                continue;
            }
            if let Some(name) = entry.file_name().to_str()
                && let Ok(id) = ArchiveId::parse(name.to_owned())
            {
                ids.push(id);
            }
        }
    }
    // Archive basenames end in the start timestamp, independent of the game id.
    ids.sort_by(|left, right| {
        let time = |id: &ArchiveId| {
            id.0.rsplit('-')
                .next()
                .and_then(|time| time.parse::<u128>().ok())
        };
        time(right)
            .cmp(&time(left))
            .then_with(|| left.0.cmp(&right.0))
    });
    Ok(ids)
}

fn archive_list_error(error: io::Error) -> FieldError {
    tracing::error!(event = "game_archive_list_failed", error = %error, "could not list recorded games");
    server_log::internal_error(error)
}

fn read_entry(roots: &[PathBuf], id: ArchiveId) -> LoggedGameEntry {
    let read = || {
        let path = id.path_in(roots)?;
        let summary = ArchiveSummary::read(&path)?;
        Ok::<_, io::Error>((summary, ArchiveChat::OnDemand(path)))
    };
    match read() {
        Ok((summary, chat)) => LoggedGameEntry::Game(LoggedGame::from_summary(id, summary, chat)),
        Err(error) => {
            tracing::error!(event = "game_archive_unreadable", archive_id = %id.0, error = %error, "could not read recorded game");
            LoggedGameEntry::Unreadable(ArchiveReadError {
                id: id.0,
                message: "could not read this recorded game.".into(),
            })
        }
    }
}

pub fn games(context: &Context) -> FieldResult<Vec<LoggedGameEntry>> {
    let browser = context.archives.browser(context)?;
    let roots = crate::deployment::storage_roots(&browser.directory, "game-logs")
        .map_err(archive_list_error)?;
    let mut games: Vec<_> = read_archive_ids(&roots)
        .map_err(archive_list_error)?
        .into_iter()
        .map(|id| read_entry(&roots, id))
        .collect();
    games.sort_by(|left, right| {
        right
            .started_at()
            .map(|time| (time.len(), time))
            .cmp(&left.started_at().map(|time| (time.len(), time)))
            .then_with(|| left.id().cmp(right.id()))
    });
    Ok(games)
}

#[derive(GraphQLObject)]
#[graphql(context = Context)]
pub struct RecordingsPage {
    entries: Vec<LoggedGameEntry>,
    total: i32,
    next_offset: Option<i32>,
    previous_offset: Option<i32>,
}

pub fn recordings(context: &Context, offset: i32) -> FieldResult<RecordingsPage> {
    const PAGE_SIZE: i32 = 20;

    let browser = context.archives.browser(context)?;
    if offset < 0 {
        return Err("recording offset must be nonnegative.".into());
    }
    let roots = crate::deployment::storage_roots(&browser.directory, "game-logs")
        .map_err(archive_list_error)?;
    let ids = read_archive_ids(&roots).map_err(archive_list_error)?;
    let total = ids.len() as i32;
    let next_offset = offset.saturating_add(PAGE_SIZE);
    let last_page_offset = total.saturating_sub(1).max(0) / PAGE_SIZE * PAGE_SIZE;
    Ok(RecordingsPage {
        entries: ids
            .into_iter()
            .skip(offset as usize)
            .take(PAGE_SIZE as usize)
            .map(|id| read_entry(&roots, id))
            .collect(),
        total,
        next_offset: (next_offset < total).then_some(next_offset),
        previous_offset: (offset > 0).then_some((offset - PAGE_SIZE).clamp(0, last_page_offset)),
    })
}

pub fn game(context: &Context, id: String) -> FieldResult<LoggedGame> {
    let browser = context.archives.browser(context)?;
    let id = ArchiveId::parse(id)?;
    let archive = id.read(browser)?;
    let summary = ArchiveSummary {
        turn_count: archive.turn_count(),
        outcome: archive.submissions.last().and_then(|record| record.outcome),
        recorded_at_unix_ms: archive.recorded_at_unix_ms,
        game: RecordedGame {
            name: archive.started.name,
            map_type: archive.started.map_type,
            players: archive.started.players,
        },
    };
    Ok(LoggedGame::from_summary(
        id,
        summary,
        ArchiveChat::Loaded(archive.chat),
    ))
}

pub fn turn(
    context: &Context,
    id: String,
    turn_number: i32,
    player: PlayerNumber,
    fog_of_war: bool,
) -> FieldResult<GameSnapshot> {
    let browser = context.archives.browser(context)?;
    let archive = ArchiveId::parse(id)?.read(browser)?;
    if turn_number < 0 || turn_number > archive.turn_count() {
        return Err("this logged turn does not exist".into());
    }
    let mut view = if fog_of_war {
        ArchivedView::Player(PlayerObservation::new(&archive.started.scenario, player))
    } else {
        ArchivedView::Revealed(None)
    };
    let mut scenario = &archive.started.scenario;
    let mut outcome = None;
    let orders = review::orders(&archive, turn_number)?;
    for submission in &archive.submissions {
        if (submission.resigned_player.is_some()
            || submission.outcome.is_some_and(|outcome| outcome.inactive()))
            && submission.turn_number == turn_number + 1
        {
            outcome = submission.outcome;
        }
        if let Some(resolution) = &submission.resolution {
            if resolution.turn_number > turn_number {
                break;
            }
            let mut resolution = resolution.clone();
            if resolution.turn_number == turn_number {
                review::inspect_resolution(&mut resolution, &orders);
                if fog_of_war {
                    review::conceal_enemy_states(&mut resolution, player);
                }
            }
            match &mut view {
                ArchivedView::Player(observation) => {
                    observation.resolve(&submission.scenario, player, &resolution);
                }
                ArchivedView::Revealed(last_resolution) => {
                    *last_resolution = Some(resolution.clone());
                }
            }
            scenario = &submission.scenario;
            outcome = submission.outcome;
        }
    }
    let mut snapshot = GameSnapshot::archived(
        &archive.started,
        scenario,
        view,
        outcome,
        player,
        turn_number + 1,
    );
    snapshot.set_replay_orders(
        orders
            .into_iter()
            .filter(|order| !fog_of_war || order.player_number == player)
            .collect(),
    );
    Ok(snapshot)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        environment::Environment,
        game_log::{Directory, GameStarted, Submission, SubmissionResult},
        graphql,
        lobby_id::LobbyId,
        map_definition::MapDefinition,
        seed::Seed,
        store::Store,
        test_support::{FixtureValue, TestResult},
        turns::Turns,
    };
    use actix_web::{App, test};
    use serde_json::{Value, json};
    use std::net::SocketAddr;

    #[actix_web::test]
    async fn status_graphql_preserves_winning_player_and_other_states() -> TestResult<()> {
        #[derive(GraphQLObject)]
        struct StatusQuery {
            status: LoggedGameStatus,
        }

        for (status, expected) in [
            (
                LoggedGameStatus::Unfinished,
                json!({ "kind": "UNFINISHED", "winner": null }),
            ),
            (
                LoggedGameStatus::PlayerWon(PlayerNumber::Player1),
                json!({ "kind": "PLAYER_WON", "winner": "PLAYER1" }),
            ),
            (
                LoggedGameStatus::PlayerWon(PlayerNumber::Player2),
                json!({ "kind": "PLAYER_WON", "winner": "PLAYER2" }),
            ),
            (
                LoggedGameStatus::Draw,
                json!({ "kind": "DRAW", "winner": null }),
            ),
        ] {
            let schema = juniper::RootNode::new(
                StatusQuery { status },
                juniper::EmptyMutation::<()>::new(),
                juniper::EmptySubscription::<()>::new(),
            );
            let (data, errors) = juniper::execute_sync(
                "{ status { kind winner } }",
                None,
                &schema,
                &juniper::Variables::new(),
                &(),
            )?;
            assert!(errors.is_empty(), "{errors:?}");
            assert_eq!(serde_json::to_value(data)?["status"], expected);
        }
        Ok(())
    }

    #[actix_web::test]
    async fn access_requires_opt_in() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(Seed::new([0; 32]))))
                .app_data(web::Data::new(graphql::endpoint(Environment::Development)))
                .route("/graphql", web::post().to(graphql::handle)),
        )
        .await;
        let request = test::TestRequest::post()
            .uri("/graphql")
            .peer_addr(SocketAddr::from(([192, 0, 2, 1], 1234)))
            .insert_header(("host", "fightlines.example"))
            .set_json(json!({"query":"{ loggedGamesPage { total } }"}))
            .to_request();
        let result: Value = test::call_and_read_body_json(&app, request).await;
        assert!(
            result["errors"][0]["message"]
                .as_str()
                .fixture()?
                .contains("--game-logs")
        );
        for id in [
            "../private",
            "/tmp/game",
            "abcd-123",
            "00000000000000000000000000000000-../1",
            "server-start-123-456.json",
        ] {
            assert!(ArchiveId::parse(id.into()).is_err());
        }
        Ok(())
    }

    #[actix_web::test]
    async fn remote_replay_preserves_fog_and_survives_a_broken_neighbor() -> TestResult<()> {
        let root = std::env::temp_dir().join(format!(
            "fightlines-archive-ui-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)?
                .as_nanos()
        ));
        let directory = Directory::open(root.clone())?;
        let mut scenario = MapDefinition::parse(r#"{
            "width": 7, "height": 3, "theme": "GreenForest",
            "features": [{"position": {"x": 4, "y": 1}, "terrain": "Forest"}],
            "depots": [{"position":{"x":6,"y":1},"kind":"Supply"}], "units": [
                {"id":1,"position":{"x":0,"y":1},"playerNumber":"Player1","kind":"Infantry","direction":"East"},
                {"id":2,"position":{"x":4,"y":1},"playerNumber":"Player2","kind":"Infantry","direction":"West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let mut log = directory.start(GameStarted {
            chat: Vec::new(),
            game_id: LobbyId::from_token("01".repeat(16)),
            name: "Archive fixture".into(),
            map_type: MapId::default(),
            players: vec![
                RecordedPlayer {
                    player_number: PlayerNumber::Player1,
                    name: "Red".into(),
                    controller: Controller::Human,
                },
                RecordedPlayer {
                    player_number: PlayerNumber::Player2,
                    name: "Blue".into(),
                    controller: Controller::Checkpoint05b,
                },
            ],
            scenario: scenario.clone(),
            collision_seed: None,
            server_version: "test".into(),
            build_revision: None,
        })?;
        let entry = fs::read_dir(&root)?.next().fixture()??;
        let id = entry.file_name().to_str().fixture()?.to_owned();
        directory.record_server_start(Seed::new([42; 32]))?;
        let mut turns = Turns::default();
        for player in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let unit_id = if player == PlayerNumber::Player1 {
                "1"
            } else {
                "2"
            };
            let x = if player == PlayerNumber::Player1 {
                0
            } else {
                4
            };
            let orders = vec![serde_json::from_value(
                json!({ "unit_id": unit_id, "path": [{ "x": x, "y": 1 }] }),
            )?];
            turns
                .submit(&mut scenario, player, 1, orders.clone())
                .fixture()?;
            log.submitted(SubmissionResult::new(
                1,
                vec![Submission {
                    player_number: player,
                    orders,
                    factory_orders: Default::default(),
                }],
                &scenario,
                &turns,
            ))?;
            let archive = Archive::read(&entry.path())?;
            let expected = if player == PlayerNumber::Player1 {
                0
            } else {
                1
            };
            assert_eq!(archive.turn_count(), expected);
            let summary = ArchiveSummary::read(&entry.path())?;
            assert_eq!(summary.turn_count, expected);
        }
        log.chat(&ChatMessage {
            sequence: 1,
            sent_at: "0".into(),
            turn_number: 2,
            sender: "Red".into(),
            player_number: Some(PlayerNumber::Player1),
            text: "good game".into(),
        })?;
        let pending = entry.path().join("00000004.pending");
        fs::write(&pending, b"{")?;
        let broken = root.join(format!("{}-1", "02".repeat(16)));
        fs::create_dir(&broken)?;
        fs::write(broken.join("00000000.json"), b"{")?;
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(Seed::new([0; 32]))))
                .app_data(web::Data::new(graphql::endpoint(Environment::Development)))
                .app_data(web::Data::new(Browser {
                    directory: root.clone(),
                }))
                .route("/graphql", web::post().to(graphql::handle)),
        )
        .await;
        for (turn, player, fog_argument, expected_units) in [
            (0, "PLAYER1", "", 1),
            (0, "PLAYER2", "", 1),
            (1, "PLAYER1", "", 1),
            (1, "PLAYER2", "", 1),
            (0, "PLAYER1", ", fogOfWar: false", 2),
            (0, "PLAYER2", ", fogOfWar: false", 2),
            (1, "PLAYER1", ", fogOfWar: false", 2),
            (1, "PLAYER2", ", fogOfWar: false", 2),
            (1, "PLAYER1", ", fogOfWar: true", 1),
        ] {
            let query = format!(
                r#"{{ loggedGames {{ __typename ... on LoggedGame {{ id name mapType startedAt players {{ name playerNumber controller }} turnCount status {{ kind winner }} }} ... on ArchiveReadError {{ id message }} }} loggedTurn(id: "{id}", turnNumber: {turn}, playerNumber: {player}{fog_argument}) {{ isMember submitted players {{ name playerNumber isAi controller }} visibleTiles {{ x y }} replayOrders {{ unitId kind path {{ x y }} }} scenario {{ units {{ id combatState {{ order defense weapon }} resources {{ supplies {{ current }} }} }} buildings {{ stock {{ current }} }} }} lastResolution {{ turnNumber reports {{ playerNumber }} frames {{ indirectImpacts {{ building {{ kind before {{ current }} after {{ current }} }} }} visibleTiles {{ x y }} units {{ id combatState {{ order defense weapon }} }} buildings {{ stock {{ current }} }} }} }} }} }}"#
            );
            let request = test::TestRequest::post()
                .uri("/graphql")
                .peer_addr(SocketAddr::from(([192, 0, 2, 1], 1234)))
                .insert_header(("host", "fightlines.example"))
                .insert_header(("origin", "https://fightlines.example"))
                .set_json(json!({"query":query}))
                .to_request();
            let result: Value = test::call_and_read_body_json(&app, request).await;
            assert!(result.get("errors").is_none(), "{result}");
            let entries = result["data"]["loggedGames"].as_array().fixture()?;
            assert_eq!(entries.len(), 2);
            let game = entries.first().fixture()?;
            assert_eq!(game["__typename"], "LoggedGame");
            assert_eq!(game["id"], id);
            assert_eq!(game["name"], "Archive fixture");
            assert_eq!(game["mapType"], "supply-point");
            assert_eq!(
                game["players"],
                json!([
                    { "name": "Red", "playerNumber": "PLAYER1", "controller": "HUMAN" },
                    { "name": "Blue", "playerNumber": "PLAYER2", "controller": "AI_CHECKPOINT_05B" },
                ])
            );
            assert_eq!(
                result["data"]["loggedTurn"]["players"],
                json!([
                    { "name": "Red", "playerNumber": "PLAYER1", "isAi": false, "controller": "HUMAN" },
                    { "name": "Blue", "playerNumber": "PLAYER2", "isAi": true, "controller": "AI_CHECKPOINT_05B" },
                ])
            );
            assert!(!game["startedAt"].as_str().fixture()?.is_empty());
            assert_eq!(game["turnCount"], 1);
            assert_eq!(
                game["status"],
                json!({ "kind": "UNFINISHED", "winner": null })
            );
            let error = entries.get(1).fixture()?;
            assert_eq!(error["__typename"], "ArchiveReadError");
            assert_eq!(error["id"], format!("{}-1", "02".repeat(16)));
            assert!(!error["message"].as_str().fixture()?.is_empty());
            assert_eq!(error.as_object().fixture()?.len(), 3);
            assert_eq!(result["data"]["loggedTurn"]["isMember"], false);
            assert_eq!(result["data"]["loggedTurn"]["submitted"], true);
            assert_eq!(
                result["data"]["loggedTurn"]["scenario"]["units"]
                    .as_array()
                    .fixture()?
                    .len(),
                expected_units
            );
            let revealed = expected_units == 2;
            let orders = result["data"]["loggedTurn"]["replayOrders"]
                .as_array()
                .fixture()?;
            assert_eq!(
                orders.len(),
                if turn == 0 {
                    0
                } else if revealed {
                    2
                } else {
                    1
                }
            );
            if turn == 1 {
                assert_eq!(
                    result["data"]["loggedTurn"]["lastResolution"]["reports"],
                    json!([{"playerNumber":player}])
                );
                for order in orders {
                    assert_eq!(order["kind"], "HOLD");
                    if !revealed {
                        assert_eq!(order["unitId"], if player == "PLAYER1" { "1" } else { "2" });
                    }
                }
                for unit in result["data"]["loggedTurn"]["scenario"]["units"]
                    .as_array()
                    .fixture()?
                {
                    assert_eq!(
                        unit["combatState"],
                        json!({"order":"HOLD", "defense":"UNREADY", "weapon":"NOT_ORDERED"})
                    );
                }
            }

            let visible_tiles = result["data"]["loggedTurn"]["visibleTiles"]
                .as_array()
                .fixture()?;
            assert_eq!(visible_tiles.len() == 21, revealed);
            let units = result["data"]["loggedTurn"]["scenario"]["units"]
                .as_array()
                .fixture()?;
            assert!(units.iter().all(|unit| !unit["resources"].is_null()));
            let stock = &result["data"]["loggedTurn"]["scenario"]["buildings"][0]["stock"];
            assert_eq!(stock.is_null(), !revealed && player == "PLAYER1");
            if turn == 1 {
                let frames = result["data"]["loggedTurn"]["lastResolution"]["frames"]
                    .as_array()
                    .fixture()?;
                assert!(frames.len() >= 2);
                assert!(frames.iter().all(|frame| {
                    frame["units"]
                        .as_array()
                        .is_some_and(|units| units.len() == expected_units)
                }));
                assert!(frames.iter().all(|frame| {
                    frame["visibleTiles"]
                        .as_array()
                        .is_some_and(|tiles| (tiles.len() == 21) == revealed)
                }));
                assert!(frames.iter().all(|frame| {
                    frame["buildings"][0]["stock"].is_null() == (!revealed && player == "PLAYER1")
                }));
            }
        }
        fs::remove_file(pending)?;
        turns.end_by_inactivity(Some(PlayerNumber::Player2));
        log.submitted(SubmissionResult::new(2, Vec::new(), &scenario, &turns))?;

        for time in 2..=20 {
            let copy = root.join(format!("{}-{time}", "02".repeat(16)));
            fs::create_dir(&copy)?;
            fs::copy(
                entry.path().join("00000000.json"),
                copy.join("00000000.json"),
            )?;
        }
        let request = test::TestRequest::post()
            .uri("/graphql")
            .set_json(json!({
                "query": "{
                    first: loggedGamesPage {
                        total nextOffset previousOffset
                        entries {
                            ... on LoggedGame { id turnCount status { winner } chat { text } }
                        }
                    }
                    second: loggedGamesPage(offset: 20) {
                        total nextOffset previousOffset
                        entries { ... on ArchiveReadError { id } }
                    }
                }"
            }))
            .to_request();
        let result: Value = test::call_and_read_body_json(&app, request).await;
        assert!(result.get("errors").is_none(), "{result}");
        let first = &result["data"]["first"];
        assert_eq!(first["total"], 21);
        assert_eq!(first["nextOffset"], 20);
        assert!(first["previousOffset"].is_null());
        let entries = first["entries"].as_array().fixture()?;
        assert_eq!(entries.len(), 20);
        assert_eq!(
            entries.first().fixture()?,
            &json!({
                "id": id,
                "turnCount": 1,
                "status": { "winner": "PLAYER2" },
                "chat": [{ "text": "good game" }]
            })
        );
        assert_eq!(
            entries.last().fixture()?["id"],
            format!("{}-2", "02".repeat(16))
        );
        assert_eq!(
            result["data"]["second"],
            json!({
                "total": 21,
                "nextOffset": null,
                "previousOffset": 0,
                "entries": [{ "id": format!("{}-1", "02".repeat(16)) }]
            })
        );

        let request = test::TestRequest::post()
            .uri("/graphql")
            .peer_addr(SocketAddr::from(([127, 0, 0, 1], 1234)))
            .insert_header(("host", "localhost:8080"))
            .set_json(json!({"query": format!(
                r#"{{ loggedGame(id: "{}-1") {{ id name }} }}"#, "02".repeat(16)
            )}))
            .to_request();
        let result: Value = test::call_and_read_body_json(&app, request).await;
        assert!(!result["errors"].as_array().fixture()?.is_empty());
        assert!(result["data"].is_null());
        let original = fs::read(entry.path().join("00000002.json"))?;
        fs::remove_file(entry.path().join("00000001.json"))?;
        assert!(Archive::read(&entry.path()).is_err());
        assert_eq!(fs::read(entry.path().join("00000002.json"))?, original);
        fs::remove_dir_all(root)?;
        Ok(())
    }
}
