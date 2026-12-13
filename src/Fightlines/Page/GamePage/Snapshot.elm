module Fightlines.Page.GamePage.Snapshot exposing
    ( Snapshot
    , selection
    )

import Api.Object
import Api.Object.GameSnapshot as SnapshotApi
import Api.Object.Scenario as Scenario
import Game.AcceptedUnitOrder as AcceptedUnitOrder
import Game.BattlefieldSnapshot as BattlefieldSnapshot
import Game.Coordinate as Coordinate
import Game.Factory as Factory
import Game.Finances as Finances exposing (Finances)
import Game.FuelReserve as FuelReserve exposing (FuelReserve)
import Game.Inactivity as Inactivity exposing (Inactivity)
import Game.PlannedOrder exposing (PlannedOrder)
import Game.Supply as Supply
import Game.Turn as Turn
import Game.TurnPlayback as TurnPlayback
import Game.Unit as Unit
import Graphql.SelectionSet as SS exposing (SelectionSet)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Snapshot =
    { inactivity : Inactivity
    , finances : Finances
    , fuelReserve : FuelReserve
    , factory : Factory.Observation
    , battlefield : BattlefieldSnapshot.Snapshot
    , supplyRules : Supply.Rules
    , turn : Turn.Snapshot
    , playbackFrames : List TurnPlayback.Frame
    , acceptedUnitOrders : Maybe (List PlannedOrder)
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


selection : SelectionSet Snapshot Api.Object.GameSnapshot
selection =
    SS.succeed Snapshot
        |> SS.with Inactivity.selection
        |> SS.with Finances.selection
        |> SS.with FuelReserve.selection
        |> SS.with (SnapshotApi.factory Factory.selection)
        |> SS.with BattlefieldSnapshot.selection
        |> SS.with (SnapshotApi.scenario (Scenario.supplyRules Supply.rulesSelection))
        |> SS.with Turn.selection
        |> SS.with (TurnPlayback.selection Unit.liveSelection Coordinate.selection)
        |> SS.with (SnapshotApi.acceptedUnitOrders AcceptedUnitOrder.selection)
