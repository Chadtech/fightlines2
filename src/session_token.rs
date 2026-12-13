use crate::environment::Environment;
use actix_web::{
    HttpRequest, HttpResponseBuilder,
    cookie::{Cookie, SameSite},
};
use blake2::{Blake2s256, Digest};
use serde::{Deserialize, Serialize};

const SESSION_COOKIE: &str = "fightlines_session";
const VISITOR_COOKIE: &str = "fightlines_visitor";

/// A browser identity credential. Possession authorizes that player's actions.
/// It is shared by tabs, is not an account, and is never included in JSON.
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct SessionToken(String);

/// An anonymous response can arrive after another tab has claimed a seat.
/// Only a successful create or join may write the player cookie.
pub(crate) enum CookieChange {
    Visitor(SessionToken),
    Player(SessionToken),
}

impl CookieChange {
    pub(crate) fn apply(
        self,
        request: &HttpRequest,
        response: &mut HttpResponseBuilder,
        environment: Environment,
    ) {
        match self {
            Self::Visitor(token) => {
                response.cookie(token.named_cookie(VISITOR_COOKIE, environment));
            }
            Self::Player(token) => {
                response.cookie(token.cookie(environment));
                if request.cookie(VISITOR_COOKIE).is_some() {
                    let mut visitor = token.named_cookie(VISITOR_COOKIE, environment);
                    visitor.make_removal();
                    response.cookie(visitor);
                }
            }
        }
    }
}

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
        // A late visitor cookie must never take precedence, in either header order.
        [SESSION_COOKIE, VISITOR_COOKIE]
            .into_iter()
            .find_map(|name| {
                request
                    .cookie(name)
                    .filter(|cookie| !cookie.value().is_empty())
                    .map(|cookie| Self(cookie.value().to_owned()))
            })
    }

    pub fn cookie(&self, environment: Environment) -> Cookie<'static> {
        self.named_cookie(SESSION_COOKIE, environment)
    }

    fn named_cookie(&self, name: &'static str, environment: Environment) -> Cookie<'static> {
        Cookie::build(name, self.0.clone())
            .path("/")
            .http_only(true)
            .secure(environment == Environment::Production)
            .same_site(SameSite::Lax)
            .max_age(actix_web::cookie::time::Duration::days(30))
            .finish()
    }
}
