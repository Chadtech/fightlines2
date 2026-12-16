//! Private authoritative archives, independent of HTTP and viewer projections.
use crate::{
    app_version,
    chat::ChatMessage,
    lobby_id::LobbyId,
    map_id::MapId,
    player::Controller,
    player_number::PlayerNumber,
    scenario::Scenario,
    seed::Seed,
    storage_budget::{self, Budget, Capacity, Usage},
    turns::{GameOutcome, TurnEventKind, TurnResolution, Turns, UnitOrderInput},
};
use serde::{Deserialize, Serialize};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, BufReader, Write},
    path::{Path, PathBuf},
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};

mod legacy;

const FORMAT_VERSION: u32 = 5;
const MAX_CHAT_STORAGE_BYTES: u64 = 128 * 1024 * 1024;
const MAX_CHAT_STORAGE_ENTRIES: u64 = 32768;

pub struct Directory {
    path: PathBuf,
    chat_budget: Arc<Budget>,
}

pub struct GameLog {
    directory: PathBuf,
    chat_budget: Arc<Budget>,
    next_record: u64,
}

#[derive(Serialize, Deserialize)]
pub struct RecordedPlayer {
    pub player_number: PlayerNumber,
    pub name: String,
    /// This player's control kind, never another player or a browser credential.
    #[serde(alias = "opponent")]
    pub controller: Controller,
}

#[derive(Serialize, Deserialize)]
pub struct GameStarted {
    #[serde(default)]
    pub chat: Vec<ChatMessage>,
    pub game_id: LobbyId,
    pub name: String,
    pub map_type: MapId,
    pub players: Vec<RecordedPlayer>,
    pub scenario: Scenario,
    /// Private movement seed. Archives from before seeded collisions omit it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub collision_seed: Option<u64>,
    pub server_version: String,
    pub build_revision: Option<String>,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct Submission {
    pub player_number: PlayerNumber,
    pub orders: Vec<UnitOrderInput>,
    #[serde(
        default,
        skip_serializing_if = "crate::factory::FactoryOrdersInput::is_empty"
    )]
    pub factory_orders: crate::factory::FactoryOrdersInput,
}

#[derive(Serialize, Deserialize)]
pub struct SubmissionResult {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub resigned_player: Option<PlayerNumber>,
    pub turn_number: i32,
    pub submissions: Vec<Submission>,
    pub scenario: Scenario,
    pub next_turn_number: i32,
    pub submitted_players: Vec<PlayerNumber>,
    pub outcome: Option<GameOutcome>,
    pub resolution: Option<TurnResolution>,
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "kind", content = "data")]
enum Event {
    Started(GameStarted),
    Submitted(SubmissionResult),
    Chat(ChatMessage),
}

#[derive(Serialize, Deserialize)]
struct Record<E = Event> {
    format_version: u32,
    recorded_at_unix_ms: u128,
    event: E,
}

/// Kept separate from game records so archive queries cannot expose the seed.
#[derive(Serialize)]
struct ServerStarted {
    format_version: u32,
    started_at_unix_ms: u128,
    initial_seed: String,
    server_version: &'static str,
    build_revision: Option<&'static str>,
}

fn now() -> io::Result<std::time::Duration> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_err(io::Error::other)
}

impl Directory {
    /// Pregame messages need durable storage before there is a game archive.
    /// The non-archive directory name keeps these journals out of replay lists.
    pub fn start_chat(&self, id: &LobbyId) -> io::Result<GameLog> {
        let id = directory_id(id)?;
        let directory = self.path.join(format!("chat-{id}-{}", now()?.as_nanos()));
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        let reservation = self.chat_budget.reserve(Usage::directory())?;
        builder.create(&directory)?;
        reservation.retain();
        sync_directory(&self.path)?;
        Ok(GameLog {
            directory,
            chat_budget: self.chat_budget.clone(),
            next_record: 0,
        })
    }

    pub fn open(path: PathBuf) -> io::Result<Self> {
        fs::create_dir_all(&path)?;
        // Check actual write access before accepting players, even if it exists.
        let probe = path.join(format!(
            ".probe-{}-{}",
            std::process::id(),
            now()?.as_nanos()
        ));
        private_file(&probe)?.sync_all()?;
        fs::remove_file(probe)?;
        let used = chat_storage_usage(&path)?;
        Ok(Self {
            path,
            chat_budget: Arc::new(Budget::new(
                Capacity {
                    bytes: MAX_CHAT_STORAGE_BYTES,
                    entries: MAX_CHAT_STORAGE_ENTRIES,
                },
                used,
            )),
        })
    }

    pub fn record_server_start(&self, seed: Seed) -> io::Result<PathBuf> {
        let started_at = now()?;
        // Root-level files are not game directories and are never browsed.
        let path = self.path.join(format!(
            "server-start-{}-{}.json",
            started_at.as_nanos(),
            std::process::id()
        ));
        let record = ServerStarted {
            format_version: FORMAT_VERSION,
            started_at_unix_ms: started_at.as_millis(),
            initial_seed: seed.to_hex(),
            server_version: app_version::current(),
            build_revision: option_env!("FIGHTLINES_BUILD_REVISION"),
        };
        let mut bytes = serde_json::to_vec_pretty(&record)?;
        bytes.push(b'\n');
        let mut file = private_file(&path)?;
        let mut write = || -> io::Result<()> {
            file.write_all(&bytes)?;
            file.sync_all()?;
            sync_directory(&self.path)
        };
        let result = write();
        drop(file);
        if let Err(error) = result {
            if let Err(cleanup) = fs::remove_file(&path) {
                tracing::error!(event = "server_start_cleanup_failed", error = %cleanup, "could not clean up server-start record");
            }
            return Err(error);
        }
        Ok(path)
    }

    pub fn start(&self, started: GameStarted) -> io::Result<GameLog> {
        // A fresh directory prevents overwrites even when a seed/ID is reused.
        let id = directory_id(&started.game_id)?;
        let directory = self.path.join(format!("{id}-{}", now()?.as_nanos()));
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        builder.create(&directory)?;
        sync_directory(&self.path)?;
        let mut log = GameLog {
            directory,
            chat_budget: self.chat_budget.clone(),
            next_record: 0,
        };
        if let Err(error) = log.record(Event::Started(started)) {
            if let Err(cleanup) = fs::remove_dir(&log.directory) {
                tracing::error!(event = "game_archive_cleanup_failed", error = %cleanup, "could not clean up game archive directory");
            }
            return Err(error);
        }
        Ok(log)
    }
}

// Prepay a second copy for the lobby transcript embedded when its game starts.
// Original chat journals remain on disk, so startup can reconstruct this budget
// without charging turn snapshots or changing the archive format.
fn chat_record_charge(bytes: u64) -> Usage {
    let mut charge = Usage::file(bytes);
    charge.add(Usage::file(bytes));
    charge
}

#[derive(Deserialize)]
struct StoredRecordKind {
    event: StoredEventKind,
}

#[derive(Deserialize)]
struct StoredEventKind {
    kind: StoredKind,
    data: StoredChatCopy,
}

#[derive(Deserialize)]
enum StoredKind {
    Started,
    Submitted,
    Chat,
}

#[derive(Deserialize)]
struct StoredChatCopy {
    #[serde(default)]
    chat: Vec<ChatMessage>,
}

fn chat_storage_usage(path: &Path) -> io::Result<Usage> {
    storage_budget::scan(path, &|path, metadata| {
        if metadata.is_dir() {
            return Ok(
                if path
                    .file_name()
                    .is_some_and(|name| name.to_string_lossy().starts_with("chat-"))
                {
                    Usage::directory()
                } else {
                    Usage::default()
                },
            );
        }
        if path
            .file_name()
            .is_some_and(|name| name.to_string_lossy().starts_with("server-start-"))
        {
            return Ok(Usage::default());
        }
        // Ignore the large snapshot fields while reading only the event kind.
        // Count malformed/interrupted files conservatively rather than disabling
        // gameplay or allowing an unaccounted file to reset the chat budget.
        let record =
            serde_json::from_reader::<_, StoredRecordKind>(BufReader::new(File::open(path)?));
        let charge = match record {
            Ok(record) => match record.event.kind {
                StoredKind::Started => {
                    let mut copies = Usage::default();
                    for message in record.event.data.chat {
                        // Include copies even if an operator removed the original journal.
                        copies.add(Usage::file(
                            serde_json::to_vec_pretty(&message)?.len() as u64 + 256,
                        ));
                    }
                    copies
                }
                StoredKind::Submitted => Usage::default(),
                StoredKind::Chat => chat_record_charge(metadata.len()),
            },
            Err(_) => chat_record_charge(metadata.len()),
        };
        Ok(charge)
    })
}

fn directory_id(id: &LobbyId) -> io::Result<String> {
    let id = id.to_string();
    if id.len() != 32 || !id.bytes().all(|byte| byte.is_ascii_hexdigit()) {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid game log ID",
        ));
    }
    Ok(id)
}

fn private_file(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path)
}

fn sync_directory(directory: &Path) -> io::Result<()> {
    #[cfg(unix)]
    File::open(directory)?.sync_all()?;
    Ok(())
}

impl GameLog {
    pub fn chat(&mut self, message: &ChatMessage) -> io::Result<()> {
        self.record(Event::Chat(message.clone()))
    }

    pub fn submitted(&mut self, result: SubmissionResult) -> io::Result<()> {
        self.record(Event::Submitted(result))
    }

    fn record(&mut self, event: Event) -> io::Result<()> {
        let is_chat = match &event {
            Event::Chat(_) => true,
            Event::Started(_) | Event::Submitted(_) => false,
        };
        let record = Record {
            format_version: FORMAT_VERSION,
            recorded_at_unix_ms: now()?.as_millis(),
            event,
        };
        // Serialize before touching disk. Incomplete writes never become records.
        let mut bytes = serde_json::to_vec_pretty(&record)?;
        bytes.push(b'\n');
        let reservation = if is_chat {
            Some(
                self.chat_budget
                    .reserve(chat_record_charge(bytes.len() as u64))?,
            )
        } else {
            None
        };
        let destination = self.directory.join(format!("{:08}.json", self.next_record));
        let temporary = self
            .directory
            .join(format!("{:08}.pending", self.next_record));
        let write = || -> io::Result<()> {
            let mut file = private_file(&temporary)?;
            file.write_all(&bytes)?;
            file.sync_all()?;
            // Publish atomically without replacing an existing record.
            fs::hard_link(&temporary, &destination)?;
            if let Err(error) = sync_directory(&self.directory) {
                // Do not leave a published transition after reporting failure.
                if let Err(cleanup) = fs::remove_file(&destination) {
                    tracing::error!(event = "game_archive_rollback_failed", error = %cleanup, "could not roll back game archive publication");
                }
                return Err(error);
            }
            Ok(())
        };
        let result = write();
        if let Err(error) = fs::remove_file(&temporary)
            && error.kind() != io::ErrorKind::NotFound
        {
            tracing::error!(event = "game_archive_temporary_cleanup_failed", error = %error, "could not clean up temporary game archive file");
        }
        if let Some(reservation) = reservation
            && (destination.exists() || temporary.exists())
        {
            reservation.retain();
        }
        result?;
        self.next_record += 1;
        Ok(())
    }
}

impl SubmissionResult {
    pub fn new(
        turn_number: i32,
        submissions: Vec<Submission>,
        scenario: &Scenario,
        turns: &Turns,
    ) -> Self {
        Self {
            resigned_player: None,
            turn_number,
            submissions,
            scenario: scenario.clone(),
            next_turn_number: turns.number,
            submitted_players: submitted_players(turns),
            outcome: turns.outcome,
            resolution: if turns.number != turn_number {
                turns.last_resolution.clone()
            } else {
                None
            },
        }
    }
}

fn submitted_players(turns: &Turns) -> Vec<PlayerNumber> {
    PlayerNumber::ALL
        .into_iter()
        .filter(|player| turns.accepted_plan(*player).is_some())
        .collect()
}

/// A published archive is a contiguous prefix; pending files are never read.
fn record_paths(directory: &Path) -> io::Result<Vec<PathBuf>> {
    let mut paths = fs::read_dir(directory)?
        .map(|entry| entry.map(|entry| entry.path()))
        .collect::<io::Result<Vec<_>>>()?;
    paths.retain(|path| {
        path.extension()
            .is_some_and(|extension| extension == "json")
    });
    paths.sort();
    for (index, path) in paths.iter().enumerate() {
        let expected = format!("{index:08}.json");
        if path.file_name().and_then(|name| name.to_str()) != Some(&expected) {
            return Err(io::Error::other(format!(
                "missing or unexpected record at {expected}"
            )));
        }
    }
    Ok(paths)
}

impl<E> Record<E> {
    fn check_version(self) -> io::Result<Self> {
        if !(1..=FORMAT_VERSION).contains(&self.format_version) {
            return Err(io::Error::other(format!(
                "unsupported game log version {}",
                self.format_version
            )));
        }
        Ok(self)
    }
}

fn records(directory: &Path) -> io::Result<Vec<Record>> {
    let paths = record_paths(directory)?;
    let mut records = Vec::with_capacity(paths.len());
    for (index, path) in paths.into_iter().enumerate() {
        let record: Record = serde_json::from_reader(BufReader::new(File::open(&path)?))
            .map_err(|error| io::Error::other(format!("{index:08}.json: {error}")))?;
        let mut record = record.check_version()?;
        if record.format_version == 1
            && let Event::Submitted(submitted) = &mut record.event
            && let Some(resolution) = &mut submitted.resolution
        {
            legacy::restore_losses(resolution);
        }
        records.push(record);
    }
    Ok(records)
}

#[derive(Deserialize)]
pub struct RecordedGame {
    pub name: String,
    pub map_type: MapId,
    pub players: Vec<RecordedPlayer>,
}

#[derive(Deserialize)]
struct RecordedProgress {
    next_turn_number: i32,
    outcome: Option<GameOutcome>,
}

#[derive(Deserialize)]
#[serde(tag = "kind", content = "data")]
enum SummaryEvent {
    Started(RecordedGame),
    Submitted(RecordedProgress),
    Chat(serde::de::IgnoredAny),
}

pub struct ArchiveSummary {
    pub game: RecordedGame,
    pub recorded_at_unix_ms: u128,
    pub turn_count: i32,
    pub outcome: Option<GameOutcome>,
}

impl ArchiveSummary {
    pub fn read(directory: &Path) -> io::Result<Self> {
        let paths = record_paths(directory)?;
        let (first, remaining) = paths
            .split_first()
            .ok_or_else(|| io::Error::other("game log has no Started record"))?;
        let first = summary_record(first)?;
        let SummaryEvent::Started(game) = first.event else {
            return Err(io::Error::other("game log must begin with Started"));
        };
        let mut summary = Self {
            game,
            recorded_at_unix_ms: first.recorded_at_unix_ms,
            turn_count: 0,
            outcome: None,
        };
        // The most recent submission already records the next turn and outcome.
        // Chat does not change either, and opening replay validates the full log.
        for path in remaining.iter().rev() {
            match summary_record(path)?.event {
                SummaryEvent::Submitted(progress) => {
                    summary.turn_count = progress
                        .next_turn_number
                        .checked_sub(1)
                        .filter(|turn| *turn >= 0)
                        .ok_or_else(|| io::Error::other("invalid recorded next turn"))?;
                    summary.outcome = progress.outcome;
                    break;
                }
                SummaryEvent::Chat(_) => {}
                SummaryEvent::Started(_) => {
                    return Err(io::Error::other("unexpected Started record"));
                }
            }
        }
        Ok(summary)
    }
}

fn summary_record(path: &Path) -> io::Result<Record<SummaryEvent>> {
    let record: Record<SummaryEvent> = serde_json::from_slice(&fs::read(path)?)
        .map_err(|error| io::Error::other(format!("{}: {error}", path.display())))?;
    record.check_version()
}

pub struct Archive {
    pub started: GameStarted,
    pub recorded_at_unix_ms: u128,
    pub submissions: Vec<SubmissionResult>,
    pub chat: Vec<ChatMessage>,
}

impl Archive {
    pub fn read(directory: &Path) -> io::Result<Self> {
        let mut records = records(directory)?.into_iter();
        let first = records
            .next()
            .ok_or_else(|| io::Error::other("game log has no Started record"))?;
        let Event::Started(started) = first.event else {
            return Err(io::Error::other("game log must begin with Started"));
        };
        let mut chat = started.chat.clone();
        for (index, message) in chat.iter().enumerate() {
            if message.sequence as usize != index + 1 || message.turn_number != 0 {
                return Err(io::Error::other("invalid lobby chat sequence"));
            }
        }
        let mut submissions = Vec::new();
        let mut next_turn = 1;
        for record in records {
            let submitted = match record.event {
                Event::Chat(message) => {
                    if message.sequence as usize != chat.len() + 1
                        || message.turn_number != next_turn
                    {
                        return Err(io::Error::other("invalid chat sequence"));
                    }
                    chat.push(message);
                    continue;
                }
                Event::Submitted(submitted) => submitted,
                Event::Started(_) => return Err(io::Error::other("unexpected Started record")),
            };
            if (submitted.submissions.is_empty()
                && submitted.resigned_player.is_none()
                && !submitted.outcome.is_some_and(|outcome| outcome.inactive()))
                || submitted.turn_number != next_turn
            {
                return Err(io::Error::other("invalid submission sequence"));
            }
            match &submitted.resolution {
                Some(resolution)
                    if resolution.turn_number == next_turn
                        && submitted.next_turn_number == next_turn + 1 =>
                {
                    next_turn += 1
                }
                None if submitted.next_turn_number == next_turn => {}
                _ => return Err(io::Error::other("invalid recorded turn resolution")),
            }
            submissions.push(submitted);
        }
        Ok(Self {
            started,
            recorded_at_unix_ms: first.recorded_at_unix_ms,
            submissions,
            chat,
        })
    }

    pub fn turn_count(&self) -> i32 {
        self.submissions
            .iter()
            .filter(|submission| submission.resolution.is_some())
            .count() as i32
    }
}

/// Re-run captured orders using the current engine. Compare every authoritative
/// board, pending status, outcome and playback frame, without re-running the AI.
/// The verifier requires a recorded collision seed. Browser playback uses saved frames.
pub fn replay(directory: &Path) -> io::Result<String> {
    let mut records = records(directory)?.into_iter().enumerate();
    let (_, first) = records
        .next()
        .ok_or_else(|| io::Error::other("game log has no Started record"))?;
    let Event::Started(started) = first.event else {
        return Err(io::Error::other("game log must begin with Started"));
    };
    let collision_seed = started.collision_seed.ok_or_else(|| {
        io::Error::new(
            io::ErrorKind::Unsupported,
            "game log has no recorded collision seed. View the saved game in the browser.",
        )
    })?;
    // Version 40 recorded city payments in purses before turn reports gained income.
    let reports_predate_city_income = started.server_version == "40";
    let mut scenario = started.scenario;
    let mut turns = Turns::new(1, collision_seed);
    let mut count = 0;
    for (index, record) in records {
        let path = directory.join(format!("{index:08}.json"));
        match record.event {
            Event::Submitted(mut submitted) => {
                if submitted.submissions.is_empty()
                    && submitted.resigned_player.is_none()
                    && !submitted.outcome.is_some_and(|outcome| outcome.inactive())
                {
                    return Err(io::Error::other("submission record has no orders"));
                }
                for submission in &submitted.submissions {
                    turns
                        .submit_with_factories(
                            &mut scenario,
                            submission.player_number,
                            submitted.turn_number,
                            submission.orders.clone(),
                            submission.factory_orders.clone(),
                        )
                        .map_err(|error| {
                            io::Error::other(format!("{}: {error}", path.display()))
                        })?;
                }
                // Crates in older games were ready as soon as their purchase
                // turn resolved. Preserve that stock for subsequent pickups.
                if record.format_version < 5 && submitted.resolution.is_some() {
                    for stock in &mut scenario.factory_crates {
                        for _ in stock.turns_left.drain(..) {
                            stock.count = stock.count.saturating_add(1);
                        }
                    }
                }
                if let Some(player) = submitted.resigned_player {
                    turns.resign(player);
                }
                if let Some(GameOutcome::Inactivity(winner)) = submitted.outcome {
                    turns.end_by_inactivity(winner);
                }
                let mut actual = SubmissionResult::new(
                    submitted.turn_number,
                    submitted.submissions.clone(),
                    &scenario,
                    &turns,
                );
                actual.resigned_player = submitted.resigned_player;
                if reports_predate_city_income && let Some(resolution) = &mut actual.resolution {
                    for report in &mut resolution.reports {
                        report.income_earned = None;
                    }
                }
                // Earlier logs omitted attempts from the ordered events but
                // still recorded successful sabotage in the playback frames.
                if record.format_version < 4
                    && let Some(resolution) = &mut actual.resolution
                {
                    resolution
                        .events
                        .retain(|event| event.kind != TurnEventKind::Sabotage);
                }
                // Version one never recorded loss payloads. Verify all its original
                // authoritative fields without comparing compatibility-only portraits.
                if record.format_version == 1 {
                    for result in [&mut actual, &mut submitted] {
                        if let Some(resolution) = &mut result.resolution {
                            for frame in &mut resolution.frames {
                                frame.losses.clear();
                            }
                        }
                    }
                }
                // Older records omit presentation cues. Verify the underlying
                // movement, damage, and health independently of those cues.
                for result in [&mut actual, &mut submitted] {
                    if let Some(resolution) = &mut result.resolution {
                        for frame in &mut resolution.frames {
                            frame.collisions.clear();
                            for unit in &mut frame.units {
                                unit.combat_facing = None;
                            }
                            for shot in &mut frame.shots {
                                shot.flank_bonus = false;
                                shot.ambush_bonus = Default::default();
                            }
                        }
                    }
                }
                if serde_json::to_value(&actual)? != serde_json::to_value(&submitted)? {
                    return Err(io::Error::other(format!(
                        "{}: replay differs from recorded turn {}",
                        path.display(),
                        submitted.turn_number
                    )));
                }
                count += 1;
            }
            Event::Started(_) => return Err(io::Error::other("unexpected Started record")),
            // Conversation events are not simulation inputs.
            Event::Chat(_) => {}
        }
    }
    Ok(format!(
        "Verified {count} submission records; next turn {}, outcome {:?}.",
        turns.number, turns.outcome
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map::Coordinate,
        map_definition::MapDefinition,
        test_support::{FixtureValue, TestResult},
    };
    use serde_json::json;

    #[test]
    fn chat_budget_is_durable_and_does_not_block_game_records() -> TestResult<()> {
        let root = std::env::temp_dir().join(format!(
            "fightlines-chat-budget-{}-{}",
            std::process::id(),
            now()?.as_nanos()
        ));
        let mut directory = Directory::open(root.clone())?;
        directory.chat_budget = Arc::new(Budget::new(
            Capacity {
                bytes: 20480,
                entries: 3,
            },
            Usage::default(),
        ));
        let id = LobbyId::from_token("1".repeat(32));
        let message = ChatMessage {
            sequence: 1,
            sent_at: "1".into(),
            turn_number: 0,
            sender: "visitor".into(),
            player_number: None,
            text: "hello".into(),
        };
        let mut log = directory.start_chat(&id)?;
        // A failed write does not consume the reserved message capacity.
        let offline = root.join("offline");
        fs::rename(&log.directory, &offline)?;
        assert!(log.chat(&message).is_err());
        fs::rename(&offline, &log.directory)?;
        log.chat(&message)?;
        assert_eq!(
            log.chat(&message).err().fixture()?.kind(),
            io::ErrorKind::StorageFull
        );
        assert_eq!(log.next_record, 1);
        assert_eq!(fs::read_dir(&log.directory)?.count(), 1);

        let mut reopened = Directory::open(root.clone())?;
        reopened.chat_budget = Arc::new(Budget::new(
            Capacity {
                bytes: 20480,
                entries: 3,
            },
            chat_storage_usage(&root)?,
        ));
        assert_eq!(
            reopened
                .start_chat(&LobbyId::from_token("2".repeat(32)))
                .err()
                .fixture()?
                .kind(),
            io::ErrorKind::StorageFull
        );
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut game_log = reopened.start(GameStarted {
            chat: vec![message],
            game_id: id,
            name: "budget test".into(),
            map_type: MapId::parse("supply-point".into()).fixture()?,
            players: Vec::new(),
            scenario: scenario.clone(),
            collision_seed: Some(0),
            server_version: app_version::current().into(),
            build_revision: None,
        })?;
        game_log.record(Event::Submitted(SubmissionResult::new(
            1,
            Vec::new(),
            &scenario,
            &Turns::default(),
        )))?;
        assert_eq!(game_log.next_record, 2);
        // Embedded transcripts still count if the original journal is removed.
        fs::remove_dir_all(&log.directory)?;
        let copied = Budget::new(
            Capacity {
                bytes: 8192,
                entries: 1,
            },
            chat_storage_usage(&root)?,
        );
        assert!(copied.reserve(Usage::file(1)).is_err());
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn recorded_players_accept_legacy_opponent_fields_and_write_controller() -> TestResult<()> {
        for (controller, label) in [
            (Controller::Human, "Human"),
            (Controller::Ai, "Ai"),
            (Controller::ArtillerySpotters, "ArtillerySpotters"),
            (Controller::Learned, "Learned"),
            (Controller::Checkpoint05b, "Checkpoint05b"),
        ] {
            let current = json!({
                "player_number": "Player1",
                "name": "Recorded player",
                "controller": label,
            });
            let legacy = json!({
                "player_number": "Player1",
                "name": "Recorded player",
                "opponent": label,
            });
            for value in [current.clone(), legacy] {
                let player: RecordedPlayer = serde_json::from_value(value)?;
                assert_eq!(player.controller, controller);
                assert_eq!(serde_json::to_value(player)?, current);
            }
        }
        Ok(())
    }

    #[test]
    fn retired_checkpoints_replay_as_generic_ai() -> TestResult {
        for label in ["Checkpoint040", "Checkpoint05h"] {
            let player: RecordedPlayer = serde_json::from_value(json!({
                "player_number": "Player2",
                "name": "Recorded player",
                "controller": label,
            }))?;
            assert_eq!(player.controller, Controller::Ai);
            assert_eq!(serde_json::to_value(player)?["controller"], "Ai");
        }
        Ok(())
    }

    #[test]
    fn server_start_records_keep_the_seed_private_and_preserve_previous_runs() -> TestResult<()> {
        let root = std::env::temp_dir().join(format!(
            "fightlines-server-start-{}-{}",
            std::process::id(),
            now()?.as_nanos()
        ));
        let directory = Directory::open(root.clone())?;
        let seed = Seed::new([19; 32]);
        let first = directory.record_server_start(seed)?;
        let original = fs::read(&first)?;
        let record: serde_json::Value = serde_json::from_slice(&original)?;
        assert_eq!(record["format_version"], FORMAT_VERSION);
        assert_eq!(record["initial_seed"], "13".repeat(32));
        assert!(record["started_at_unix_ms"].as_u64().fixture()? > 0);
        assert_eq!(record["server_version"], app_version::current());
        assert_eq!(
            record["build_revision"],
            serde_json::to_value(option_env!("FIGHTLINES_BUILD_REVISION"))?
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(fs::metadata(&first)?.permissions().mode() & 0o777, 0o600);
        }
        let second = directory.record_server_start(Seed::new([20; 32]))?;
        assert_ne!(first, second);
        assert_eq!(fs::read(first)?, original);
        assert!(second.is_file());
        fs::remove_dir_all(root)?;
        Ok(())
    }

    fn record_turn(
        directory: &Directory,
        scenario: &mut Scenario,
        submissions: Vec<Submission>,
    ) -> TestResult<GameLog> {
        let collision_seed = 1;
        let mut log = directory.start(GameStarted {
            chat: Vec::new(),
            game_id: LobbyId::from_token("01".repeat(16)),
            name: "Replay fixture".into(),
            map_type: MapId::default(),
            players: Vec::new(),
            scenario: scenario.clone(),
            collision_seed: Some(collision_seed),
            server_version: "test".into(),
            build_revision: None,
        })?;
        let mut turns = Turns::new(1, collision_seed);
        for submission in &submissions {
            turns
                .submit_with_factories(
                    scenario,
                    submission.player_number,
                    1,
                    submission.orders.clone(),
                    submission.factory_orders.clone(),
                )
                .fixture()?;
        }
        log.submitted(SubmissionResult::new(1, submissions, scenario, &turns))?;
        Ok(log)
    }

    #[test]
    fn replay_preserves_one_turn_crates_in_older_games() -> TestResult {
        let root = std::env::temp_dir().join(format!(
            "fightlines-crate-log-{}-{}",
            std::process::id(),
            now()?.as_nanos()
        ));
        let directory = Directory::open(root.clone())?;
        let mut scenario = MapDefinition::parse(
            r#"{
            "width": 5, "height": 2, "theme": "GreenForest", "features": [],
            "depots": [
                {"position": {"x": 0, "y": 0}, "kind": "Factory", "owner": "Player1"},
                {"position": {"x": 4, "y": 0}, "kind": "Factory", "owner": "Player2"},
                {"position": {"x": 0, "y": 1}, "kind": "City", "owner": "Player1"},
                {"position": {"x": 4, "y": 1}, "kind": "City", "owner": "Player2"}
            ],
            "units": []
        }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let first = Submission {
            player_number: PlayerNumber::Player1,
            orders: vec![],
            factory_orders: serde_json::from_value(json!({
                "purchases": [{"factory": {"x": 0, "y": 0}, "product": "SupplyCrate"}],
                "deployments": []
            }))?,
        };
        let second = Submission {
            player_number: PlayerNumber::Player2,
            orders: vec![],
            factory_orders: Default::default(),
        };
        let log = record_turn(&directory, &mut scenario, vec![first, second])?;
        replay(&log.directory)?;
        let path = log.directory.join("00000001.json");
        let mut record: serde_json::Value = serde_json::from_reader(File::open(&path)?)?;
        let stock = record["event"]["data"]["scenario"]["factory_crates"]
            .as_array_mut()
            .fixture()?
            .first_mut()
            .fixture()?;
        assert_eq!(stock["turns_left"], json!([1]));
        stock.as_object_mut().fixture()?.remove("turns_left");
        stock["count"] = json!(1);
        fs::write(&path, serde_json::to_vec(&record)?)?;
        assert!(replay(&log.directory).is_err());
        record["format_version"] = json!(4);
        fs::write(&path, serde_json::to_vec(&record)?)?;
        replay(&log.directory)?;
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn replay_requires_sabotage_events_only_in_new_recordings() -> TestResult<()> {
        let root = std::env::temp_dir().join(format!(
            "fightlines-sabotage-log-{}-{}",
            std::process::id(),
            now()?.as_nanos()
        ));
        let directory = Directory::open(root.clone())?;
        let mut scenario = MapDefinition::parse(r#"{
            "width": 7, "height": 2, "theme": "GreenForest", "features": [],
            "depots": [{"position": {"x": 0, "y": 0}, "kind": "Supply"}],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 6, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let submissions = vec![
            Submission {
                player_number: PlayerNumber::Player1,
                orders: vec![serde_json::from_value(json!({
                    "unit_id": "1", "path": [{"x": 0, "y": 0}], "sabotage": true
                }))?],
                factory_orders: Default::default(),
            },
            Submission {
                player_number: PlayerNumber::Player2,
                orders: vec![serde_json::from_value(json!({
                    "unit_id": "2", "path": [{"x": 6, "y": 0}]
                }))?],
                factory_orders: Default::default(),
            },
        ];
        let log = record_turn(&directory, &mut scenario, submissions)?;
        replay(&log.directory)?;
        let path = log.directory.join("00000001.json");
        let mut record: serde_json::Value = serde_json::from_reader(File::open(&path)?)?;
        let events = record["event"]["data"]["resolution"]["events"]
            .as_array_mut()
            .fixture()?;
        assert_eq!(events.pop().fixture()?["kind"], "Sabotage");
        fs::write(&path, serde_json::to_vec(&record)?)?;
        assert!(replay(&log.directory).is_err());

        record["format_version"] = json!(3);
        fs::write(&path, serde_json::to_vec(&record)?)?;
        replay(&log.directory)?;
        record["event"]["data"]["resolution"]["events"] = json!([]);
        fs::write(&path, serde_json::to_vec(&record)?)?;
        assert!(replay(&log.directory).is_err());
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn replay_verifies_seeded_v40_city_recordings_and_rejects_missing_seed() -> TestResult<()> {
        let root = std::env::temp_dir().join(format!(
            "fightlines-collision-log-{}-{}",
            std::process::id(),
            now()?.as_nanos()
        ));
        let directory = Directory::open(root.clone())?;
        let mut scenario = MapDefinition::parse(r#"{
            "width": 3, "height": 3, "theme": "GreenForest",
            "features": [],
            "depots": [{"position": {"x": 0, "y": 0}, "kind": "City", "owner": "Player1"}],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 2, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let contested = Coordinate::new(1, 1);
        let submissions = vec![
            Submission {
                player_number: PlayerNumber::Player1,
                orders: vec![serde_json::from_value(json!({
                    "unit_id": "1", "path": [{"x": 0, "y": 1}, {"x": 1, "y": 1}]
                }))?],
                factory_orders: Default::default(),
            },
            Submission {
                player_number: PlayerNumber::Player2,
                orders: vec![serde_json::from_value(json!({
                    "unit_id": "2", "path": [{"x": 2, "y": 1}, {"x": 1, "y": 1}]
                }))?],
                factory_orders: Default::default(),
            },
        ];
        let log = record_turn(&directory, &mut scenario, submissions)?;
        assert_eq!(
            scenario
                .units
                .iter()
                .find(|unit| unit.board_position() == Some(contested))
                .fixture()?
                .player_number(),
            PlayerNumber::Player2,
        );
        replay(&log.directory)?;

        let start_path = log.directory.join("00000000.json");
        let mut start_record: serde_json::Value =
            serde_json::from_reader(File::open(&start_path)?)?;
        let submission_path = log.directory.join("00000001.json");
        let mut submission_record: serde_json::Value =
            serde_json::from_reader(File::open(&submission_path)?)?;
        for report in submission_record["event"]["data"]["resolution"]["reports"]
            .as_array_mut()
            .fixture()?
        {
            report.as_object_mut().fixture()?.remove("income_earned");
        }
        fs::write(submission_path, serde_json::to_vec(&submission_record)?)?;
        assert!(replay(&log.directory).is_err());
        start_record["event"]["data"]["server_version"] = json!("40");
        fs::write(&start_path, serde_json::to_vec(&start_record)?)?;
        replay(&log.directory)?;

        start_record["event"]["data"]
            .as_object_mut()
            .fixture()?
            .remove("collision_seed");
        fs::write(start_path, serde_json::to_vec(&start_record)?)?;

        let error = replay(&log.directory).err().fixture()?;
        assert_eq!(error.kind(), io::ErrorKind::Unsupported);
        assert!(error.to_string().contains("no recorded collision seed"));
        let archive = Archive::read(&log.directory)?;
        assert_eq!(archive.started.collision_seed, None);
        assert_eq!(archive.turn_count(), 1);
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn archives_hidden_combat_terminal_outcomes_and_detects_missing_or_malformed_records()
    -> TestResult<()> {
        let root = std::env::temp_dir().join(format!(
            "fightlines-combat-log-{}-{}",
            std::process::id(),
            now()?.as_nanos()
        ));
        let directory = Directory::open(root.clone())?;
        let mut scenario = MapDefinition::parse(r#"{
            "width": 5, "height": 3, "theme": "GreenForest",
            "features": [{"position": {"x": 2, "y": 1}, "terrain": "Forest"}],
            "depots": [],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "FieldGun", "direction": "East"},
                {"id": 2, "position": {"x": 2, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        // The target is on its final exhaustion turn when the shell hits.
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "2")
            .fixture()?
            .set_supplies_for_test(4);
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.id() == "2")
            .fixture()?
            .set_exhaustion_for_test(1);
        let mut log = directory.start(GameStarted {
            chat: Vec::new(),
            game_id: LobbyId::from_token("01".repeat(16)),
            name: "Combat fixture".into(),
            map_type: MapId::default(),
            players: vec![],
            scenario: scenario.clone(),
            collision_seed: Some(0),
            server_version: "test".into(),
            build_revision: None,
        })?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                fs::metadata(&log.directory)?.permissions().mode() & 0o777,
                0o700
            );
            assert_eq!(
                fs::metadata(log.directory.join("00000000.json"))?
                    .permissions()
                    .mode()
                    & 0o777,
                0o600
            );
        }
        let mut turns = Turns::default();
        for (player_number, order) in [
            (
                PlayerNumber::Player1,
                json!({"unit_id":"1", "path":[{"x":0,"y":1}], "indirect_fire":{"x":2,"y":1}}),
            ),
            (
                PlayerNumber::Player2,
                json!({"unit_id":"2", "path":[{"x":2,"y":1}]}),
            ),
        ] {
            let orders: Vec<UnitOrderInput> = vec![serde_json::from_value(order)?];
            turns
                .submit(&mut scenario, player_number, 1, orders.clone())
                .fixture()?;
            log.submitted(SubmissionResult::new(
                1,
                vec![Submission {
                    player_number,
                    orders,
                    factory_orders: Default::default(),
                }],
                &scenario,
                &turns,
            ))?;
        }
        assert_eq!(
            turns.outcome,
            Some(GameOutcome::Victory(PlayerNumber::Player1))
        );
        let resolution = turns.last_resolution.as_ref().fixture()?;
        assert!(
            resolution
                .frames
                .iter()
                .any(|frame| !frame.shots.is_empty() && !frame.indirect_impacts.is_empty())
        );
        assert!(replay(&log.directory)?.contains("Victory(Player1)"));
        // Incomplete temporary files are not published records.
        fs::write(log.directory.join("00000003.pending"), b"{")?;
        replay(&log.directory)?;
        let final_path = log.directory.join("00000002.json");
        let final_bytes = fs::read(&final_path)?;
        // Presentation cues do not change authoritative replay verification.
        let mut presentation_only: serde_json::Value = serde_json::from_slice(&final_bytes)?;
        let frames = presentation_only["event"]["data"]["resolution"]["frames"]
            .as_array_mut()
            .fixture()?;
        let mut changed_cues = 0;
        for frame in frames {
            for shot in frame["shots"].as_array_mut().fixture()? {
                shot["flank_bonus"] = json!(true);
                changed_cues += 1;
            }
        }
        assert!(changed_cues > 0);
        fs::write(&final_path, serde_json::to_vec(&presentation_only)?)?;
        replay(&log.directory)?;
        fs::write(&final_path, b"{")?;
        assert!(replay(&log.directory).is_err());
        fs::write(&final_path, final_bytes)?;
        let first_submission = log.directory.join("00000001.json");
        let original = fs::read(&first_submission)?;
        fs::remove_file(&first_submission)?;
        assert!(
            replay(&log.directory)
                .err()
                .fixture()?
                .to_string()
                .contains("missing or unexpected")
        );
        fs::write(&first_submission, original)?;
        replay(&log.directory)?;
        // Existing records are never overwritten by a failed publication.
        let destination = log.directory.join("00000003.json");
        fs::write(&destination, b"existing record")?;
        assert!(
            log.submitted(SubmissionResult::new(1, vec![], &scenario, &turns))
                .is_err()
        );
        assert_eq!(fs::read(&destination)?, b"existing record");
        fs::remove_file(destination)?;
        replay(&log.directory)?;
        let expected_losses: Vec<_> = Archive::read(&log.directory)?
            .submissions
            .into_iter()
            .filter_map(|submission| submission.resolution)
            .flat_map(|resolution| resolution.frames)
            .flat_map(|frame| frame.losses)
            .map(|loss| loss.unit().unit_id())
            .collect();
        assert!(!expected_losses.is_empty());
        for path in fs::read_dir(&log.directory)? {
            let path = path?.path();
            if path.extension().is_none_or(|extension| extension != "json") {
                continue;
            }
            let mut record: serde_json::Value = serde_json::from_reader(File::open(&path)?)?;
            record["format_version"] = json!(1);
            if let Some(frames) = record
                .get_mut("event")
                .and_then(|event| event.get_mut("data"))
                .and_then(|data| data.get_mut("resolution"))
                .and_then(|resolution| resolution.get_mut("frames"))
                .and_then(serde_json::Value::as_array_mut)
            {
                for frame in frames {
                    frame.as_object_mut().fixture()?.remove("losses");
                    for shot in frame["shots"].as_array_mut().fixture()? {
                        shot.as_object_mut().fixture()?.remove("flank_bonus");
                    }
                }
            }
            fs::write(&path, serde_json::to_vec(&record)?)?;
        }
        let restored_losses: Vec<_> = Archive::read(&log.directory)?
            .submissions
            .into_iter()
            .filter_map(|submission| submission.resolution)
            .flat_map(|resolution| resolution.frames)
            .flat_map(|frame| frame.losses)
            .map(|loss| loss.unit().unit_id())
            .collect();
        assert_eq!(restored_losses, expected_losses);
        replay(&log.directory)?;
        fs::remove_dir_all(root)?;
        Ok(())
    }
}
