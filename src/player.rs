//! Shared roster values and controller identity for lobbies, games, and archives.
use crate::{player_name::PlayerName, player_number::PlayerNumber, session_token::SessionToken};
use juniper::GraphQLEnum;
use serde::{Deserialize, Serialize};

#[derive(Clone)]
pub(crate) enum PlayerController {
    Human(SessionToken),
    Ai(AiOpponent),
}

#[derive(Clone, Copy)]
pub(crate) enum AiOpponent {
    Easy,
    ArtillerySpotters,
    Learned,
    Checkpoint040,
    Industry(IndustryCheckpoint),
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum IndustryCheckpoint {
    Checkpoint05h,
    Checkpoint05b,
}

impl PlayerController {
    pub fn kind(&self) -> Controller {
        match self {
            Self::Human(_) => Controller::Human,
            Self::Ai(AiOpponent::Easy) => Controller::Ai,
            Self::Ai(AiOpponent::ArtillerySpotters) => Controller::ArtillerySpotters,
            Self::Ai(AiOpponent::Learned) => Controller::Learned,
            Self::Ai(AiOpponent::Checkpoint040) => Controller::Checkpoint040,
            Self::Ai(AiOpponent::Industry(IndustryCheckpoint::Checkpoint05h)) => {
                Controller::Checkpoint05h
            }
            Self::Ai(AiOpponent::Industry(IndustryCheckpoint::Checkpoint05b)) => {
                Controller::Checkpoint05b
            }
        }
    }

    pub fn session(&self) -> Option<&SessionToken> {
        match self {
            Self::Human(session) => Some(session),
            Self::Ai(_) => None,
        }
    }
}

/// A player's public control kind, without human session credentials.
#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum Controller {
    Human,
    Ai,
    #[graphql(name = "AI_MEDIUM")]
    ArtillerySpotters,
    #[graphql(name = "AI_HARD")]
    Learned,
    #[graphql(name = "AI_CHECKPOINT_040")]
    Checkpoint040,
    #[graphql(name = "AI_CHECKPOINT_05H")]
    Checkpoint05h,
    #[graphql(name = "AI_CHECKPOINT_05B")]
    Checkpoint05b,
}

impl Controller {
    pub(crate) fn ai_opponent(self) -> Option<AiOpponent> {
        match self {
            Self::Human => None,
            Self::Ai => Some(AiOpponent::Easy),
            Self::ArtillerySpotters => Some(AiOpponent::ArtillerySpotters),
            Self::Learned => Some(AiOpponent::Learned),
            Self::Checkpoint040 => Some(AiOpponent::Checkpoint040),
            Self::Checkpoint05h => Some(AiOpponent::Industry(IndustryCheckpoint::Checkpoint05h)),
            Self::Checkpoint05b => Some(AiOpponent::Industry(IndustryCheckpoint::Checkpoint05b)),
        }
    }
}

#[derive(Clone)]
pub(crate) struct Player {
    pub player_number: PlayerNumber,
    pub controller: PlayerController,
    pub name: PlayerName,
}
