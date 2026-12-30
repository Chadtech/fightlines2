module Game.PlannedTransport exposing
    ( DismountedInfantry
    , InvariantViolation(..)
    , Occupancy
    , attackReservations
    , boardingPassengers
    , canLoadAtDeparture
    , cargoRoom
    , dismountedInfantry
    , hasCargo
    , isDismounting
    , loadingTarget
    , moveOrders
    , moveReceiver
    , occupancy
    , planningUnit
    , receivingLoad
    , validBoardingGroup
    , withoutStalePassengerHolds
    )

import Api.Enum.UnitKind as Kind
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Map as Map exposing (Map)
import Game.Movement as Movement
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Location as Location
import Game.Unit.Supplies as Supplies exposing (Supplies)
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitResources as UnitResources
import InvariantCheck as IC exposing (InvariantCheck)
import Util.List as ListUtil



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| Destination occupancy for one unit after accounting for saved orders.
Moving units meet compatible boarding partners at their arrival squares.
Departures free their origins. Passenger exits stay reserved until follow-up movement.
-}
type alias Occupancy =
    { reserved : List Coordinate
    , units : List Unit
    }


type alias DismountedInfantry =
    { unit : Unit
    , destination : Coordinate
    }


type InvariantViolation
    = CarrierNotFound
        { passengerId : UnitId
        , carrierId : UnitId
        }
    | CarrierNotOnMap
        { passengerId : UnitId
        , carrierId : UnitId
        }
    | ReceiverHasNoPosition UnitId
    | UnloadPassengerNotFound UnitId
    | UnloadPassengerNotAboard { passengerId : UnitId, truckId : UnitId }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


occupancy : List Unit -> Unit -> List PlannedOrder -> Occupancy
occupancy units unit drafts =
    { reserved = reservedDestinations units unit drafts
    , units = destinationUnits units drafts
    }


{-| Attack moves never board. Other allied destinations block a
stop regardless of truck capacity or pickup eligibility.
-}
attackReservations : List Unit -> Unit -> List PlannedOrder -> List Coordinate
attackReservations units unit drafts =
    let
        otherAlly : Unit -> Bool
        otherAlly other =
            (other.playerNumber == unit.playerNumber) && (other.id /= unit.id)

        occupied : List Coordinate
        occupied =
            destinationUnits units drafts
                |> List.filter otherAlly
                |> List.filterMap Unit.mapPosition

        arrivals : List Coordinate
        arrivals =
            drafts
                |> List.filter (\order -> order.unitId /= unit.id)
                |> List.map PlannedOrder.destination
    in
    occupied ++ arrivals ++ passengerExits unit drafts


{-| Project an infantry's planned dismount for local order planning. The board and cargo
remain authoritative until playback; previews reserve the actual unloading cost.
-}
planningUnit : Map -> List PlannedOrder -> Unit -> Unit
planningUnit map drafts unit =
    let
        exit : Maybe PlannedOrder.UnloadOrder
        exit =
            drafts
                |> List.concatMap PlannedOrder.unloads
                |> ListUtil.find (\unload -> unload.unitId == unit.id)

        dismount : PlannedOrder.UnloadOrder -> Unit
        dismount unload =
            let
                spendUnloading : UnitResources.UnitResources -> UnitResources.UnitResources
                spendUnloading resources =
                    let
                        supplies : Supplies
                        supplies =
                            resources.supplies

                        cost : Int
                        cost =
                            Movement.supplyCost
                                map
                                supplies
                                [ unload.destination, unload.destination ]
                    in
                    UnitResources.setSupplies
                        (Supplies.setCurrent (supplies.current - cost) supplies)
                        resources
            in
            unit
                |> Unit.setLocation (Location.dismounting unload.destination)
                |> Unit.mapResources spendUnloading
    in
    if (unit.kind == Kind.Infantry) && (Unit.carrierId unit /= Nothing) then
        exit
            |> Maybe.map dismount
            |> Maybe.withDefault unit

    else
        unit


{-| A projected infantry is on the map while its physical unit is still aboard.
-}
isDismounting : List Unit -> Unit -> Bool
isDismounting units unit =
    let
        wasAboard : Bool
        wasAboard =
            units
                |> ListUtil.find (\original -> original.id == unit.id)
                |> Maybe.andThen Unit.carrierId
                |> (/=) Nothing
    in
    (unit.kind == Kind.Infantry) && Unit.onMap unit && wasAboard


{-| A shared destination requires a compatible order from every
ally there, including the truck and all incoming passengers.
-}
validBoardingGroup :
    List Unit
    -> List PlannedOrder
    -> Coordinate
    -> Bool
validBoardingGroup allies drafts position =
    let
        arrivals : List Unit
        arrivals =
            destinationUnits allies drafts
                |> List.filter (\unit -> Unit.mapPosition unit == Just position)

        canLoad : Unit -> Bool
        canLoad unit =
            canBoardWithOrder drafts unit
                && canBoardAt allies unit position drafts
    in
    (List.length arrivals > 1) && List.all canLoad arrivals


canBoardAt :
    List Unit
    -> Unit
    -> Coordinate
    -> List PlannedOrder
    -> Bool
canBoardAt units mover position drafts =
    case loadingTarget units mover position drafts of
        Just target ->
            boardingSpace units mover target drafts

        Nothing ->
            False


{-| Several passengers can meet one truck at its planned destination.
Another truck cannot claim any of those passengers at the same square.
-}
loadingTarget :
    List Unit
    -> Unit
    -> Coordinate
    -> List PlannedOrder
    -> Maybe Unit
loadingTarget units mover destination drafts =
    let
        projected : List Unit
        projected =
            destinationUnits units drafts

        otherTruckAtDestination : Unit -> Bool
        otherTruckAtDestination unit =
            (unit.kind == Kind.Truck)
                && (unit.id /= mover.id)
                && (unit.playerNumber == mover.playerNumber)
                && (Unit.mapPosition unit == Just destination)

        competingPickup : Bool
        competingPickup =
            (mover.kind == Kind.Truck)
                && List.any otherTruckAtDestination projected
    in
    if competingPickup then
        Nothing

    else
        Unit.loadingTarget
            (List.filter (canBoardWithOrder drafts) projected)
            mover
            destination


{-| An unordered passenger at the pickup square will hold by default.
Count that berth even after the player revokes an automatic hold.
-}
boardingPassengers : List Unit -> UnitId -> List PlannedOrder -> List UnitId
boardingPassengers units truckId drafts =
    let
        arrivals : List Unit
        arrivals =
            destinationUnits units drafts
                |> List.filter (canBoardWithOrder drafts)

        boardsTruck : Unit -> Bool
        boardsTruck passenger =
            Unit.mapPosition passenger
                |> Maybe.andThen (Unit.loadingTarget arrivals passenger)
                |> Maybe.map .id
                |> (==) (Just truckId)
    in
    arrivals
        |> List.filter Unit.canRide
        |> List.filter boardsTruck
        |> List.map .id


{-| Shared berths available for freight after existing cargo and planned
boarding. Planned exits free space before freight loads. The server accounts
for blocked exits when the turn resolves.
-}
cargoRoom : List Unit -> Unit -> List PlannedOrder -> Int
cargoRoom units truck drafts =
    let
        passengers : Int
        passengers =
            List.filter (\passenger -> Unit.carrierId passenger == Just truck.id) units
                |> List.length

        incoming : Int
        incoming =
            boardingPassengers units truck.id drafts
                |> List.length
    in
    max 0
        (truck.cargoCapacity
            - passengers
            - Unit.freightCount truck
            - incoming
            + unloadingBerths truck.id drafts
        )


{-| A crate loaded before movement must fit before any unload
and leave space for the pickups already ordered at arrival.
-}
canLoadAtDeparture : List Unit -> Unit -> List PlannedOrder -> Bool
canLoadAtDeparture units truck drafts =
    let
        room : Int
        room =
            cargoRoom units truck drafts
    in
    (room > unloadingBerths truck.id drafts)
        && (room > reservedLoads truck.id drafts)


reservedLoads : UnitId -> List PlannedOrder -> Int
reservedLoads truckId drafts =
    let
        loadingCount : PlannedOrder -> Int
        loadingCount order =
            case order.action of
                PlannedOrder.SupplyTransfer plan ->
                    PlannedOrder.loadingBerths plan

                _ ->
                    0
    in
    ListUtil.find (\order -> order.unitId == truckId) drafts
        |> Maybe.map loadingCount
        |> Maybe.withDefault 0


unloadingBerths : UnitId -> List PlannedOrder -> Int
unloadingBerths truckId drafts =
    let
        departingCargo : PlannedOrder -> Int
        departingCargo order =
            List.length (PlannedOrder.unloads order)
                + List.length (PlannedOrder.crateUnloads order)
    in
    drafts
        |> ListUtil.find (\order -> order.unitId == truckId)
        |> Maybe.map departingCargo
        |> Maybe.withDefault 0


receivingLoad : List Unit -> Unit -> List PlannedOrder -> Bool
receivingLoad units unit drafts =
    let
        receives : PlannedOrder -> Bool
        receives plan =
            if not (PlannedOrder.isMoving plan) || PlannedOrder.isAttackMove plan then
                False

            else
                case ListUtil.find (\mover -> mover.id == plan.unitId) units of
                    Just mover ->
                        if Unit.carrierId mover == Just unit.id then
                            True

                        else
                            loadingTarget
                                units
                                mover
                                (PlannedOrder.destination plan)
                                drafts
                                |> Maybe.map .id
                                |> (==) (Just unit.id)

                    Nothing ->
                        False
    in
    List.any receives drafts


hasCargo : List Unit -> Unit -> Bool
hasCargo units truck =
    let
        hasPassengers : Bool
        hasPassengers =
            List.any (\passenger -> Unit.carrierId passenger == Just truck.id) units

        hasFreight : Bool
        hasFreight =
            Unit.freightCount truck > 0
    in
    hasPassengers || hasFreight


{-| Save the mover and its receiving order together. A broken required carrier
or receiving hold keeps the existing drafts and reports the failed assumption.
A move without a boarding partner is an ordinary successful move.
-}
moveOrders :
    List Unit
    -> Unit
    -> Movement.Option
    -> List PlannedOrder
    -> InvariantCheck InvariantViolation (List PlannedOrder)
moveOrders units unit move drafts =
    let
        saveWithReceiver : Maybe Unit -> InvariantCheck InvariantViolation (List PlannedOrder)
        saveWithReceiver receiver =
            let
                retained : List PlannedOrder
                retained =
                    List.filter
                        (\plan ->
                            (plan.unitId /= unit.id)
                                && (Just plan.unitId /= Maybe.map .id receiver)
                        )
                        drafts

                order : PlannedOrder
                order =
                    { unitId = unit.id
                    , action = PlannedOrder.Move { move = move, unloads = [] }
                    }

                receiverOrder : Unit -> Maybe PlannedOrder
                receiverOrder target =
                    case ListUtil.find (\plan -> plan.unitId == target.id) drafts of
                        Just plan ->
                            case plan.action of
                                PlannedOrder.SupplyTransfer _ ->
                                    Just plan

                                PlannedOrder.Unload _ ->
                                    Just plan

                                _ ->
                                    if PlannedOrder.isMoving plan then
                                        Just plan

                                    else
                                        PlannedOrder.hold units target

                        Nothing ->
                            PlannedOrder.hold units target
            in
            case receiver of
                Just target ->
                    case receiverOrder target of
                        Just receivingOrder ->
                            IC.happy (order :: receivingOrder :: retained)

                        Nothing ->
                            IC.violated (ReceiverHasNoPosition target.id) drafts

                Nothing ->
                    case Unit.carrierId unit of
                        Just _ ->
                            -- The carrier lookup already retains its diagnostic.
                            -- Without it, there is no transport move to save.
                            IC.happy drafts

                        Nothing ->
                            IC.happy (order :: retained)
    in
    moveReceiver units unit move drafts |> IC.andThen saveWithReceiver


{-| No boarding partner is expected on an ordinary move. An explicit carrier
identity, however, must resolve to a carrier on the map.
-}
moveReceiver :
    List Unit
    -> Unit
    -> Movement.Option
    -> List PlannedOrder
    -> InvariantCheck InvariantViolation (Maybe Unit)
moveReceiver units unit move drafts =
    case Unit.carrierId unit of
        Just carrierId ->
            let
                relationship :
                    { passengerId : UnitId
                    , carrierId : UnitId
                    }
                relationship =
                    { passengerId = unit.id
                    , carrierId = carrierId
                    }
            in
            case ListUtil.find (\truck -> truck.id == carrierId) units of
                Just carrier ->
                    if Unit.onMap carrier then
                        IC.happy (Just carrier)

                    else
                        IC.violated (CarrierNotOnMap relationship) Nothing

                Nothing ->
                    IC.violated (CarrierNotFound relationship) Nothing

        Nothing ->
            IC.happy (loadingTarget units unit move.destination drafts)


{-| Drop aboard holds superseded by an infantry order from a planned exit.
Other units' orders remain unchanged.
-}
withoutStalePassengerHolds : Map -> List Unit -> List PlannedOrder -> List PlannedOrder
withoutStalePassengerHolds map units drafts =
    let
        staleHold : PlannedOrder -> Bool
        staleHold order =
            case ListUtil.find (\unit -> unit.id == order.unitId) units of
                Just unit ->
                    let
                        planned : Unit
                        planned =
                            planningUnit map drafts unit
                    in
                    (Unit.carrierId unit /= Nothing)
                        && Unit.onMap planned
                        && (List.head (PlannedOrder.path order) /= Unit.mapPosition planned)

                Nothing ->
                    False
    in
    List.filter (not << staleHold) drafts


dismountedInfantry :
    List Unit
    -> PlannedOrder
    -> InvariantCheck InvariantViolation (List DismountedInfantry)
dismountedInfantry units order =
    let
        infantryAtExit :
            PlannedOrder.UnloadOrder
            -> InvariantCheck InvariantViolation (Maybe DismountedInfantry)
        infantryAtExit exit =
            case ListUtil.find (\unit -> unit.id == exit.unitId) units of
                Just unit ->
                    if Unit.carrierId unit /= Just order.unitId then
                        IC.violated
                            (UnloadPassengerNotAboard
                                { passengerId = exit.unitId
                                , truckId = order.unitId
                                }
                            )
                            Nothing

                    else if unit.kind == Kind.Infantry then
                        IC.happy (Just { unit = unit, destination = exit.destination })

                    else
                        IC.happy Nothing

                Nothing ->
                    IC.violated (UnloadPassengerNotFound exit.unitId) Nothing

        collect :
            PlannedOrder.UnloadOrder
            -> InvariantCheck InvariantViolation (List DismountedInfantry)
            -> InvariantCheck InvariantViolation (List DismountedInfantry)
        collect exit retained =
            infantryAtExit exit
                |> IC.andThen
                    (\passenger ->
                        case passenger of
                            Just infantry ->
                                IC.map ((::) infantry) retained

                            Nothing ->
                                retained
                    )
    in
    List.foldr collect (IC.happy []) (PlannedOrder.unloads order)



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


destinationUnits : List Unit -> List PlannedOrder -> List Unit
destinationUnits units drafts =
    let
        destinationUnit : Unit -> Maybe Unit
        destinationUnit unit =
            let
                departure : PlannedOrder -> Bool
                departure plan =
                    (plan.unitId == unit.id) && PlannedOrder.isMoving plan
            in
            case ListUtil.find departure drafts of
                Just plan ->
                    if Unit.onMap unit then
                        Just (Unit.setOnMap (PlannedOrder.destination plan) unit)

                    else
                        Nothing

                Nothing ->
                    Just unit
    in
    List.filterMap destinationUnit units


{-| Passengers board only with ordinary movement and holds. Other orders
keep their destination reserved, even when the unit could otherwise ride.
-}
canBoardWithOrder : List PlannedOrder -> Unit -> Bool
canBoardWithOrder drafts unit =
    case ListUtil.find (\order -> order.unitId == unit.id) drafts of
        Nothing ->
            True

        Just order ->
            case order.action of
                PlannedOrder.Hold _ ->
                    True

                PlannedOrder.Move _ ->
                    True

                PlannedOrder.SupplyTransfer _ ->
                    unit.kind == Kind.Truck

                PlannedOrder.Unload _ ->
                    unit.kind == Kind.Truck

                _ ->
                    False


boardingSpace : List Unit -> Unit -> Unit -> List PlannedOrder -> Bool
boardingSpace units mover target drafts =
    let
        truck : Unit
        truck =
            if mover.kind == Kind.Truck then
                mover

            else
                target

        alreadyAboard : Int
        alreadyAboard =
            List.length
                (List.filter
                    (\unit -> Unit.carrierId unit == Just truck.id)
                    units
                )

        incomingPassengers : Int
        incomingPassengers =
            let
                boardsAtDestination : Unit -> Bool
                boardsAtDestination passenger =
                    Unit.mapPosition target
                        |> Maybe.andThen (Unit.loadingTarget [ passenger ] truck)
                        |> (/=) Nothing
            in
            destinationUnits units drafts
                |> List.filter (canBoardWithOrder drafts)
                |> List.filter (\passenger -> passenger.id /= mover.id)
                |> List.filter boardsAtDestination
                |> List.length

        movingPassenger : Int
        movingPassenger =
            if mover.kind == Kind.Truck then
                0

            else
                1

        fitsCargo : Bool
        fitsCargo =
            let
                occupiedBeforeUnloading : Int
                occupiedBeforeUnloading =
                    alreadyAboard + Unit.freightCount truck + incomingPassengers + movingPassenger
            in
            (occupiedBeforeUnloading <= truck.cargoCapacity)
                && (occupiedBeforeUnloading - unloadingBerths truck.id drafts + reservedLoads truck.id drafts <= truck.cargoCapacity)

        compatible : Bool
        compatible =
            Unit.mapPosition target
                |> Maybe.andThen
                    (\destination ->
                        loadingTarget units mover destination drafts
                    )
                |> Maybe.map .id
                |> (==) (Just target.id)
    in
    compatible && fitsCargo


reservedDestinations : List Unit -> Unit -> List PlannedOrder -> List Coordinate
reservedDestinations units unit drafts =
    let
        reserves : PlannedOrder -> Bool
        reserves plan =
            let
                destinationTarget : Maybe Unit
                destinationTarget =
                    loadingTarget
                        units
                        unit
                        (PlannedOrder.destination plan)
                        drafts

                isWaitingTarget : Unit -> Bool
                isWaitingTarget target =
                    (target.id == plan.unitId)
                        && not (receivingLoad units target drafts && target.cargoCapacity == 0)
                        && (target.cargoCapacity == 0 || boardingSpace units unit target drafts)

                waitingTarget : Bool
                waitingTarget =
                    not
                        (PlannedOrder.isMoving plan)
                        && (destinationTarget |> Maybe.map isWaitingTarget |> Maybe.withDefault False)

                boardingDestination : Bool
                boardingDestination =
                    destinationTarget
                        |> Maybe.map (\target -> boardingSpace units unit target drafts)
                        |> Maybe.withDefault False
            in
            plan.unitId /= unit.id && not waitingTarget && not boardingDestination

        unavailableReceiver : Unit -> Bool
        unavailableReceiver target =
            let
                receivingOtherUnit : Bool
                receivingOtherUnit =
                    (target.id /= unit.id) && receivingLoad units target drafts
            in
            if not receivingOtherUnit then
                False

            else
                let
                    canBoardAtTarget : Bool
                    canBoardAtTarget =
                        Unit.mapPosition target
                            |> Maybe.map (\position -> canBoardAt units unit position drafts)
                            |> Maybe.withDefault False
                in
                not canBoardAtTarget

        unavailableReceivers : List Coordinate
        unavailableReceivers =
            destinationUnits units drafts
                |> List.filter unavailableReceiver
                |> List.filterMap Unit.mapPosition

        destinations : List Coordinate
        destinations =
            List.map PlannedOrder.destination (List.filter reserves drafts)
    in
    destinations ++ passengerExits unit drafts ++ unavailableReceivers


{-| Only dismounting infantry move after the unloads. Their
saved destinations already reserve where they finish.
-}
passengerExits : Unit -> List PlannedOrder -> List Coordinate
passengerExits unit drafts =
    let
        reserved : PlannedOrder.UnloadOrder -> Bool
        reserved exit =
            let
                leavesExit : PlannedOrder -> Bool
                leavesExit order =
                    (order.unitId == exit.unitId)
                        && (List.head (PlannedOrder.path order) == Just exit.destination)
                        && (PlannedOrder.destination order /= exit.destination)
            in
            case unit.location of
                Location.Dismounting _ ->
                    (exit.unitId /= unit.id)
                        && not (List.any leavesExit drafts)

                _ ->
                    exit.unitId /= unit.id
    in
    drafts
        |> List.concatMap PlannedOrder.unloads
        |> List.filter reserved
        |> List.map .destination
