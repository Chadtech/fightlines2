module Game.Factory exposing
    ( ExitBlocker(..)
    , ExitContext
    , Observation
    , ReservationSource(..)
    , Snapshot
    , availableCash
    , deployPreview
    , deploymentExitBlocker
    , deploymentSquares
    , destinationReservationAt
    , owns
    , previewUnit
    , reservedDestinations
    , selection
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.Direction as Facing
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.Object
import Api.Object.FactorySnapshot as FactoryApi
import Game.Building as Building exposing (Building)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.Price as Price exposing (Price)
import Game.Factory.QueuedUnit as QueuedUnit exposing (QueuedUnit)
import Game.Map as Map exposing (Map)
import Game.Movement as Movement
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.Purse as Purse exposing (Purse)
import Game.SpriteFacing as UnitSpriteFacing
import Game.Terrain exposing (Terrain)
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Location as Location
import Game.UnitId exposing (UnitId)
import Game.UnitStats exposing (UnitStats)
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Util.List as ListUtil


type alias Snapshot =
    { buildTurns : Int
    , catalog : List Price
    , units : List QueuedUnit
    }


type alias Observation =
    { stock : Snapshot
    , submitted : Plan
    }


type alias ExitContext =
    { map : Map
    , rules : List Movement.Rule
    , ownPlayer : PlayerNumber
    , units : List Unit
    , orders : List PlannedOrder
    , deployments : List Plan.Deployment
    }


type ExitBlocker
    = ExitOutsideMap
    | ExitNotBesideFactory
    | ExitOccupied UnitId
    | ExitReserved ReservationSource
    | ExitImpassable Terrain
    | ExitMovementRuleMissing


type ReservationSource
    = StationaryUnit UnitId
    | UnitArrival UnitId
    | PassengerUnload { truckId : UnitId, passengerId : UnitId }
    | FactoryExit UnitId
    | FactoryDestination UnitId


type alias Reservation =
    { position : Coordinate
    , source : ReservationSource
    }


selection : SelectionSet Observation Api.Object.FactorySnapshot
selection =
    let
        stock : SelectionSet Snapshot Api.Object.FactorySnapshot
        stock =
            SS.succeed Snapshot
                |> SS.with FactoryApi.buildTurns
                |> SS.with (FactoryApi.catalog Price.selection)
                |> SS.with (FactoryApi.units QueuedUnit.selection)
    in
    SS.succeed Observation
        |> SS.with stock
        |> SS.with (FactoryApi.submitted Plan.selection)


owns : PlayerNumber -> List Building -> Coordinate -> Bool
owns player buildings position =
    List.any
        (\building ->
            (building.kind == BuildingKind.Factory)
                && (building.position == position)
                && (building.owner == Just player)
                && not (Building.isDestroyed building)
        )
        buildings


availableCash : Purse -> List Price -> Plan -> Dollars
availableCash purse catalog plan =
    let
        reserved : Int
        reserved =
            Plan.purchases plan
                |> List.filterMap
                    (\purchase -> Price.costOf purchase.kind catalog)
                |> List.map Dollars.toInt
                |> List.sum
    in
    Dollars.fromInt (Dollars.toInt (Purse.dollars purse) - reserved)


deploymentSquares : ExitContext -> QueuedUnit -> List Coordinate
deploymentSquares context unit =
    let
        blocker : Coordinate -> Maybe ExitBlocker
        blocker =
            deploymentExitBlocker context unit
    in
    factorySquares unit.factory
        |> List.filter (blocker >> (==) Nothing)


deploymentExitBlocker : ExitContext -> QueuedUnit -> Coordinate -> Maybe ExitBlocker
deploymentExitBlocker context unit =
    let
        reservedAt : Coordinate -> Maybe ReservationSource
        reservedAt =
            destinationReservationAt context

        occupiedAt : Coordinate -> Maybe Unit
        occupiedAt position =
            ListUtil.find (\other -> Unit.mapPosition other == Just position) context.units

        exits : List Coordinate
        exits =
            factorySquares unit.factory

        rule : Maybe Movement.Rule
        rule =
            Movement.ruleFor unit.kind context.rules

        outsideMap : Coordinate -> Bool
        outsideMap position =
            (position.x < 0)
                || (position.y < 0)
                || (position.x >= context.map.width)
                || (position.y >= context.map.height)

        blocker : Coordinate -> Maybe ExitBlocker
        blocker position =
            if outsideMap position then
                Just ExitOutsideMap

            else if not (List.member position exits) then
                Just ExitNotBesideFactory

            else
                case occupiedAt position of
                    Just other ->
                        Just (ExitOccupied other.id)

                    Nothing ->
                        case reservedAt position of
                            Just reservation ->
                                Just (ExitReserved reservation)

                            Nothing ->
                                exitTerrainBlocker rule (Map.terrainAt context.map position)
    in
    blocker


factorySquares : Coordinate -> List Coordinate
factorySquares factory =
    Direction.all
        |> List.map (Direction.step factory)
        |> (::) factory


exitTerrainBlocker : Maybe Movement.Rule -> Terrain -> Maybe ExitBlocker
exitTerrainBlocker movementRule terrain =
    case movementRule of
        Just rule ->
            let
                passable : Bool
                passable =
                    List.any
                        (\entry ->
                            (entry.terrain == terrain)
                                && (entry.cost > 0)
                                && (entry.cost <= rule.budget)
                        )
                        rule.terrainCosts
            in
            if passable then
                Nothing

            else
                Just (ExitImpassable terrain)

        Nothing ->
            Just ExitMovementRuleMissing


destinationReservationAt : ExitContext -> Coordinate -> Maybe ReservationSource
destinationReservationAt context position =
    let
        reserved : List Reservation
        reserved =
            reservations context
    in
    reserved
        |> ListUtil.find (\reservation -> reservation.position == position)
        |> Maybe.map .source


reservedDestinations : ExitContext -> List Coordinate
reservedDestinations context =
    List.map .position (reservations context)


reservations : ExitContext -> List Reservation
reservations context =
    let
        stationaryReservation : Unit -> Maybe Reservation
        stationaryReservation unit =
            let
                leaves : Coordinate -> Bool
                leaves position =
                    List.any
                        (\order ->
                            (order.unitId == unit.id)
                                && (PlannedOrder.destination order
                                        /= position
                                   )
                        )
                        context.orders
            in
            Unit.mapPosition unit
                |> Maybe.andThen
                    (\position ->
                        if leaves position then
                            Nothing

                        else
                            Just { position = position, source = StationaryUnit unit.id }
                    )

        arrivals : List Reservation
        arrivals =
            context.orders
                |> List.filter PlannedOrder.isMoving
                |> List.map
                    (\order ->
                        { position = PlannedOrder.destination order
                        , source = UnitArrival order.unitId
                        }
                    )

        passengerReservations : PlannedOrder -> List Reservation
        passengerReservations order =
            PlannedOrder.unloads order
                |> List.map
                    (\unload ->
                        { position = unload.destination
                        , source = PassengerUnload { truckId = order.unitId, passengerId = unload.unitId }
                        }
                    )

        unloads : List Reservation
        unloads =
            List.concatMap passengerReservations context.orders

        factoryReservations : Plan.Deployment -> List Reservation
        factoryReservations deployment =
            [ { position = deployment.destination, source = FactoryExit deployment.unitId }
            , { position = Plan.finalPosition deployment, source = FactoryDestination deployment.unitId }
            ]

        deployments : List Reservation
        deployments =
            List.concatMap factoryReservations context.deployments

        stationary : List Reservation
        stationary =
            -- An enemy's current position can be a movement destination. The
            -- opening deployment square still has to be visibly unoccupied.
            context.units
                |> List.filter (\unit -> unit.playerNumber == context.ownPlayer)
                |> List.filterMap stationaryReservation
    in
    List.concat [ stationary, arrivals, unloads, deployments ]


previewUnit : PlayerNumber -> List UnitStats -> QueuedUnit -> Maybe Unit
previewUnit player stats queued =
    let
        makeUnit : UnitStats -> Unit
        makeUnit spec =
            { id = queued.id
            , combatFacing = Nothing
            , combatState = Nothing
            , playerNumber = player
            , kind = queued.kind
            , direction =
                if queued.kind == UnitKind.Truck then
                    Nothing

                else if player == PlayerNumber.Player1 then
                    Just Facing.East

                else
                    Just Facing.West
            , spriteFacing =
                if player == PlayerNumber.Player1 then
                    SpriteFacing.Right

                else
                    SpriteFacing.Left
            , resources =
                Just
                    { hitPoints = { current = spec.maximumHitPoints, maximum = spec.maximumHitPoints }
                    , supplies = spec.supplies
                    , fuel = spec.fuel
                    , supplyCargo = []
                    , exhaustionTurnsRemaining = Nothing
                    }
            , cargoCapacity = spec.cargoCapacity
            , destroyed = False
            , combatRules = spec.combat
            , entrenchment = Entrenchment.Exposed
            , location = Location.OnMap queued.factory
            }
    in
    stats
        |> ListUtil.find (\spec -> spec.movement.kind == queued.kind)
        |> Maybe.map makeUnit


deployPreview : Coordinate -> Coordinate -> Unit -> Unit
deployPreview factory square unit =
    let
        deployed : Unit
        deployed =
            Unit.setOnMap square unit
    in
    case Direction.between factory square of
        Just direction ->
            if unit.kind == UnitKind.Truck then
                Unit.setSpriteFacing
                    (UnitSpriteFacing.turn (Just direction) unit.spriteFacing)
                    deployed

            else
                Unit.faceDirection (Just direction) deployed

        Nothing ->
            deployed
