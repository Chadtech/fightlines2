module Game.UnloadingTruck exposing
    ( UnloadingTruck
    , addCrateExit
    , addPassengerExit
    , deployment
    , destination
    , fromFactory
    , moving
    , stationary
    , toOrder
    , unitId
    )

import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Factory.Plan as Plan
import Game.Movement as Movement
import Game.PlannedOrder as PlannedOrder
    exposing
        ( MovePlan
        , PlannedOrder
        , StationaryUnload
        )
import Game.Unit exposing (Unit)
import Game.UnitId as UnitId exposing (UnitId)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| A pending truck order. All passenger and crate exits travel with its plan.
Only this module can change the moving/stationary representation.
-}
type UnloadingTruck
    = UnloadingTruck
        { truckId : UnitId
        , crateUnloads : List PlannedOrder.CrateUnload
        , deployment : Maybe Deployment
        , plan : TruckPlan
        }


type alias Deployment =
    { unit : Unit
    , deployment : Plan.Deployment
    }


type TruckPlan
    = MovingTruck MovePlan
    | StationaryTruck StationaryUnload



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


moving : UnitId -> Movement.Option -> UnloadingTruck
moving id move =
    UnloadingTruck
        { truckId = id
        , crateUnloads = []
        , deployment = Nothing
        , plan = MovingTruck { move = move, unloads = [] }
        }


stationary : UnitId -> Coordinate -> UnloadingTruck
stationary id position =
    UnloadingTruck
        { truckId = id
        , crateUnloads = []
        , deployment = Nothing
        , plan = StationaryTruck { position = position, unloads = [] }
        }


fromFactory :
    Unit
    -> Plan.Deployment
    -> Maybe Movement.Option
    -> UnloadingTruck
fromFactory unit order movement =
    let
        (UnloadingTruck truck) =
            case movement of
                Just move ->
                    moving unit.id move

                Nothing ->
                    stationary unit.id order.destination
    in
    UnloadingTruck { truck | deployment = Just (Deployment unit order) }


deployment : UnloadingTruck -> Maybe Deployment
deployment (UnloadingTruck truck) =
    truck.deployment


unitId : UnloadingTruck -> UnitId
unitId (UnloadingTruck truck) =
    truck.truckId


destination : UnloadingTruck -> Coordinate
destination truck =
    PlannedOrder.destination (toOrder truck)


addPassengerExit : PlannedOrder.UnloadOrder -> UnloadingTruck -> UnloadingTruck
addPassengerExit exit (UnloadingTruck truck) =
    let
        plan : TruckPlan
        plan =
            case truck.plan of
                MovingTruck movingPlan ->
                    MovingTruck { movingPlan | unloads = movingPlan.unloads ++ [ exit ] }

                StationaryTruck stationaryPlan ->
                    StationaryTruck { stationaryPlan | unloads = stationaryPlan.unloads ++ [ exit ] }
    in
    UnloadingTruck { truck | plan = plan }


addCrateExit : PlannedOrder.CrateUnload -> UnloadingTruck -> UnloadingTruck
addCrateExit exit (UnloadingTruck truck) =
    UnloadingTruck { truck | crateUnloads = truck.crateUnloads ++ [ exit ] }


toOrder : UnloadingTruck -> PlannedOrder
toOrder (UnloadingTruck truck) =
    let
        action : PlannedOrder.Action
        action =
            case truck.plan of
                MovingTruck plan ->
                    PlannedOrder.Move plan

                StationaryTruck plan ->
                    if List.isEmpty plan.unloads then
                        PlannedOrder.Hold plan.position

                    else
                        PlannedOrder.Unload plan
    in
    if List.isEmpty truck.crateUnloads then
        { unitId = truck.truckId
        , action = action
        }

    else
        let
            order : PlannedOrder
            order =
                { unitId = truck.truckId
                , action = action
                }
        in
        { unitId = truck.truckId
        , action =
            PlannedOrder.SupplyTransfer
                { route = PlannedOrder.path order
                , destination = PlannedOrder.destination order
                , handling =
                    PlannedOrder.UnloadingCrates
                        truck.crateUnloads
                        Nothing
                , passengers = PlannedOrder.unloads order
                }
        }
