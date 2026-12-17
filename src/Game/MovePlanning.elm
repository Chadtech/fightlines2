module Game.MovePlanning exposing
    ( MovePlanning
    , MovePurpose(..)
    , Routes(..)
    , canAttackInPlace
    , canStart
    , canStop
    , extendPath
    , options
    , previewTo
    , purpose
    , setDestinationFeedback
    , start
    , traceTo
    )

import Api.Enum.Direction exposing (Direction)
import Api.Enum.UnitKind as Kind
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.DestinationFeedback exposing (DestinationFeedback(..))
import Game.Direction as Direction
import Game.Factory as Factory
import Game.Map as Map exposing (Map)
import Game.Movement as Movement
import Game.PlannedTransport as PlannedTransport
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Supplies as Supplies exposing (Supplies)
import Game.UnitResources as UnitResources
import InvariantCheck as IC exposing (InvariantCheck)
import NonEmptyList exposing (NonEmpty)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type MovePurpose
    = NormalMove
    | AttackMove


type Routes
    = NormalRoutes (List Movement.Option)
    | AttackRoutes (NonEmpty Movement.Option)


type alias MovePlanning =
    { routes : Routes
    , preview : Movement.Option
    , destinationFeedback : DestinationFeedback
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


{-| Vehicles need a reachable stop for ordinary movement. An
attack move can use a free origin without spending any fuel.
-}
canStart :
    MovePurpose
    -> Map
    -> Factory.Transport
    -> List Movement.Rule
    -> Unit
    -> InvariantCheck Movement.InvariantViolation Bool
canStart movePurpose map projected movementRules unit =
    let
        canTravel :
            (Movement.Option -> Bool)
            -> InvariantCheck Movement.InvariantViolation Bool
        canTravel accepts =
            case Movement.planningRule movementRules unit of
                Ok rule ->
                    Movement.anyDestination
                        accepts
                        rule
                        map
                        projected.units
                        (movementUnit movePurpose unit)
                        |> IC.happy

                Err violation ->
                    IC.violated violation False
    in
    case movePurpose of
        NormalMove ->
            if usesFuel unit then
                canTravel (normalStop projected unit)

            else
                IC.happy True

        AttackMove ->
            case Unit.mapPosition unit of
                Just origin ->
                    let
                        accepts : Movement.Option -> Bool
                        accepts =
                            attackStop projected unit
                    in
                    if accepts (Movement.start origin) then
                        IC.happy True

                    else
                        canTravel accepts

                Nothing ->
                    IC.happy False


{-| The caller resolves the unit's physical origin before starting a route.
-}
start :
    MovePurpose
    -> Map
    -> Factory.Transport
    -> List Movement.Rule
    -> Unit
    -> Coordinate
    -> InvariantCheck Movement.InvariantViolation (Maybe MovePlanning)
start movePurpose map projected movementRules unit origin =
    let
        initial : Movement.Option
        initial =
            Movement.start origin

        legalRoutes : List Movement.Option -> Maybe Routes
        legalRoutes travel =
            case movePurpose of
                NormalMove ->
                    let
                        stops : List Movement.Option
                        stops =
                            List.filter (normalStop projected unit) travel
                    in
                    if List.isEmpty stops && usesFuel unit then
                        Nothing

                    else
                        Just (NormalRoutes stops)

                AttackMove ->
                    List.filter (attackStop projected unit) (initial :: travel)
                        |> NonEmptyList.fromList
                        |> Maybe.map AttackRoutes

        withRoutes : Routes -> MovePlanning
        withRoutes routes =
            { routes = routes
            , preview = initial
            , destinationFeedback = NoDestinationFeedback
            }
    in
    Movement.planningOptions
        movementRules
        map
        projected.units
        (movementUnit movePurpose unit)
        |> IC.map (legalRoutes >> Maybe.map withRoutes)


purpose : MovePlanning -> MovePurpose
purpose planning =
    case planning.routes of
        NormalRoutes _ ->
            NormalMove

        AttackRoutes _ ->
            AttackMove


options : MovePlanning -> List Movement.Option
options planning =
    case planning.routes of
        NormalRoutes travel ->
            travel

        AttackRoutes destinations ->
            NonEmptyList.toList destinations


canAttackInPlace : MovePlanning -> Bool
canAttackInPlace planning =
    case planning.routes of
        NormalRoutes _ ->
            False

        AttackRoutes destinations ->
            NonEmptyList.any (\option -> option.cost == 0) destinations


traceTo :
    Map
    -> List Unit
    -> List Movement.Rule
    -> Unit
    -> Coordinate
    -> MovePlanning
    -> Maybe Movement.Option
traceTo map units movementRules unit destination planning =
    Movement.preview
        movementRules
        map
        units
        (movementUnit (purpose planning) unit)
        planning.preview
        destination


previewTo :
    Map
    -> List Unit
    -> List Movement.Rule
    -> Unit
    -> Coordinate
    -> MovePlanning
    -> Maybe MovePlanning
previewTo map units movementRules unit destination planning =
    let
        withPreview : Movement.Option -> MovePlanning
        withPreview preview =
            { planning | preview = preview }
                |> setDestinationFeedback
                    NoDestinationFeedback
    in
    traceTo map units movementRules unit destination planning
        |> Maybe.map withPreview


extendPath :
    Map
    -> List Unit
    -> List Movement.Rule
    -> Unit
    -> Direction
    -> MovePlanning
    -> Maybe MovePlanning
extendPath map units movementRules unit direction planning =
    previewTo map units movementRules unit (Direction.step planning.preview.destination direction) planning


setDestinationFeedback : DestinationFeedback -> MovePlanning -> MovePlanning
setDestinationFeedback feedback planning =
    { planning | destinationFeedback = feedback }


{-| A traced path can have a different cost from the suggested
route, but it must end on a highlighted square.
-}
canStop : MovePlanning -> Coordinate -> Bool
canStop planning destination =
    List.any (\option -> option.destination == destination) (options planning)



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


usesFuel : Unit -> Bool
usesFuel unit =
    (unit.resources |> Maybe.andThen .fuel) /= Nothing


{-| Resolve transport reservations once when filtering a unit's destinations.
They depend on the saved orders, not on the candidate route.
-}
attackStop : Factory.Transport -> Unit -> (Movement.Option -> Bool)
attackStop projected unit =
    let
        reserved : List Coordinate
        reserved =
            projected.reserved
                ++ PlannedTransport.attackReservations projected.units unit projected.orders
    in
    \option -> not (List.member option.destination reserved)


normalStop : Factory.Transport -> Unit -> (Movement.Option -> Bool)
normalStop projected unit =
    let
        occupancy : PlannedTransport.Occupancy
        occupancy =
            PlannedTransport.occupancy projected.units unit projected.orders

        reserved : List Coordinate
        reserved =
            projected.reserved ++ occupancy.reserved

        alliedOccupants : List Unit
        alliedOccupants =
            List.filter
                (\other -> other.playerNumber == unit.playerNumber)
                occupancy.units

        dismounting : Bool
        dismounting =
            PlannedTransport.isDismounting projected.units unit

        accepts : Movement.Option -> Bool
        accepts option =
            let
                endsOnTruck : Bool
                endsOnTruck =
                    alliedOccupants
                        |> List.any
                            (\other ->
                                (other.kind == Kind.Truck)
                                    && (Unit.mapPosition other == Just option.destination)
                            )
            in
            not (dismounting && endsOnTruck)
                && Movement.canStop
                    reserved
                    alliedOccupants
                    unit
                    option
    in
    accepts


movementUnit : MovePurpose -> Unit -> Unit
movementUnit movePurpose unit =
    let
        reserveCombatSupplies : UnitResources.UnitResources -> UnitResources.UnitResources
        reserveCombatSupplies resources =
            let
                supplies : Supplies
                supplies =
                    resources.supplies
            in
            UnitResources.setSupplies
                (Supplies.setCurrent
                    (supplies.current - unit.combatRules.readinessCost - unit.combatRules.shotCost)
                    supplies
                )
                resources
    in
    case movePurpose of
        NormalMove ->
            unit

        AttackMove ->
            unit
                |> Unit.mapResources reserveCombatSupplies
