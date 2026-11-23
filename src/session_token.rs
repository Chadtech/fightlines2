use crate::environment::Environment;
use actix_web::{
    HttpRequest,
    cookie::{Cookie, SameSite},
};
use blake2::{Blake2s256, Digest};
use serde::{Deserialize, Serialize};

/// A browser identity credential. Possession authorizes that player's actions.
/// It is shared by tabs, is not an account, and is never included in JSON.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct SessionToken(String);

/// A one-way browser identifier for persisted matchmaking records.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord, Deserialize, Serialize)]
pub(crate) struct SessionKey(String);

impl SessionKey {
    pub(crate) fn matchmaking_speaker_id(&self) -> String {
        // Keep the stable Admin reference separate from the private storage key.
        let digest = Blake2s256::new()
            .chain_update(b"FightLines matchmaking moderation speaker")
            .chain_update(self.0.as_bytes())
            .finalize();
        format!("{digest:x}")
    }
}

impl SessionToken {
    pub(crate) fn matchmaking_code_key(&self) -> [u8; 32] {
        Blake2s256::new()
            .chain_update(b"FightLines matchmaking verification key")
            .chain_update(self.0.as_bytes())
            .finalize()
            .into()
    }

    pub(crate) fn matchmaking_key(&self) -> SessionKey {
        SessionKey(format!("{:x}", Blake2s256::digest(self.0.as_bytes())))
    }

    pub fn from_token(token: String) -> Self {
        Self(token)
    }

    pub fn from_request(request: &HttpRequest) -> Option<Self> {
        request
            .cookie("fightlines_session")
            .map(|cookie| Self(cookie.value().to_owned()))
    }

    pub fn cookie(&self, environment: Environment) -> Cookie<'static> {
        Cookie::build("fightlines_session", self.0.clone())
            .path("/")
            .http_only(true)
            .secure(environment == Environment::Production)
            .same_site(SameSite::Lax)
            .max_age(actix_web::cookie::time::Duration::days(30))
            .finish()
    }
}
