module Game.AcceptedUnitOrder exposing (selection)

import Api.Enum.Direction exposing (Direction)
import Api.Enum.ResourceKind exposing (ResourceKind)
import Api.Enum.UnitOrderKind as Kind exposing (UnitOrderKind)
import Api.Object
import Api.Object.AcceptedUnitOrder as OrderApi
import Api.Object.CrateUnload as CrateApi
import Api.Object.UnloadOrder as UnloadApi
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Movement as Movement
import Game.PlannedOrder as Order exposing (PlannedOrder)
import Game.UnitId as UnitId exposing (UnitId)
import Graphql.SelectionSet as SS exposing (SelectionSet)


type alias AcceptedOrder =
    { unitId : UnitId
    , kind : UnitOrderKind
    , path : List Coordinate
    , movementCost : Int
    , direction : Maybe Direction
    , target : Maybe Coordinate
    , unloads : List Order.UnloadOrder
    , crateUnloads : List Order.CrateUnload
    , loadCrates : Int
    , pickupGroundFreight : Maybe ResourceKind
    }


selection : SelectionSet PlannedOrder Api.Object.AcceptedUnitOrder
selection =
    let
        unload : SelectionSet Order.UnloadOrder Api.Object.UnloadOrder
        unload =
            SS.succeed Order.UnloadOrder
                |> SS.with (SS.mapOrFail UnitId.parse UnloadApi.unitId)
                |> SS.with (UnloadApi.destination Coordinate.selection)

        crate : SelectionSet Order.CrateUnload Api.Object.CrateUnload
        crate =
            SS.succeed Order.CrateUnload
                |> SS.with CrateApi.cargoIndex
                |> SS.with (CrateApi.destination Coordinate.selection)
    in
    SS.succeed AcceptedOrder
        |> SS.with (SS.mapOrFail UnitId.parse OrderApi.unitId)
        |> SS.with OrderApi.kind
        |> SS.with (OrderApi.path Coordinate.selection)
        |> SS.with OrderApi.movementCost
        |> SS.with OrderApi.direction
        |> SS.with (OrderApi.target Coordinate.selection)
        |> SS.with (OrderApi.unloads unload)
        |> SS.with (OrderApi.crateUnloads crate)
        |> SS.with OrderApi.loadCrates
        |> SS.with OrderApi.pickupGroundFreight
        |> SS.mapOrFail toPlannedOrder


toPlannedOrder : AcceptedOrder -> Result String PlannedOrder
toPlannedOrder order =
    case order.path of
        origin :: _ ->
            let
                reversedPath : List Coordinate
                reversedPath =
                    List.reverse order.path

                move : Movement.Option
                move =
                    { path = order.path
                    , destination = Maybe.withDefault origin (List.head reversedPath)
                    , cost = order.movementCost
                    }

                facing : Maybe Direction
                facing =
                    case ( order.direction, reversedPath ) of
                        ( Nothing, destination :: previous :: _ ) ->
                            Direction.between previous destination

                        _ ->
                            order.direction
            in
            action origin move facing order
                |> Result.map (PlannedOrder order.unitId)

        [] ->
            Err "an accepted order has no origin."


action :
    Coordinate
    -> Movement.Option
    -> Maybe Direction
    -> AcceptedOrder
    -> Result String Order.Action
action origin move facing order =
    case order.kind of
        Kind.Hold ->
            Ok (groundAction origin move order)

        Kind.Move ->
            Ok (groundAction origin move order)

        Kind.AttackMove ->
            facing
                |> Result.fromMaybe "an accepted attack move has no facing."
                |> Result.map (Order.AttackPlan move >> Order.AttackMove)

        Kind.Ambush ->
            order.direction
                |> Result.fromMaybe "an accepted ambush has no facing."
                |> Result.map (Order.Rotation origin >> Order.Ambush)

        Kind.StandGround ->
            order.direction
                |> Result.fromMaybe "an accepted stand ground order has no facing."
                |> Result.map (Order.Rotation origin >> Order.StandGround)

        Kind.DigIn ->
            Ok (Order.DigIn origin)

        Kind.Sabotage ->
            Ok (Order.Sabotage origin)

        Kind.IndirectFire ->
            let
                indirectFire : Coordinate -> Order.Action
                indirectFire target =
                    Order.IndirectFire { position = origin, target = target }
            in
            order.target
                |> Result.fromMaybe "an accepted indirect fire order has no target."
                |> Result.map indirectFire


groundAction :
    Coordinate
    -> Movement.Option
    -> AcceptedOrder
    -> Order.Action
groundAction origin move order =
    case ( supplyHandling order, order.kind, order.unloads ) of
        ( Just handling, _, _ ) ->
            Order.SupplyTransfer
                { route = move.path
                , destination = move.destination
                , handling = handling
                , passengers = order.unloads
                }

        ( Nothing, Kind.Move, unloads ) ->
            Order.Move { move = move, unloads = unloads }

        ( Nothing, _, [] ) ->
            Order.Hold origin

        ( Nothing, _, unloads ) ->
            Order.Unload { position = origin, unloads = unloads }


supplyHandling : AcceptedOrder -> Maybe Order.SupplyHandling
supplyHandling order =
    case ( order.pickupGroundFreight, order.loadCrates > 0, order.crateUnloads ) of
        ( Just kind, _, _ ) ->
            Just (Order.PickingUpGroundFreight kind)

        ( Nothing, True, [] ) ->
            Just (Order.LoadingCrates order.loadCrates)

        ( Nothing, True, unloads ) ->
            Just (Order.LoadingCratesAfterFuelUnload order.loadCrates unloads)

        ( Nothing, False, [] ) ->
            Nothing

        ( Nothing, False, unloads ) ->
            Just (Order.UnloadingCrates unloads)
