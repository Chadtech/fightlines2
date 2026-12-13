module Game.AcceptedUnitOrder exposing (selection)

import Api.Enum.Direction exposing (Direction)
import Api.Enum.ResourceKind exposing (ResourceKind)
import Api.Enum.UnitOrderKind as Kind exposing (UnitOrderKind)
import Api.Object
import Api.Object.AcceptedUnitOrder as OrderApi
import Api.Object.CrateUnload as CrateApi
import Api.Object.FactoryCargo as CargoApi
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
    , refineryFuel : Maybe Int
    , pickupGroundFreight : Maybe ResourceKind
    , factoryCargo : Maybe Order.FactoryCargo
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

        factoryCargo : SelectionSet Order.FactoryCargo Api.Object.FactoryCargo
        factoryCargo =
            SS.succeed Order.FactoryCargo
                |> SS.with CargoApi.crates
                |> SS.with (SS.mapOrFail (List.map UnitId.parse >> sequenceUnitIds) CargoApi.passengers)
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
        |> SS.with OrderApi.refineryFuel
        |> SS.with OrderApi.pickupGroundFreight
        |> SS.with (OrderApi.factoryCargo factoryCargo)
        |> SS.mapOrFail toPlannedOrder


sequenceUnitIds : List (Result String UnitId) -> Result String (List UnitId)
sequenceUnitIds =
    List.foldr (Result.map2 (::)) (Ok [])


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
            groundAction origin move order

        Kind.Move ->
            groundAction origin move order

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
    -> Result String Order.Action
groundAction origin move order =
    let
        handling :
            Maybe Order.BuildingLoad
            -> Maybe Order.SupplyHandling
        handling =
            Order.supplyHandling
                order.pickupGroundFreight
                order.crateUnloads
    in
    case Result.map handling (buildingLoad order) of
        Err reason ->
            Err reason

        Ok (Just transfer) ->
            Order.SupplyTransfer
                { route = move.path
                , destination = move.destination
                , handling = transfer
                , passengers = order.unloads
                }
                |> Ok

        Ok Nothing ->
            if order.pickupGroundFreight /= Nothing then
                Err "an accepted order both picks up and unloads freight."

            else if order.kind == Kind.Move then
                Order.Move
                    { move = move
                    , unloads = order.unloads
                    }
                    |> Ok

            else if List.isEmpty order.unloads then
                Ok (Order.Hold origin)

            else
                Order.Unload
                    { position = origin
                    , unloads = order.unloads
                    }
                    |> Ok


buildingLoad :
    AcceptedOrder
    -> Result String (Maybe Order.BuildingLoad)
buildingLoad order =
    case ( order.factoryCargo, order.refineryFuel ) of
        ( Just _, Just _ ) ->
            Err "an accepted order loads both factory cargo and refinery fuel."

        ( Just cargo, Nothing ) ->
            Ok (Just (Order.LoadingFactoryCargo cargo))

        ( Nothing, Just fuel ) ->
            if order.loadCrates <= 0 then
                Err "an accepted refinery load has no drums."

            else if fuel <= 0 then
                Err "an accepted refinery load has no fuel."

            else
                Order.LoadingRefineryFuel
                    { drums = order.loadCrates
                    , fuel = fuel
                    }
                    |> Just
                    |> Ok

        ( Nothing, Nothing ) ->
            if order.loadCrates > 0 then
                Ok (Just (Order.LoadingCrates order.loadCrates))

            else
                Ok Nothing
