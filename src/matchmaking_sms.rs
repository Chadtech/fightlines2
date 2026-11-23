//! Server-side Textbelt delivery for operator and one-time player alerts.
use crate::{server_log, session_token::SessionToken};
use blake2::{Blake2s256, Blake2sMac256, Digest, digest::Mac};
use juniper::{FieldError, FieldResult};
use serde::{Deserialize, Serialize};
use std::{
    env,
    io::{self, Write},
    process::{Command, Stdio},
    sync::{Arc, Mutex},
    thread,
    time::{Duration, Instant},
};

const RECIPIENT: &str = "FIGHTLINES_MATCHMAKING_SMS_PHONE";
const API_KEY: &str = "FIGHTLINES_TEXTBELT_KEY";
const PLAYER_API_KEY: &str = "FIGHTLINES_MATCHMAKING_PLAYER_SMS_KEY";
const COOLDOWN: Duration = Duration::from_secs(10);

pub struct Alerts {
    phone: String,
    key: String,
    last_attempt: Mutex<Option<Instant>>,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub(crate) struct PhoneNumber(String);

impl PhoneNumber {
    pub(crate) fn parse(input: &str) -> FieldResult<Self> {
        let number: String = input
            .trim()
            .chars()
            .filter(|character| !matches!(character, ' ' | '-' | '(' | ')' | '.'))
            .collect();
        let digits = number.strip_prefix('+').unwrap_or("");
        if !(7..=15).contains(&digits.len())
            || digits.starts_with('0')
            || !digits.bytes().all(|digit| digit.is_ascii_digit())
        {
            return Err("enter a cell phone number with + and its country code.".into());
        }
        Ok(Self(number))
    }

    pub(crate) fn key(&self) -> String {
        format!("{:x}", Blake2s256::digest(self.0.as_bytes()))
    }
}

pub(crate) struct VerificationCode(String);

// The code is authenticated with a key derived from the private session
// credential. The state file alone cannot be used to recover a six-digit code.
#[derive(Clone, PartialEq, Serialize, Deserialize)]
pub(crate) struct CodeDigest([u8; 32]);

impl VerificationCode {
    pub(crate) fn generate() -> Self {
        Self(format!("{:06}", rand::random_range(0..1_000_000)))
    }

    pub(crate) fn parse(input: &str) -> FieldResult<Self> {
        let code = input.trim();
        if code.len() != 6 || !code.bytes().all(|digit| digit.is_ascii_digit()) {
            return Err("enter the six-digit code from your text.".into());
        }
        Ok(Self(code.into()))
    }

    pub(crate) fn digest(&self, session: &SessionToken) -> FieldResult<CodeDigest> {
        Ok(CodeDigest(
            self.mac(session)?.finalize().into_bytes().into(),
        ))
    }

    pub(crate) fn matches(&self, session: &SessionToken, digest: &CodeDigest) -> FieldResult<bool> {
        Ok(self.mac(session)?.verify_slice(&digest.0).is_ok())
    }

    fn mac(&self, session: &SessionToken) -> FieldResult<Blake2sMac256> {
        let mut mac = Blake2sMac256::new_from_slice(&session.matchmaking_code_key())
            .map_err(|_| server_log::internal_error("could not verify the matchmaking code."))?;
        mac.update(self.0.as_bytes());
        Ok(mac)
    }
}

pub(crate) struct PlayerAlerts {
    key: String,
}

impl PlayerAlerts {
    pub(crate) fn load() -> io::Result<Option<Self>> {
        match env::var(PLAYER_API_KEY) {
            Ok(key) if !key.trim().is_empty() => Ok(Some(Self { key })),
            Err(env::VarError::NotPresent) => Ok(None),
            _ => Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "FIGHTLINES_MATCHMAKING_PLAYER_SMS_KEY must be nonempty UTF-8",
            )),
        }
    }

    pub(crate) fn deliver(&self, phone: &PhoneNumber) {
        if let Err(error) = send(
            &phone.0,
            &self.key,
            "FightLines: someone joined matchmaking. Open FightLines and choose match making to look for a game.",
        ) {
            log_failure(error);
        }
    }

    pub(crate) fn send_code(
        &self,
        phone: &PhoneNumber,
        code: &VerificationCode,
    ) -> Result<(), Error> {
        let message = format!(
            "FightLines: your matchmaking verification code is {}. It expires in 10 minutes. Ignore this text if you did not request it.",
            code.0,
        );
        let result = send(&phone.0, &self.key, &message);
        if let Err(error) = result {
            log_failure(error);
        }
        result
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Error {
    Cooldown,
    Transport,
    OutOfQuota,
    Rejected,
}

impl From<Error> for FieldError {
    fn from(error: Error) -> Self {
        match error {
            Error::Cooldown => "an sms was requested recently. try again in a few seconds.",
            Error::Transport => "could not reach the sms provider. try again.",
            Error::OutOfQuota => "textbelt has no sms quota remaining.",
            Error::Rejected => {
                "textbelt rejected the sms. check the number, api key, and daily quota."
            }
        }
        .into()
    }
}

impl Alerts {
    pub fn load() -> io::Result<Option<Self>> {
        let phone = match env::var(RECIPIENT) {
            Ok(phone) => phone,
            Err(env::VarError::NotPresent) => return Ok(None),
            Err(env::VarError::NotUnicode(_)) => return Err(invalid_phone()),
        };
        let digits = phone.strip_prefix('+').ok_or_else(invalid_phone)?;
        if !(2..=15).contains(&digits.len())
            || digits.starts_with('0')
            || !digits.bytes().all(|digit| digit.is_ascii_digit())
        {
            return Err(invalid_phone());
        }
        let key = match env::var(API_KEY) {
            Ok(key) if !key.trim().is_empty() => key,
            Err(env::VarError::NotPresent) => String::from("textbelt"),
            _ => {
                return Err(io::Error::new(
                    io::ErrorKind::InvalidInput,
                    "FIGHTLINES_TEXTBELT_KEY must be nonempty UTF-8",
                ));
            }
        };
        Ok(Some(Self {
            phone,
            key,
            last_attempt: Mutex::new(None),
        }))
    }

    pub fn player_waiting(self: &Arc<Self>) {
        match self.reserve(Instant::now()) {
            Ok(()) => {}
            Err(Error::Cooldown) => return,
            Err(error) => {
                log_failure(error);
                return;
            }
        }
        let alerts = self.clone();
        if thread::Builder::new()
            .name("matchmaking-sms".into())
            .spawn(move || {
                if let Err(error) = alerts.send("FightLines: someone is waiting for a match.") {
                    log_failure(error);
                }
            })
            .is_err()
        {
            log_failure(Error::Transport);
        }
    }

    pub fn send_test(&self) -> Result<(), Error> {
        self.reserve(Instant::now())?;
        self.send("FightLines: matchmaking SMS test.")
    }

    fn reserve(&self, now: Instant) -> Result<(), Error> {
        let mut last_attempt = self.last_attempt.lock().map_err(|_| Error::Transport)?;
        if last_attempt.is_some_and(|at| now.saturating_duration_since(at) < COOLDOWN) {
            return Err(Error::Cooldown);
        }
        *last_attempt = Some(now);
        Ok(())
    }

    fn send(&self, message: &str) -> Result<(), Error> {
        send(&self.phone, &self.key, message)
    }
}

fn send(phone: &str, key: &str, message: &str) -> Result<(), Error> {
    let body = serde_json::to_vec(&serde_json::json!({
        "phone": phone,
        "key": key,
        "sender": "FightLines",
        "message": message,
    }))
    .map_err(|_| Error::Transport)?;
    // curl is already installed on the deployment host. Pass the private
    // fields through stdin so they never appear in the process arguments.
    let mut child = Command::new("curl")
        .args([
            "--disable",
            "--silent",
            "--fail",
            "--max-time",
            "5",
            "--header",
            "Content-Type: application/json",
            "--data-binary",
            "@-",
            "https://textbelt.com/text",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|_| Error::Transport)?;
    let written = child
        .stdin
        .take()
        .ok_or(Error::Transport)
        .and_then(|mut stdin| stdin.write_all(&body).map_err(|_| Error::Transport));
    let output = child.wait_with_output().map_err(|_| Error::Transport)?;
    written?;
    if !output.status.success() {
        return Err(Error::Transport);
    }
    textbelt_result(&output.stdout)
}

fn invalid_phone() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidInput,
        "FIGHTLINES_MATCHMAKING_SMS_PHONE must be a phone number with a + country code",
    )
}

fn log_failure(error: Error) {
    tracing::warn!(
        event = "matchmaking_sms_failed",
        reason = ?error,
        "could not send a matchmaking sms"
    );
}

fn textbelt_result(body: &[u8]) -> Result<(), Error> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Response {
        success: bool,
        quota_remaining: Option<u32>,
    }
    let response: Response = serde_json::from_slice(body).map_err(|_| Error::Transport)?;
    if response.success {
        Ok(())
    } else if response.quota_remaining == Some(0) {
        Err(Error::OutOfQuota)
    } else {
        Err(Error::Rejected)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn distinguishes_acceptance_quota_and_other_failures() {
        assert_eq!(
            textbelt_result(br#"{"success":true,"quotaRemaining":0}"#),
            Ok(())
        );
        assert_eq!(
            textbelt_result(br#"{"success":false,"quotaRemaining":0}"#),
            Err(Error::OutOfQuota)
        );
        assert_eq!(
            textbelt_result(br#"{"success":false,"error":"rejected"}"#),
            Err(Error::Rejected)
        );
        assert_eq!(textbelt_result(b"unexpected body"), Err(Error::Transport));
    }

    #[test]
    fn rate_limit_is_shared_and_resets() {
        let alerts = Alerts {
            phone: String::new(),
            key: String::new(),
            last_attempt: Mutex::new(None),
        };
        let now = Instant::now();
        assert_eq!(alerts.reserve(now), Ok(()));
        assert_eq!(alerts.send_test(), Err(Error::Cooldown));
        assert_eq!(alerts.reserve(now + COOLDOWN), Ok(()));
    }
}
