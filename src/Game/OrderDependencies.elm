module Game.OrderDependencies exposing
    ( InvariantViolation(..)
    , revoke
    , revokeDependentDeployments
    )

import Game.Coordinate as Coordinate exposing (Coordinate)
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


{-| Apply the same departure dependency to factory deployments after revocation
has removed the selected order and any dependent battlefield orders.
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
        in
        Plan.revokeDeploymentsAt occupiedAgain plan



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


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

        dependsOnDeparture : PlannedOrder -> Bool
        dependsOnDeparture plan =
            let
                needsDestination : Bool
                needsDestination =
                    PlannedOrder.isMoving plan && List.member (PlannedOrder.destination plan) occupiedAgain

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
                    if (unit.cargoCapacity > 0) && not (PlannedOrder.isMoving plan) then
                        -- A waiting truck can still hold if an incoming passenger cancels.
                        Nothing

                    else
                        PlannedTransport.loadingTarget units unit (PlannedOrder.destination plan) drafts

                needsCrateExit : Bool
                needsCrateExit =
                    List.any
                        (\unload -> List.member unload.destination occupiedAgain)
                        (PlannedOrder.crateUnloads plan)

                needsDismount : Bool
                needsDismount =
                    removed
                        |> List.concatMap PlannedOrder.unloads
                        |> List.any (\exit -> exit.unitId == plan.unitId)
            in
            needsDestination
                || needsPassengerExit
                || needsCrateExit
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
