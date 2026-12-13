module Game.Factory exposing
    ( ExitBlocker(..)
    , ExitReservations
    , Observation
    , Production
    , ProductionSlots
    , ReservationSource(..)
    , Reservations
    , RouteReservations
    , SlotAvailability(..)
    , Snapshot
    , availableCash
    , crateCount
    , deployPreview
    , deploymentExitBlocker
    , deploymentPassengers
    , deploymentSquares
    , destinationReservationAt
    , exitReservations
    , fuelRequired
    , owns
    , previewUnit
    , productCost
    , productionAt
    , reservations
    , reservedDestinations
    , reservedFuel
    , selection
    , slotAvailability
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.Direction as Facing
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.Object
import Api.Object.FactoryCrateStock as CrateApi
import Api.Object.FactorySnapshot as FactoryApi
import Dict exposing (Dict)
import Game.Building as Building exposing (Building)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.Price as Price exposing (Price)
import Game.Factory.QueuedUnit as QueuedUnit exposing (QueuedUnit)
import Game.FuelReserve as FuelReserve exposing (FuelReserve)
import Game.Map as Map exposing (Map)
import Game.Movement as Movement
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.PlannedTransport as PlannedTransport
import Game.Purse as Purse exposing (Purse)
import Game.SpriteFacing as UnitSpriteFacing
import Game.Terrain exposing (Terrain)
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Fuel as Fuel
import Game.Unit.Location as Location
import Game.UnitId exposing (UnitId)
import Game.UnitStats exposing (UnitStats)
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Util.List as ListUtil


type alias Snapshot =
    { buildTurns : Int
    , productionSlots : Int
    , catalog : List Price
    , units : List QueuedUnit
    , cratePrice : Dollars
    , crateStock : List CrateStock
    }


type alias CrateStock =
    { factory : Coordinate
    , count : Int
    }


type alias Observation =
    { stock : Snapshot
    , submitted : Plan
    }


type alias Production =
    { building : List QueuedUnit
    , ready : List QueuedUnit
    , purchases : List ( Int, Plan.Purchase )
    , slots : ProductionSlots
    }


type alias ProductionSlots =
    { used : Int
    , total : Int
    }


type SlotAvailability
    = Available
    | LastSlot
    | SlotsFull


{-| Exits and routes share planned arrivals, unloads and deployments.
Every visible unit occupies its starting square at deployment time.
Only friendlies that stay in place reserve that square for movement.
-}
type alias Reservations =
    { exits : ExitReservations
    , routes : RouteReservations
    }


type ExitReservations
    = ExitReservations
        { occupied : Dict Coordinate.Key UnitId
        , planned : List Reservation
        }


type RouteReservations
    = RouteReservations
        { destinations : List Reservation
        , passengers : List UnitId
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
        crateStock : SelectionSet CrateStock Api.Object.FactoryCrateStock
        crateStock =
            SS.succeed CrateStock
                |> SS.with (CrateApi.factory Coordinate.selection)
                |> SS.with CrateApi.count

        stock : SelectionSet Snapshot Api.Object.FactorySnapshot
        stock =
            SS.succeed Snapshot
                |> SS.with FactoryApi.buildTurns
                |> SS.with FactoryApi.productionSlots
                |> SS.with (FactoryApi.catalog Price.selection)
                |> SS.with (FactoryApi.units QueuedUnit.selection)
                |> SS.with (SS.map Dollars.fromInt FactoryApi.cratePrice)
                |> SS.with (FactoryApi.crateStock crateStock)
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


crateCount : Coordinate -> Snapshot -> Int
crateCount factory snapshot =
    ListUtil.find (\stock -> stock.factory == factory) snapshot.crateStock
        |> Maybe.map .count
        |> Maybe.withDefault 0


{-| Include draft or submitted purchases alongside unfinished units.
The ready list never holds a production slot.
-}
productionAt : Coordinate -> Snapshot -> Plan -> Production
productionAt position stock plan =
    let
        ( ready, building ) =
            stock.units
                |> List.filter (QueuedUnit.atFactory position)
                |> List.partition QueuedUnit.isReady

        -- Revocation uses the index in the full purchase list.
        purchases : List ( Int, Plan.Purchase )
        purchases =
            Plan.purchases plan
                |> List.indexedMap Tuple.pair
                |> List.filter (\( _, purchase ) -> purchase.factory == position)

        reserved : Int
        reserved =
            purchases
                |> List.filter (Tuple.second >> .product >> usesSlot)
                |> List.length
    in
    { building = building
    , ready = ready
    , purchases = purchases
    , slots =
        { used = List.length building + reserved
        , total = stock.productionSlots
        }
    }


usesSlot : Plan.Product -> Bool
usesSlot product =
    case product of
        Plan.UnitProduct _ ->
            True

        Plan.SupplyCrate ->
            False


slotAvailability :
    ProductionSlots
    -> Plan.Product
    -> SlotAvailability
slotAvailability slots product =
    if not (usesSlot product) then
        Available

    else if slots.used >= slots.total then
        SlotsFull

    else if slots.used + 1 == slots.total then
        LastSlot

    else
        Available


productCost : Snapshot -> Plan.Product -> Maybe Dollars
productCost snapshot product =
    case product of
        Plan.UnitProduct kind ->
            Price.costOf kind snapshot.catalog

        Plan.SupplyCrate ->
            Just snapshot.cratePrice


availableCash : Purse -> Snapshot -> Plan -> Dollars
availableCash purse stock plan =
    let
        reserved : Int
        reserved =
            Plan.purchases plan
                |> List.filterMap
                    (.product >> productCost stock)
                |> List.map Dollars.toInt
                |> List.sum
    in
    Dollars.fromInt (Dollars.toInt (Purse.dollars purse) - reserved)


reservedFuel : List UnitStats -> List QueuedUnit -> Plan -> Int
reservedFuel stats units plan =
    units
        |> List.filter (\unit -> Plan.deploymentFor unit.id plan /= Nothing)
        |> List.map (\unit -> fuelRequired stats unit.kind)
        |> List.sum


fuelRequired : List UnitStats -> UnitKind -> Int
fuelRequired stats kind =
    statsFor stats kind
        |> Maybe.andThen .fuel
        |> Maybe.map .maximum
        |> Maybe.withDefault 0


deploymentSquares :
    Map
    -> List Movement.Rule
    -> ExitReservations
    -> QueuedUnit
    -> List Coordinate
deploymentSquares map rules reserved unit =
    let
        blocker : Coordinate -> Maybe ExitBlocker
        blocker =
            deploymentExitBlocker map rules reserved unit
    in
    factorySquares unit.factory
        |> List.filter (blocker >> (==) Nothing)


deploymentExitBlocker :
    Map
    -> List Movement.Rule
    -> ExitReservations
    -> QueuedUnit
    -> Coordinate
    -> Maybe ExitBlocker
deploymentExitBlocker map rules (ExitReservations exits) unit =
    let
        reservedAt : Coordinate -> Maybe ReservationSource
        reservedAt =
            reservationAt (reservedByOther unit.id) exits.planned

        squares : List Coordinate
        squares =
            factorySquares unit.factory

        rule : Maybe Movement.Rule
        rule =
            Movement.ruleFor unit.kind rules

        outsideMap : Coordinate -> Bool
        outsideMap position =
            (position.x < 0)
                || (position.y < 0)
                || (position.x >= map.width)
                || (position.y >= map.height)

        blocker : Coordinate -> Maybe ExitBlocker
        blocker position =
            if outsideMap position then
                Just ExitOutsideMap

            else if not (List.member position squares) then
                Just ExitNotBesideFactory

            else
                case Dict.get (Coordinate.key position) exits.occupied of
                    Just id ->
                        Just (ExitOccupied id)

                    Nothing ->
                        case reservedAt position of
                            Just reservation ->
                                Just (ExitReserved reservation)

                            Nothing ->
                                exitTerrainBlocker
                                    rule
                                    (Map.terrainAt map position)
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


{-| A saved deployment claims its exit and destination for
other units. Neither claim should block its own validation.
-}
reservedByOther : UnitId -> ReservationSource -> Bool
reservedByOther id source =
    case source of
        FactoryExit owner ->
            owner /= id

        FactoryDestination owner ->
            owner /= id

        _ ->
            True


reservationAt :
    (ReservationSource -> Bool)
    -> List Reservation
    -> Coordinate
    -> Maybe ReservationSource
reservationAt blocks reserved position =
    let
        blocksSquare : Reservation -> Bool
        blocksSquare reservation =
            (reservation.position == position)
                && blocks reservation.source
    in
    ListUtil.find blocksSquare reserved
        |> Maybe.map .source


destinationReservationAt :
    RouteReservations
    -> QueuedUnit
    -> Coordinate
    -> Maybe ReservationSource
destinationReservationAt (RouteReservations routes) unit =
    reservationAt
        (blocksRoute routes.passengers unit)
        routes.destinations


reservedDestinations :
    RouteReservations
    -> QueuedUnit
    -> List Coordinate
reservedDestinations (RouteReservations routes) unit =
    routes.destinations
        |> List.filter (.source >> blocksRoute routes.passengers unit)
        |> List.map .position


{-| A truck can finish its route on a passenger, but its
starting square must be free before movement begins.
-}
blocksRoute :
    List UnitId
    -> QueuedUnit
    -> ReservationSource
    -> Bool
blocksRoute passengers unit source =
    let
        canPickUp : UnitId -> Bool
        canPickUp id =
            (unit.kind == UnitKind.Truck)
                && List.member id passengers
    in
    case source of
        StationaryUnit id ->
            not (canPickUp id)

        UnitArrival id ->
            not (canPickUp id)

        _ ->
            reservedByOther unit.id source


{-| A pickup is the only way a saved deployment can share a
destination with a battlefield order. Aboard units can also
have holds at their carrier's origin, so exclude them.
-}
deploymentPassengers :
    List Unit
    -> List PlannedOrder
    -> Plan.Deployment
    -> List UnitId
deploymentPassengers units orders deployment =
    let
        destination : Coordinate
        destination =
            Plan.finalPosition deployment

        meetsTruck : PlannedOrder -> Bool
        meetsTruck order =
            PlannedOrder.destination order == destination

        arriving : List UnitId
        arriving =
            orders
                |> List.filter meetsTruck
                |> List.map .unitId
    in
    units
        |> List.filter (\unit -> List.member unit.id arriving)
        |> List.filter (PlannedTransport.canBePickedUp orders)
        |> List.map .id


exitReservations :
    List Unit
    -> List PlannedOrder
    -> List Plan.Deployment
    -> ExitReservations
exitReservations units orders deployments =
    let
        occupy :
            Unit
            -> Dict Coordinate.Key UnitId
            -> Dict Coordinate.Key UnitId
        occupy unit occupied =
            case Unit.mapPosition unit of
                Just position ->
                    Dict.insert (Coordinate.key position) unit.id occupied

                Nothing ->
                    occupied

        arrival : PlannedOrder -> Reservation
        arrival order =
            { position = PlannedOrder.destination order
            , source = UnitArrival order.unitId
            }

        arrivals : List Reservation
        arrivals =
            orders
                |> List.filter PlannedOrder.isMoving
                |> List.map arrival

        passengerReservations : PlannedOrder -> List Reservation
        passengerReservations order =
            PlannedOrder.unloads order
                |> List.map
                    (\unload ->
                        { position = unload.destination
                        , source =
                            PassengerUnload
                                { truckId = order.unitId
                                , passengerId = unload.unitId
                                }
                        }
                    )

        factoryReservations : Plan.Deployment -> List Reservation
        factoryReservations deployment =
            [ { position = deployment.destination
              , source = FactoryExit deployment.unitId
              }
            , { position = Plan.finalPosition deployment
              , source = FactoryDestination deployment.unitId
              }
            ]

        planned : List Reservation
        planned =
            List.concat
                [ arrivals
                , List.concatMap passengerReservations orders
                , List.concatMap factoryReservations deployments
                ]
    in
    ExitReservations
        { occupied = List.foldr occupy Dict.empty units
        , planned = planned
        }


reservations :
    PlayerNumber
    -> List Unit
    -> List PlannedOrder
    -> List Plan.Deployment
    -> Reservations
reservations player units orders deployments =
    let
        ((ExitReservations exits) as reservedExits) =
            exitReservations units orders deployments

        friendly : List Unit
        friendly =
            List.filter (\unit -> unit.playerNumber == player) units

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
                        orders
            in
            Unit.mapPosition unit
                |> Maybe.andThen
                    (\position ->
                        if leaves position then
                            Nothing

                        else
                            Just
                                { position = position
                                , source = StationaryUnit unit.id
                                }
                    )

        stationary : List Reservation
        stationary =
            List.filterMap stationaryReservation friendly

        passengers : List UnitId
        passengers =
            friendly
                |> List.filter (PlannedTransport.canBePickedUp orders)
                |> List.map .id
    in
    { exits = reservedExits
    , routes =
        RouteReservations
            { destinations = stationary ++ exits.planned
            , passengers = passengers
            }
    }


statsFor : List UnitStats -> UnitKind -> Maybe UnitStats
statsFor stats kind =
    ListUtil.find (\spec -> spec.movement.kind == kind) stats


previewUnit :
    PlayerNumber
    -> List UnitStats
    -> FuelReserve
    -> QueuedUnit
    -> Maybe Unit
previewUnit player stats reserve queued =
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
                    , fuel =
                        if FuelReserve.usesRefineries reserve then
                            spec.fuel

                        else
                            Maybe.map (Fuel.setCurrent 0) spec.fuel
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
    statsFor stats queued.kind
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
