module Game.BattlefieldSnapshot exposing
    ( Player
    , Snapshot
    , playersSelection
    , selection
    )

import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Object
import Api.Object.GamePlayerView as PlayerView
import Api.Object.GameSnapshot as SnapshotApi
import Api.Object.Scenario as Scenario
import Api.Scalar exposing (MapId)
import Game.Building as Building exposing (Building)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Map as Map exposing (Map)
import Game.Supply as Supply
import Game.Unit as Unit exposing (Unit)
import Game.UnitStats as UnitStats exposing (UnitStats)
import Graphql.SelectionSet as SS exposing (SelectionSet)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| The viewer-projected battlefield, independent of live turn submission state.
-}
type alias Snapshot =
    { name : String
    , mapType : MapId
    , players : List Player
    , map : Map
    , units : List Unit
    , depots : List Building
    , supplyCrates : List Supply.GroundCrate
    , visibleTiles : List Coordinate
    , unitStats : List UnitStats
    }


type alias Player =
    { name : String
    , playerNumber : PlayerNumber
    , isYou : Bool
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


selection : SelectionSet Snapshot Api.Object.GameSnapshot
selection =
    SS.succeed Snapshot
        |> SS.with SnapshotApi.name
        |> SS.with SnapshotApi.mapType
        |> SS.with playersSelection
        |> SS.with (SnapshotApi.scenario (Scenario.map Map.selection))
        |> SS.with (SnapshotApi.scenario (Scenario.units Unit.selection))
        |> SS.with (SnapshotApi.scenario (Scenario.buildings Building.selection))
        |> SS.with (SnapshotApi.scenario (Scenario.supplyCrates Supply.crateSelection))
        |> SS.with (SnapshotApi.visibleTiles Coordinate.selection)
        |> SS.with (SnapshotApi.scenario (Scenario.unitStats UnitStats.selection))


playersSelection : SelectionSet (List Player) Api.Object.GameSnapshot
playersSelection =
    SnapshotApi.players
        (SS.succeed Player
            |> SS.with PlayerView.name
            |> SS.with PlayerView.playerNumber
            |> SS.with PlayerView.isYou
        )
