//! Private, bounded matchmaking history, moderation, and one-time alert state.
//! The lock file coordinates the active release and any draining releases.
use crate::{
    matchmaking_sms::{CodeDigest, PhoneNumber, VerificationCode},
    player_name::PlayerName,
    server_log,
    session_token::{SessionKey, SessionToken},
};
use juniper::{FieldResult, GraphQLEnum, GraphQLInputObject, GraphQLObject, ID};
use serde::{Deserialize, Serialize};
use std::{
    collections::BTreeMap,
    fs::{self, File, OpenOptions},
    io::{self, BufReader, ErrorKind},
    os::unix::fs::{DirBuilderExt, OpenOptionsExt},
    path::{Path, PathBuf},
    sync::Mutex,
    time::{SystemTime, UNIX_EPOCH},
};

const HISTORY_LIMIT: usize = 150;
const PUBLIC_HISTORY_LIMIT: usize = 50;
const MUTE_LIMIT: usize = 512;
const MUTE_SECONDS: u64 = 30 * 60;
const ALERT_SECONDS: u64 = 24 * 60 * 60;
const VERIFICATION_SECONDS: u64 = 10 * 60;
const VERIFICATION_RETRY_SECONDS: u64 = 60;
const VERIFICATION_ATTEMPT_LIMIT: usize = 2;
const CODE_GUESS_LIMIT: u8 = 5;
const DAILY_SMS_LIMIT: usize = 30;
const SMS_INTERVAL_SECONDS: u64 = 10;

pub(crate) enum Data {
    Memory(Mutex<State>),
    Disk(PathBuf),
}

#[derive(Clone, Default, PartialEq, Serialize, Deserialize)]
pub(crate) struct State {
    revision: i32,
    messages: Vec<Message>,
    mutes: BTreeMap<SessionKey, u64>,
    alerts: BTreeMap<SessionKey, Alert>,
    #[serde(default)]
    verifications: BTreeMap<SessionKey, Verification>,
    #[serde(default)]
    verification_attempts: Vec<VerificationAttempt>,
    deliveries: Vec<Delivery>,
    #[serde(alias = "last_delivery")]
    last_sms_attempt: Option<u64>,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct Message {
    id: String,
    author: SessionKey,
    request_id: String,
    sender: String,
    text: String,
    removed: bool,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct Alert {
    phone: PhoneNumber,
    expires_at: u64,
    ready: bool,
    // An alert from before recipient verification must never be delivered.
    #[serde(default)]
    verified: bool,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct Verification {
    phone: PhoneNumber,
    digest: CodeDigest,
    expires_at: u64,
    guesses_left: u8,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct VerificationAttempt {
    number_key: String,
    attempted_at: u64,
}

pub(crate) enum CodeRequest {
    AlreadyRequested,
    SendCode,
}

#[derive(Debug)]
enum ConfirmationError {
    NoPendingCode,
    WrongCode,
    TooManyGuesses,
}

impl From<ConfirmationError> for juniper::FieldError {
    fn from(error: ConfirmationError) -> Self {
        match error {
            ConfirmationError::NoPendingCode => {
                "there’s no pending verification. request a new code."
            }
            ConfirmationError::WrongCode => {
                "that code doesn’t match. check the text and try again."
            }
            ConfirmationError::TooManyGuesses => "too many incorrect codes. request a new code.",
        }
        .into()
    }
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
struct Delivery {
    number_key: String,
    expires_at: u64,
}

#[derive(Clone, Copy, GraphQLEnum)]
pub enum TextAlertStatus {
    Unavailable,
    Inactive,
    AwaitingVerification,
    Active,
}

#[derive(GraphQLObject)]
pub struct MatchmakingTextAlert {
    revision: i32,
    status: TextAlertStatus,
}

#[derive(GraphQLObject)]
pub struct MatchmakingMessage {
    id: String,
    sender: String,
    text: String,
}

#[derive(GraphQLObject)]
pub struct MatchmakingRoom {
    revision: i32,
    messages: Vec<MatchmakingMessage>,
    muted: bool,
    text_alert: MatchmakingTextAlert,
}

#[derive(GraphQLObject)]
pub struct MatchmakingModerationHistory {
    messages: Vec<MatchmakingModerationMessage>,
    speakers: Vec<MatchmakingModerationSpeaker>,
}

#[derive(GraphQLObject)]
pub struct MatchmakingModerationMessage {
    message: MatchmakingMessage,
    speaker_id: ID,
    removed: bool,
}

#[derive(GraphQLObject)]
pub struct MatchmakingModerationSpeaker {
    id: ID,
    muted: bool,
}

#[derive(GraphQLInputObject)]
pub struct MatchmakingChatInput {
    pub ticket: String,
    pub message_id: String,
    pub text: String,
}

#[derive(GraphQLEnum)]
pub enum MatchmakingModerationAction {
    Remove,
    Restore,
    Mute,
    Unmute,
}

impl Default for Data {
    fn default() -> Self {
        Self::Memory(Mutex::default())
    }
}

impl Data {
    pub(crate) fn open(path: PathBuf, frontend: &Path) -> io::Result<Self> {
        fs::DirBuilder::new()
            .recursive(true)
            .mode(0o700)
            .create(&path)?;
        let path = path.canonicalize()?;
        if path.starts_with(frontend.canonicalize()?) {
            return Err(io::Error::new(
                ErrorKind::InvalidInput,
                "matchmaking data must be outside the frontend directory",
            ));
        }
        Ok(Self::Disk(path))
    }

    fn read<T>(&self, inspect: impl FnOnce(&State) -> T) -> FieldResult<T> {
        match self {
            Self::Memory(state) => {
                let state = state.lock().map_err(unavailable)?;
                Ok(inspect(&state))
            }
            Self::Disk(path) => {
                let lock = data_lock(path)?;
                lock.lock_shared().map_err(unavailable)?;
                Ok(inspect(&read_state(path)?))
            }
        }
    }

    fn update<T>(&self, action: impl FnOnce(&mut State) -> FieldResult<T>) -> FieldResult<T> {
        match self {
            Self::Memory(state) => {
                let mut current = state.lock().map_err(unavailable)?;
                let mut next = current.clone();
                let result = update_state(&current, &mut next, action)?;
                *current = next;
                Ok(result)
            }
            Self::Disk(path) => {
                let lock = data_lock(path)?;
                lock.lock().map_err(unavailable)?;
                let current = read_state(path)?;
                let mut next = current.clone();
                let result = update_state(&current, &mut next, action)?;
                if next != current {
                    save_state(path, &next).map_err(unavailable)?;
                }
                Ok(result)
            }
        }
    }

    pub(crate) fn room(
        &self,
        owner: &SessionKey,
        sms_enabled: bool,
    ) -> FieldResult<MatchmakingRoom> {
        let now = unix_seconds()?;
        self.read(|state| state.room(owner, sms_enabled, now))
    }

    pub(crate) fn text_alert(
        &self,
        owner: Option<&SessionKey>,
        sms_enabled: bool,
    ) -> FieldResult<MatchmakingTextAlert> {
        let now = unix_seconds()?;
        self.read(|state| state.text_alert(owner, sms_enabled, now))
    }

    pub(crate) fn send(
        &self,
        author: SessionKey,
        name: &PlayerName,
        input: &MatchmakingChatInput,
        sms_enabled: bool,
    ) -> FieldResult<MatchmakingRoom> {
        let text = input.text.trim();
        if text.is_empty() || text.chars().count() > 500 || text.chars().any(char::is_control) {
            return Err("enter a message between 1 and 500 characters on one line.".into());
        }
        if input.message_id.is_empty()
            || input.message_id.len() > 64
            || !input
                .message_id
                .bytes()
                .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-')
        {
            return Err("invalid chat message id.".into());
        }
        let now = unix_seconds()?;
        self.update(|state| {
            if let Some(previous) = state
                .messages
                .iter()
                .find(|message| message.author == author && message.request_id == input.message_id)
            {
                if previous.text != text {
                    return Err("this message id was already used for different text.".into());
                }
                return Ok(());
            }
            if state.is_muted(&author, now) {
                return Err("you’re muted in matchmaking chat.".into());
            }
            let revision = state
                .revision
                .checked_add(1)
                .ok_or("matchmaking chat is full.")?;
            state.messages.push(Message {
                id: revision.to_string(),
                author: author.clone(),
                request_id: input.message_id.clone(),
                sender: name.to_string(),
                text: text.into(),
                removed: false,
            });
            if state.messages.len() > HISTORY_LIMIT {
                state.messages.remove(0);
            }
            Ok(())
        })?;
        self.room(&author, sms_enabled)
    }

    pub(crate) fn moderation(&self) -> FieldResult<MatchmakingModerationHistory> {
        let now = unix_seconds()?;
        self.read(|state| state.moderation(now))
    }

    pub(crate) fn moderate(
        &self,
        id: &str,
        action: MatchmakingModerationAction,
    ) -> FieldResult<MatchmakingModerationHistory> {
        let now = unix_seconds()?;
        self.update(|state| {
            let message = state
                .messages
                .iter_mut()
                .find(|message| message.id == id)
                .ok_or("this matchmaking message is no longer available.")?;
            match action {
                MatchmakingModerationAction::Remove => message.removed = true,
                MatchmakingModerationAction::Restore => message.removed = false,
                MatchmakingModerationAction::Mute => {
                    state.mutes.retain(|_, until| *until > now);
                    if state.mutes.len() >= MUTE_LIMIT && !state.mutes.contains_key(&message.author)
                    {
                        return Err("too many active chat mutes. try again later.".into());
                    }
                    state
                        .mutes
                        .entry(message.author.clone())
                        .or_insert(now + MUTE_SECONDS);
                }
                MatchmakingModerationAction::Unmute => {
                    state.mutes.remove(&message.author);
                }
            }
            Ok(state.moderation(now))
        })
    }

    pub(crate) fn request_code(
        &self,
        owner: &SessionKey,
        phone: &PhoneNumber,
        digest: &CodeDigest,
    ) -> FieldResult<CodeRequest> {
        let now = unix_seconds()?;
        self.update(|state| state.request_code(owner, phone, digest, now))
    }

    pub(crate) fn discard_code(&self, owner: &SessionKey, digest: &CodeDigest) -> FieldResult<()> {
        self.update(|state| {
            if state
                .verifications
                .get(owner)
                .is_some_and(|code| &code.digest == digest)
            {
                state.verifications.remove(owner);
            }
            Ok(())
        })
    }

    pub(crate) fn confirm_code(
        &self,
        session: &SessionToken,
        code: &VerificationCode,
    ) -> FieldResult<()> {
        let now = unix_seconds()?;
        // A wrong code still consumes a guess, even though the resolver returns an error.
        self.update(|state| state.confirm_code(session, code, now))??;
        Ok(())
    }

    pub(crate) fn unsubscribe(&self, owner: &SessionKey) -> FieldResult<()> {
        self.update(|state| {
            state.alerts.remove(owner);
            state.verifications.remove(owner);
            Ok(())
        })
    }

    pub(crate) fn player_arrived(&self, owner: &SessionKey) -> FieldResult<()> {
        let now = unix_seconds()?;
        self.update(|state| {
            state.prune_alerts(now);
            for (subscriber, alert) in &mut state.alerts {
                if subscriber != owner {
                    alert.ready = true;
                }
            }
            Ok(())
        })
    }

    pub(crate) fn expire_alerts(&self) -> FieldResult<()> {
        let now = unix_seconds()?;
        self.update(|state| {
            state.prune_alerts(now);
            Ok(())
        })
    }

    /// Consume the one-time alert before making the external request. A restart
    /// or an ambiguous provider response cannot cause duplicate submissions.
    pub(crate) fn claim_delivery(&self) -> FieldResult<Option<PhoneNumber>> {
        let now = unix_seconds()?;
        self.update(|state| Ok(state.claim_delivery(now)))
    }
}

impl Message {
    fn public(&self) -> MatchmakingMessage {
        MatchmakingMessage {
            id: self.id.clone(),
            sender: self.sender.clone(),
            text: self.text.clone(),
        }
    }
}

impl State {
    fn moderation(&self, now: u64) -> MatchmakingModerationHistory {
        let mut speakers = BTreeMap::new();
        let messages = self
            .messages
            .iter()
            .map(|message| {
                let speaker = speakers.entry(&message.author).or_insert_with(|| {
                    MatchmakingModerationSpeaker {
                        id: ID::new(message.author.matchmaking_speaker_id()),
                        muted: self.is_muted(&message.author, now),
                    }
                });
                MatchmakingModerationMessage {
                    message: message.public(),
                    speaker_id: speaker.id.clone(),
                    removed: message.removed,
                }
            })
            .collect();
        MatchmakingModerationHistory {
            messages,
            speakers: speakers.into_values().collect(),
        }
    }

    fn room(&self, owner: &SessionKey, sms_enabled: bool, now: u64) -> MatchmakingRoom {
        let mut messages: Vec<_> = self
            .messages
            .iter()
            .rev()
            .filter(|message| !message.removed)
            .take(PUBLIC_HISTORY_LIMIT)
            .map(Message::public)
            .collect();
        messages.reverse();
        MatchmakingRoom {
            revision: self.revision,
            messages,
            muted: self.is_muted(owner, now),
            text_alert: self.text_alert(Some(owner), sms_enabled, now),
        }
    }

    fn text_alert(
        &self,
        owner: Option<&SessionKey>,
        sms_enabled: bool,
        now: u64,
    ) -> MatchmakingTextAlert {
        let active = owner
            .and_then(|owner| self.alerts.get(owner))
            .is_some_and(|alert| alert.verified && alert.expires_at > now);
        let verifying = owner
            .and_then(|owner| self.verifications.get(owner))
            .is_some_and(|code| code.expires_at > now);
        let status = if active {
            TextAlertStatus::Active
        } else if verifying {
            TextAlertStatus::AwaitingVerification
        } else if sms_enabled {
            TextAlertStatus::Inactive
        } else {
            TextAlertStatus::Unavailable
        };
        MatchmakingTextAlert {
            revision: self.revision,
            status,
        }
    }

    fn is_muted(&self, owner: &SessionKey, now: u64) -> bool {
        self.mutes.get(owner).is_some_and(|until| *until > now)
    }

    fn prune_alerts(&mut self, now: u64) {
        self.alerts
            .retain(|_, alert| alert.verified && alert.expires_at > now);
        self.verifications.retain(|_, code| code.expires_at > now);
        self.verification_attempts
            .retain(|attempt| attempt.attempted_at + ALERT_SECONDS > now);
        self.deliveries.retain(|delivery| delivery.expires_at > now);
    }

    fn request_code(
        &mut self,
        owner: &SessionKey,
        phone: &PhoneNumber,
        digest: &CodeDigest,
        now: u64,
    ) -> FieldResult<CodeRequest> {
        self.prune_alerts(now);
        let current_phone = self
            .alerts
            .get(owner)
            .map(|alert| &alert.phone)
            .or_else(|| self.verifications.get(owner).map(|code| &code.phone));
        if let Some(current_phone) = current_phone {
            return if current_phone == phone {
                Ok(CodeRequest::AlreadyRequested)
            } else {
                Err("cancel your current text alert request before changing the number.".into())
            };
        }

        let number_key = phone.key();
        let recent_attempts = self
            .verification_attempts
            .iter()
            .filter(|attempt| attempt.number_key == number_key);
        let number_in_use = self.alerts.values().any(|alert| &alert.phone == phone)
            || self.verifications.values().any(|code| &code.phone == phone)
            || self
                .deliveries
                .iter()
                .any(|delivery| delivery.number_key == number_key);
        if number_in_use || recent_attempts.clone().count() >= VERIFICATION_ATTEMPT_LIMIT {
            return Err("an alert was already requested for this number. try again later.".into());
        }
        if recent_attempts
            .into_iter()
            .any(|attempt| now < attempt.attempted_at + VERIFICATION_RETRY_SECONDS)
        {
            return Err("wait a minute between verification texts.".into());
        }
        // Reserve one later notification and count the verification send now.
        if self.alerts.len()
            + self.verifications.len()
            + self.deliveries.len()
            + self.verification_attempts.len()
            + 2
            > DAILY_SMS_LIMIT
        {
            return Err("text alerts are at capacity. try again later.".into());
        }
        if self.sms_on_cooldown(now) {
            return Err("a text was requested recently. try again in a few seconds.".into());
        }
        self.verifications.insert(
            owner.clone(),
            Verification {
                phone: phone.clone(),
                digest: digest.clone(),
                expires_at: now + VERIFICATION_SECONDS,
                guesses_left: CODE_GUESS_LIMIT,
            },
        );
        self.last_sms_attempt = Some(now);
        self.verification_attempts.push(VerificationAttempt {
            number_key,
            attempted_at: now,
        });
        Ok(CodeRequest::SendCode)
    }

    fn confirm_code(
        &mut self,
        session: &SessionToken,
        code: &VerificationCode,
        now: u64,
    ) -> FieldResult<Result<(), ConfirmationError>> {
        self.prune_alerts(now);
        let owner = session.matchmaking_key();
        if self.alerts.contains_key(&owner) {
            return Ok(Ok(()));
        }
        let Some(mut pending) = self.verifications.remove(&owner) else {
            return Ok(Err(ConfirmationError::NoPendingCode));
        };
        if !code.matches(session, &pending.digest)? {
            pending.guesses_left = pending.guesses_left.saturating_sub(1);
            if pending.guesses_left == 0 {
                return Ok(Err(ConfirmationError::TooManyGuesses));
            }
            self.verifications.insert(owner, pending);
            return Ok(Err(ConfirmationError::WrongCode));
        }
        self.alerts.insert(
            owner,
            Alert {
                phone: pending.phone,
                expires_at: now + ALERT_SECONDS,
                ready: false,
                verified: true,
            },
        );
        Ok(Ok(()))
    }

    fn sms_on_cooldown(&self, now: u64) -> bool {
        self.last_sms_attempt
            .is_some_and(|last| now < last + SMS_INTERVAL_SECONDS)
    }

    fn claim_delivery(&mut self, now: u64) -> Option<PhoneNumber> {
        self.prune_alerts(now);
        if self.sms_on_cooldown(now) {
            return None;
        }
        let owner = self
            .alerts
            .iter()
            .filter(|(_, alert)| alert.ready)
            .min_by_key(|(_, alert)| alert.expires_at)
            .map(|(owner, _)| owner.clone())?;
        let alert = self.alerts.remove(&owner)?;
        self.last_sms_attempt = Some(now);
        self.deliveries.push(Delivery {
            number_key: alert.phone.key(),
            expires_at: now + ALERT_SECONDS,
        });
        Some(alert.phone)
    }
}

fn update_state<T>(
    current: &State,
    next: &mut State,
    action: impl FnOnce(&mut State) -> FieldResult<T>,
) -> FieldResult<T> {
    let result = action(next)?;
    if current != next {
        next.revision = current.revision.saturating_add(1);
    }
    Ok(result)
}

fn data_lock(path: &Path) -> FieldResult<File> {
    OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .mode(0o600)
        .open(path.join("lock"))
        .map_err(unavailable)
}

fn read_state(path: &Path) -> FieldResult<State> {
    match File::open(path.join("state.json")) {
        Ok(file) => serde_json::from_reader(BufReader::new(file)).map_err(unavailable),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(State::default()),
        Err(error) => Err(unavailable(error)),
    }
}

fn save_state(path: &Path, state: &State) -> io::Result<()> {
    let temporary = path.join("state.tmp");
    let mut file = OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(&temporary)?;
    serde_json::to_writer(&mut file, state)?;
    file.sync_all()?;
    fs::rename(temporary, path.join("state.json"))?;
    File::open(path)?.sync_all()
}

fn unix_seconds() -> FieldResult<u64> {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs())
        .map_err(unavailable)
}

fn unavailable(error: impl std::fmt::Display) -> juniper::FieldError {
    // JSON parse details can contain private values. Keep only the fact of failure.
    let _ = error;
    tracing::error!(
        event = "matchmaking_data_unavailable",
        "private matchmaking storage is unavailable"
    );
    server_log::internal_error("matchmaking chat or text alerts are temporarily unavailable.")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        deliver_pending_matchmaking_alert,
        deployment::Deployment,
        deployment_id::DeploymentId,
        seed::Seed,
        session_token::SessionToken,
        store::Store,
        test_support::{FixtureValue, TestResult},
    };
    use std::fs::TryLockError;

    #[test]
    fn another_process_sees_history_removals_and_browser_mutes() -> TestResult {
        let root = std::env::temp_dir().join(format!(
            "fightlines-matchmaking-data-{}",
            rand::random::<u64>(),
        ));
        let frontend = root.join("frontend");
        fs::create_dir_all(&frontend)?;
        let data_path = root.join("state");
        let writer = Data::open(data_path.clone(), &frontend)?;
        let reader = Data::open(data_path.clone(), &frontend)?;
        let owner = SessionToken::from_token("private-cookie".into()).matchmaking_key();
        let draft = MatchmakingChatInput {
            ticket: "visit".into(),
            message_id: "message-1".into(),
            text: "anyone up for a match?".into(),
        };
        let name = PlayerName::parse("first name").fixture()?;
        writer.send(owner.clone(), &name, &draft, false).fixture()?;
        writer.send(owner.clone(), &name, &draft, false).fixture()?;
        let public = reader.room(&owner, false).fixture()?;
        assert_eq!(public.messages.len(), 1);
        let id = &public.messages.first().fixture()?.id;
        reader
            .moderate(id, MatchmakingModerationAction::Remove)
            .fixture()?;
        reader
            .moderate(id, MatchmakingModerationAction::Mute)
            .fixture()?;
        let muted = writer.room(&owner, false).fixture()?;
        assert!(muted.messages.is_empty());
        assert!(muted.muted);
        let renamed = PlayerName::parse("another name").fixture()?;
        let second = MatchmakingChatInput {
            message_id: "message-2".into(),
            ..draft
        };
        assert!(
            writer
                .send(owner.clone(), &renamed, &second, false)
                .is_err()
        );
        writer
            .moderate(id, MatchmakingModerationAction::Restore)
            .fixture()?;
        writer
            .moderate(id, MatchmakingModerationAction::Unmute)
            .fixture()?;
        let restored = reader.room(&owner, false).fixture()?;
        assert_eq!(restored.messages.first().fixture()?.sender, "first name");
        assert!(!restored.muted);
        assert!(!fs::read_to_string(data_path.join("state.json"))?.contains("private-cookie"));
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn moderation_groups_rows_by_browser_across_display_name_changes() -> TestResult {
        let data = Data::default();
        let speaker = SessionToken::from_token("first-browser".into()).matchmaking_key();
        let other = SessionToken::from_token("other-browser".into()).matchmaking_key();
        let shared_name = PlayerName::parse("shared name").fixture()?;
        let new_name = PlayerName::parse("new name").fixture()?;
        for (id, author, name) in [
            ("first", &speaker, &shared_name),
            ("second", &speaker, &new_name),
            ("third", &other, &shared_name),
        ] {
            let input = MatchmakingChatInput {
                ticket: "visit".into(),
                message_id: id.into(),
                text: id.into(),
            };
            data.send(author.clone(), name, &input, false).fixture()?;
        }

        let history = data.moderation().fixture()?;
        let [first, renamed, same_name] = history.messages.as_slice() else {
            return Err("expected three moderation rows".into());
        };
        assert_eq!(history.speakers.len(), 2);
        assert_eq!(first.speaker_id, renamed.speaker_id);
        assert_ne!(first.speaker_id, same_name.speaker_id);
        assert!(history.speakers.iter().all(|speaker| !speaker.muted));

        let history = data
            .moderate(&renamed.message.id, MatchmakingModerationAction::Mute)
            .fixture()?;
        let muted: Vec<_> = history
            .speakers
            .iter()
            .filter(|speaker| speaker.muted)
            .map(|speaker| &speaker.id)
            .collect();
        assert_eq!(muted, [&first.speaker_id]);

        let history = data
            .moderate(&first.message.id, MatchmakingModerationAction::Unmute)
            .fixture()?;
        assert!(history.speakers.iter().all(|speaker| !speaker.muted));
        Ok(())
    }

    #[test]
    fn only_confirmed_alerts_can_be_claimed_and_the_phone_is_then_removed() -> TestResult {
        let data = Data::default();
        let session = SessionToken::from_token("subscriber".into());
        let owner = session.matchmaking_key();
        let visitor = SessionToken::from_token("new-visitor".into()).matchmaking_key();
        let phone = PhoneNumber::parse("+1 (202) 555-0148").fixture()?;
        let code = VerificationCode::parse("012345").fixture()?;
        let digest = code.digest(&session).fixture()?;
        assert!(matches!(
            data.request_code(&owner, &phone, &digest).fixture()?,
            CodeRequest::SendCode
        ));
        assert!(matches!(
            data.request_code(&owner, &phone, &digest).fixture()?,
            CodeRequest::AlreadyRequested
        ));
        data.update(|state| {
            state.last_sms_attempt = None;
            Ok(())
        })
        .fixture()?;
        data.player_arrived(&visitor).fixture()?;
        assert!(data.claim_delivery().fixture()?.is_none());
        data.confirm_code(&session, &code).fixture()?;
        data.confirm_code(&session, &code).fixture()?;
        data.player_arrived(&owner).fixture()?;
        assert!(data.claim_delivery().fixture()?.is_none());
        data.player_arrived(&visitor).fixture()?;
        assert!(
            data.claim_delivery()
                .fixture()?
                .is_some_and(|number| number == phone)
        );
        data.player_arrived(&visitor).fixture()?;
        assert!(data.claim_delivery().fixture()?.is_none());
        assert!(data.request_code(&visitor, &phone, &digest).is_err());
        assert!(data.read(|state| state.alerts.is_empty()).fixture()?);
        Ok(())
    }

    #[test]
    fn pending_text_passes_to_the_current_release_at_cutover() -> TestResult {
        let root = std::env::temp_dir().join(format!(
            "fightlines-alert-handoff-{}",
            rand::random::<u64>(),
        ));
        let frontend = root.join("frontend");
        fs::create_dir_all(&frontend)?;
        let data_path = root.join(".matchmaking");
        let release = |id: &str| -> TestResult<Store> {
            let deployment = Deployment::open(
                DeploymentId::try_from(id.to_owned())?,
                root.clone(),
                &frontend,
            )?;
            Ok(Store::new(Seed::new([37; 32]))
                .with_matchmaking(Data::open(data_path.clone(), &frontend)?, None)
                .with_deployment(Some(deployment)))
        };
        let outgoing = release("old")?;
        let incoming = release("new")?;
        let phone = PhoneNumber::parse("+12025550148").fixture()?;
        let owner = SessionToken::from_token("subscriber".into()).matchmaking_key();
        let visitor = SessionToken::from_token("visitor".into()).matchmaking_key();
        let expires_at = unix_seconds().fixture()? + ALERT_SECONDS;
        outgoing
            .matchmaking_data
            .update(|state| {
                state.alerts.insert(
                    owner,
                    Alert {
                        phone: phone.clone(),
                        expires_at,
                        ready: false,
                        verified: true,
                    },
                );
                Ok(())
            })
            .fixture()?;
        outgoing
            .matchmaking_data
            .player_arrived(&visitor)
            .fixture()?;

        let lock = File::create(root.join(".supervisor.lock"))?;
        let registry = root.join("registry.json");
        let unexpected_send = |_: &PhoneNumber| panic!("ineligible alert worker submitted a text");
        fs::write(&registry, "invalid")?;
        assert!(deliver_pending_matchmaking_alert(&outgoing, unexpected_send).is_err());

        fs::write(
            &registry,
            r#"{"current":"old","releases":{"old":{"port":8100,"running":true},"new":{"port":8101,"running":false,"preparing":true}}}"#,
        )?;
        deliver_pending_matchmaking_alert(&incoming, unexpected_send).fixture()?;

        lock.lock()?;
        deliver_pending_matchmaking_alert(&outgoing, unexpected_send).fixture()?;
        fs::write(
            &registry,
            r#"{"current":"new","releases":{"old":{"port":8100,"running":true},"new":{"port":8101,"running":true}}}"#,
        )?;
        deliver_pending_matchmaking_alert(&incoming, unexpected_send).fixture()?;
        lock.unlock()?;

        // The old release can still serve games before its drain marker is written.
        deliver_pending_matchmaking_alert(&outgoing, unexpected_send).fixture()?;
        let mut sent = Vec::new();
        deliver_pending_matchmaking_alert(&incoming, |number| {
            assert!(matches!(lock.try_lock(), Err(TryLockError::WouldBlock)));
            sent.push(number.clone());
        })
        .fixture()?;
        assert!(sent.len() == 1 && sent.first() == Some(&phone));
        assert!(
            incoming
                .matchmaking_data
                .read(|state| state.alerts.is_empty() && state.deliveries.len() == 1)
                .fixture()?
        );
        deliver_pending_matchmaking_alert(&incoming, unexpected_send).fixture()?;
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[test]
    fn guesses_are_bound_to_the_browser_and_consumed_on_failure() -> TestResult {
        let data = Data::default();
        let session = SessionToken::from_token("browser".into());
        let stranger = SessionToken::from_token("other-browser".into());
        let owner = session.matchmaking_key();
        let phone = PhoneNumber::parse("+12025550149").fixture()?;
        let code = VerificationCode::parse("012345").fixture()?;
        let wrong_code = VerificationCode::parse("012346").fixture()?;
        data.request_code(&owner, &phone, &code.digest(&session).fixture()?)
            .fixture()?;
        assert!(data.confirm_code(&stranger, &code).is_err());
        for _ in 0..CODE_GUESS_LIMIT {
            assert!(data.confirm_code(&session, &wrong_code).is_err());
        }
        assert!(data.confirm_code(&session, &code).is_err());
        Ok(())
    }

    #[test]
    fn cancelled_or_expired_codes_cannot_confirm_and_attempts_stay_budgeted() -> TestResult {
        let data = Data::default();
        let session = SessionToken::from_token("browser".into());
        let owner = session.matchmaking_key();
        let phone = PhoneNumber::parse("+12025550149").fixture()?;
        let code = VerificationCode::parse("012345").fixture()?;
        let digest = code.digest(&session).fixture()?;
        let now = 100;
        data.update(|state| state.request_code(&owner, &phone, &digest, now))
            .fixture()?;
        data.unsubscribe(&owner).fixture()?;
        assert!(
            data.update(|state| state.confirm_code(&session, &code, now))
                .fixture()?
                .is_err()
        );
        let too_soon = now + VERIFICATION_RETRY_SECONDS - 1;
        assert!(
            data.update(|state| state.request_code(&owner, &phone, &digest, too_soon))
                .is_err()
        );
        let retry = now + VERIFICATION_RETRY_SECONDS;
        data.update(|state| state.request_code(&owner, &phone, &digest, retry))
            .fixture()?;
        let expired = retry + VERIFICATION_SECONDS;
        assert!(
            data.update(|state| state.confirm_code(&session, &code, expired))
                .fixture()?
                .is_err()
        );
        assert!(
            data.update(|state| state.request_code(&owner, &phone, &digest, expired))
                .is_err()
        );

        let other_phone = PhoneNumber::parse("+12025550150").fixture()?;
        data.update(|state| state.request_code(&owner, &other_phone, &digest, expired))
            .fixture()?;
        data.update(|state| state.confirm_code(&session, &code, expired))
            .fixture()?
            .fixture()?;
        data.unsubscribe(&owner).fixture()?;
        assert!(data.read(|state| state.alerts.is_empty()).fixture()?);
        Ok(())
    }

    #[test]
    fn verification_shares_the_delivery_budget_and_legacy_alerts_cannot_send() -> TestResult {
        let session = SessionToken::from_token("browser".into());
        let owner = session.matchmaking_key();
        let phone = PhoneNumber::parse("+12025550149").fixture()?;
        let code = VerificationCode::parse("012345").fixture()?;
        let digest = code.digest(&session).fixture()?;
        let mut state = State::default();
        let legacy_alert: Alert =
            serde_json::from_str(r#"{"phone":"+12025550149","expires_at":999,"ready":true}"#)?;
        state.alerts.insert(owner.clone(), legacy_alert);
        let now = 100;
        assert!(state.claim_delivery(now).is_none());
        assert!(state.alerts.is_empty());
        state.deliveries = (0..DAILY_SMS_LIMIT - 1)
            .map(|number| Delivery {
                number_key: number.to_string(),
                expires_at: now + ALERT_SECONDS,
            })
            .collect();
        assert!(state.request_code(&owner, &phone, &digest, now).is_err());
        state.deliveries.pop();
        state.request_code(&owner, &phone, &digest, now).fixture()?;
        state
            .confirm_code(&session, &code, now)
            .fixture()?
            .fixture()?;
        state.alerts.get_mut(&owner).fixture()?.ready = true;
        assert!(
            state
                .claim_delivery(now + SMS_INTERVAL_SECONDS - 1)
                .is_none()
        );
        assert!(state.claim_delivery(now + SMS_INTERVAL_SECONDS).is_some());
        Ok(())
    }
}
