module Game.OrderDependencies exposing
    ( DeploymentRevocations
    , InvariantViolation(..)
    , deploymentRevocations
    , revoke
    , revokeDependentDeployments
    )

import Api.Enum.UnitKind as Kind
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Factory as Factory
import Game.Factory.Plan as Plan exposing (Plan)
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.PlannedTransport as PlannedTransport
import Game.Unit as Unit exposing (Unit)
import Game.UnitId as UnitId exposing (UnitId)
import InvariantCheck as IC exposing (InvariantCheck)
import Util.List as ListUtil



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type InvariantViolation
    = OrderUnitNotFound UnitId


type alias DeploymentRevocations =
    { orders : List UnitId
    , deployments : List UnitId
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


{-| Revoking a departure also revokes routes relying on the vacated square.
Every saved order must refer to an existing unit. Validate before removing any
orders so a failed lookup retains the original drafts.
-}
revoke :
    List Unit
    -> List UnitId
    -> List PlannedOrder
    -> InvariantCheck InvariantViolation (List PlannedOrder)
revoke units revokedIds drafts =
    let
        missingUnit : PlannedOrder -> Bool
        missingUnit order =
            not (List.any (\unit -> unit.id == order.unitId) units)
    in
    case ListUtil.find missingUnit drafts of
        Just order ->
            IC.violated (OrderUnitNotFound order.unitId) drafts

        Nothing ->
            IC.happy (revokeValidated units revokedIds drafts)


{-| Boarding depends on the truck. Its route stands even when
the last passenger cancels.
-}
deploymentRevocations :
    List Unit
    -> List PlannedOrder
    -> Plan
    -> Factory.Reinforcement
    -> DeploymentRevocations
deploymentRevocations units orders plan { unit, deployment } =
    if unit.kind == Kind.Truck then
        let
            boarding : List UnitId
            boarding =
                otherDeployments plan deployment
                    |> List.filter leavesExit
                    |> List.map .unitId
        in
        { orders =
            deploymentPartners units orders deployment
                |> List.map .unitId
        , deployments = unit.id :: boarding
        }

    else
        { orders = [], deployments = [ unit.id ] }


{-| A deployment can depend on an ally leaving a square or on
a truck meeting it there.
-}
revokeDependentDeployments :
    List Unit
    -> { before : List PlannedOrder, after : List PlannedOrder }
    -> Plan
    -> Plan
revokeDependentDeployments units orders plan =
    if List.isEmpty (Plan.deployments plan) || (orders.before == orders.after) then
        plan

    else
        let
            vacatedAfterEdit : List Coordinate
            vacatedAfterEdit =
                movingOrigins units orders.after

            occupiedAgain : List Coordinate
            occupiedAgain =
                movingOrigins units orders.before
                    |> List.filter (\origin -> not (List.member origin vacatedAfterEdit))

            retainedIds : List UnitId
            retainedIds =
                List.map .unitId orders.after

            revokedTruck : PlannedOrder -> Bool
            revokedTruck order =
                not (List.member order.unitId retainedIds)
                    && List.any
                        (\unit -> (unit.id == order.unitId) && (unit.kind == Kind.Truck))
                        units

            canceledPickups : List PlannedOrder
            canceledPickups =
                orders.before
                    |> List.filter revokedTruck

            lostTruck : Plan.Deployment -> Bool
            lostTruck deployment =
                let
                    dependsOn : PlannedOrder -> Bool
                    dependsOn truck =
                        (Plan.finalPosition deployment == PlannedOrder.destination truck)
                            && (leavesExit deployment || not (PlannedOrder.isMoving truck))
                in
                List.any dependsOn canceledPickups

            canceledDeployments : List UnitId
            canceledDeployments =
                canceledPickups |> List.map .unitId

            canceledRiders : List UnitId
            canceledRiders =
                Plan.deployments plan
                    |> List.filter lostTruck
                    |> List.map .unitId
        in
        List.foldl Plan.revokeDeployment
            (Plan.revokeDeploymentsAt occupiedAgain plan)
            (canceledDeployments ++ canceledRiders)



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


{-| Revoke the deployment's own unload order and any boarding partners.
An aboard hold at the carrier's origin is not a boarding order.
-}
deploymentPartners :
    List Unit
    -> List PlannedOrder
    -> Plan.Deployment
    -> List PlannedOrder
deploymentPartners units orders deployment =
    let
        destination : Coordinate
        destination =
            Plan.finalPosition deployment

        meetsDeployment : PlannedOrder -> Bool
        meetsDeployment order =
            (order.unitId == deployment.unitId)
                || ((PlannedOrder.destination order == destination)
                        && List.any (\unit -> (unit.id == order.unitId) && Unit.onMap unit) units
                   )
    in
    List.filter meetsDeployment orders


{-| A unit waiting on an empty exit can stay if its pickup
is canceled. A direct rider needs the truck parked at its exit.
-}
leavesExit : Plan.Deployment -> Bool
leavesExit deployment =
    Plan.finalPosition deployment /= deployment.destination


otherDeployments : Plan -> Plan.Deployment -> List Plan.Deployment
otherDeployments plan deployment =
    let
        meetsDeployment : Plan.Deployment -> Bool
        meetsDeployment other =
            (other.unitId /= deployment.unitId)
                && (Plan.finalPosition other == Plan.finalPosition deployment)
    in
    List.filter meetsDeployment (Plan.deployments plan)


movingOrigins : List Unit -> List PlannedOrder -> List Coordinate
movingOrigins units orders =
    let
        origin : PlannedOrder -> Maybe Coordinate
        origin order =
            units
                |> ListUtil.find (\unit -> unit.id == order.unitId)
                |> Maybe.andThen Unit.mapPosition
    in
    orders
        |> List.filter PlannedOrder.isMoving
        |> List.filterMap origin


{-| All order units have been checked. Each step removes orders, so chains and
cycles terminate. A dismounted passenger may still have no authoritative map position.
-}
revokeValidated : List Unit -> List UnitId -> List PlannedOrder -> List PlannedOrder
revokeValidated units revokedIds drafts =
    let
        removed : List PlannedOrder
        removed =
            List.filter (\plan -> List.member plan.unitId revokedIds) drafts

        occupiedAgain : List Coordinate
        occupiedAgain =
            movingOrigins units removed

        retained : List PlannedOrder
        retained =
            List.filter
                (\plan -> not (List.member plan.unitId revokedIds))
                drafts

        -- A canceled follow-up leaves its passenger on the exit.
        -- The unload itself still stands.
        occupiedExits : List Coordinate
        occupiedExits =
            retained
                |> List.concatMap PlannedOrder.unloads
                |> List.filter (\exit -> List.member exit.unitId revokedIds)
                |> List.map .destination

        blockedDestinations : List Coordinate
        blockedDestinations =
            occupiedAgain ++ occupiedExits

        dependsOnDeparture : PlannedOrder -> Bool
        dependsOnDeparture plan =
            let
                needsDestination : Bool
                needsDestination =
                    PlannedOrder.isMoving plan
                        && List.member
                            (PlannedOrder.destination plan)
                            blockedDestinations

                -- Passengers need a free square. Freight can share one with an ally.
                needsPassengerExit : Bool
                needsPassengerExit =
                    List.any (\unload -> List.member unload.destination occupiedAgain) (PlannedOrder.unloads plan)

                needsTruck : Bool
                needsTruck =
                    units
                        |> ListUtil.find (\unit -> unit.id == plan.unitId)
                        |> Maybe.andThen boardingTarget
                        |> Maybe.map (\truck -> List.member truck.id revokedIds)
                        |> Maybe.withDefault False

                boardingTarget : Unit -> Maybe Unit
                boardingTarget unit =
                    if Unit.canRide unit then
                        PlannedTransport.loadingTarget
                            units
                            unit
                            (PlannedOrder.destination plan)
                            drafts

                    else
                        Nothing

                needsDismount : Bool
                needsDismount =
                    removed
                        |> List.concatMap PlannedOrder.unloads
                        |> List.any (\exit -> exit.unitId == plan.unitId)
            in
            needsDestination
                || needsPassengerExit
                || needsTruck
                || needsDismount

        dependentIds : List UnitId
        dependentIds =
            retained |> List.filter dependsOnDeparture |> List.map .unitId
    in
    if List.isEmpty dependentIds then
        retained

    else
        revokeValidated units dependentIds retained
