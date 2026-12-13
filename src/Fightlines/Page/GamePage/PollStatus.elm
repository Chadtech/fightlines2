module Fightlines.Page.GamePage.PollStatus exposing
    ( PollStatus
    , selection
    )

import Api.Object
import Api.Object.GameSnapshot as SnapshotApi
import Game.Inactivity as Inactivity exposing (Inactivity)
import Game.Outcome as GameOutcome exposing (GameOutcome)
import Graphql.SelectionSet as SS exposing (SelectionSet)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias PollStatus =
    { inactivity : Inactivity
    , number : Int
    , outcome : Maybe GameOutcome
    , submitted : Bool
    , opponentSubmitted : Bool
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


selection : SelectionSet PollStatus Api.Object.GameSnapshot
selection =
    SS.succeed PollStatus
        |> SS.with Inactivity.selection
        |> SS.with SnapshotApi.turnNumber
        |> SS.with (SnapshotApi.outcome GameOutcome.selection)
        |> SS.with SnapshotApi.submitted
        |> SS.with SnapshotApi.opponentSubmitted
