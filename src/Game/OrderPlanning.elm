module Game.OrderPlanning exposing
    ( ActiveDeployment
    , BlockedDeploymentSquare(..)
    , CompletedDeployment(..)
    , DismountOrderProgress
    , Drafts
    , InvariantViolation(..)
    , LoadingTarget(..)
    , Model(..)
    , PickupSource(..)
    , PlacedDeployment
    , SubmissionContext
    , activeDeployment
    , afterDeployment
    , applyOrder
    , canRevokeOrder
    , canSelectUnloadCargo
    , cancelInteraction
    , chooseUnloadSquare
    , choosingDirection
    , choosingIndirectFire
    , clearTargetPreview
    , completedFactoryDeployment
    , confirmCargoPickup
    , confirmPassengers
    , confirmPath
    , confirmUnloadPassengers
    , destinationFeedback
    , dismissDialog
    , dismountOrderProgress
    , dismountedInfantryChoices
    , extendPath
    , factoryDeploymentSquares
    , focusOrder
    , focusedOrder
    , holdRemainingInfantry
    , indirectTargetPreview
    , indirectTargets
    , init
    , isOwnUnit
    , missingOrders
    , moveOptions
    , movementPlanning
    , openOrderGuide
    , orderChoices
    , orderGuideOpen
    , orderMenu
    , orderMenuUnit
    , orderMenuUnitId
    , orders
    , pathPreview
    , placedDeployment
    , previewDirection
    , previewTile
    , promptDismountedOrders
    , reservePlanDestinations
    , restoreOrderMenu
    , revokeOrders
    , revokeSelectedOrder
    , saveDirection
    , saveUnloadDestination
    , selectDismountedInfantry
    , selectNextUnorderedUnit
    , selectTile
    , selectUnit
    , selectedUnitFromSelection
    , selection
    , setOrderChoices
    , setOrders
    , setPickupChoices
    , setSelection
    , showSubmissionWarning
    , skipUnloading
    , startCrateDeployment
    , startFactoryDeployment
    , startStationaryUnload
    , startUnload
    , submissionDrafts
    , submissionOrders
    , submissionWarningOpen
    , toggleAvailableUnloadCargo
    , toggleUnloadCargo
    , toggleUnloadPassenger
    , unitSelection
    , unloadChoice
    , unloadPlanning
    , visibleOrderMenuUnit
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.Direction exposing (Direction)
import Api.Enum.ExitCrate as ExitCrate exposing (ExitCrate)
import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind exposing (ResourceKind)
import Api.Enum.UnitKind as Kind
import Game.Building as Building
    exposing
        ( Building
        , LoadingSource
        )
import Game.CargoChoice as CargoChoice exposing (CargoChoice(..))
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.DestinationFeedback exposing (DestinationFeedback(..))
import Game.DirectionPlanning as DirectionPlanning
import Game.Factory as Factory
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.QueuedUnit exposing (QueuedUnit)
import Game.IndirectFirePlanning as IndirectFirePlanning exposing (IndirectFirePlanning)
import Game.Inspection as Inspection exposing (Inspection(..))
import Game.Map as Map exposing (Map)
import Game.MovePlanning as MovePlanning
    exposing
        ( MovePlanning
        , MovePurpose(..)
        )
import Game.Movement as Movement
import Game.OrderDependencies as OrderDependencies
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.PlannedTransport as PlannedTransport exposing (DismountedInfantry)
import Game.Selection as Selection
    exposing
        ( OrderMenuState(..)
        , Selection(..)
        , UnitInteraction(..)
        )
import Game.Supply as Supply
import Game.Unit as Unit exposing (Unit)
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitOrder as UnitOrder
import Game.UnloadCargo as UnloadCargo exposing (UnloadCargo)
import Game.UnloadPlanning as UnloadPlanning
    exposing
        ( UnloadChoice
        , UnloadPlanning
        )
import Game.UnloadingTruck as UnloadingTruck exposing (UnloadingTruck)
import InvariantCheck as IC exposing (InvariantCheck)
import Util.List as ListUtil



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| Planning has one active workflow. Unload stages own their truck plan and
only other units' orders; dialogs and board inspection are derived from the stage.
-}
type Model
    = OrdinaryPlanning Drafts
    | ConfirmingSubmission Drafts
    | ChoosingCargo UnitId PickupSource PickupDraft
    | ChoosingExitCrate FactoryDraft Supply.GroundCrate (List CargoChoice)
    | ChoosingDeploymentCargo DeploymentPickup
    | ChoosingPassengers UnloadChoice
    | ChoosingExits UnloadPlanning
    | ChoosingDismountedInfantry UnitId (List PlannedOrder)
    | ChoosingFactoryDeployment FactoryDraft
    | ChoosingCrateDeployment
        { factory : Coordinate
        , squares : List Coordinate
        , orders : List PlannedOrder
        }
    | FactoryDeploymentOrdered CompletedDeployment (List PlannedOrder)


type CompletedDeployment
    = UnitDeployment Plan.Deployment
    | CrateDeployment Plan.CrateDeployment


type alias ActiveDeployment =
    { factory : Coordinate
    , item : Factory.Deployable
    }


type PickupSource
    = GroundOnly Supply.GroundCrate
    | AtBuilding LoadingTarget (Maybe Supply.GroundCrate)


type LoadingTarget
    = DepotLoading LoadingSource
    | RefineryLoading Supply.Stock
    | FactoryLoading Coordinate


type alias PickupDraft =
    { drafts : Drafts
    , choices : List CargoChoice
    }


{-| A new truck's pickup belongs to its deployment. Keep it out of
the battlefield orders until the server places the truck.
-}
type alias DeploymentPickup =
    { unit : Unit
    , deployment : Plan.Deployment
    , target : LoadingTarget
    , ground : Maybe Supply.GroundCrate
    , choices : List CargoChoice
    , orders : List PlannedOrder
    }


type alias FactoryDraft =
    { factory : Coordinate
    , unit : Unit
    , exitCrate : Maybe ExitCrate
    , preload : Maybe Plan.Preload
    , stage : FactoryStage
    , orders : List PlannedOrder
    }


type FactoryStage
    = ChoosingDeploymentSquare (List Factory.DeploymentTarget)
    | OrderingDeployment UnitInteraction


type alias Drafts =
    { orders : List PlannedOrder
    , selection : Maybe Selection
    }


type alias SubmissionContext =
    { map : Map
    , units : List Unit
    , ownPlayer : PlayerNumber
    , movementRules : List Movement.Rule
    , reinforcement : Plan.Deployment -> Maybe Factory.Reinforcement
    }


type BlockedDeploymentSquare
    = DeploymentExit Coordinate Factory.ExitBlocker
    | DeploymentDestination Coordinate Factory.ReservationSource


type alias DismountOrderProgress =
    { current : Int
    , total : Int
    }


type InvariantViolation
    = PlanningUnitNotFound UnitId
    | FactoryDeploymentUnitNotFound { unitId : UnitId, exit : Coordinate, destination : Coordinate }
    | FactoryDeploymentBlocked QueuedUnit BlockedDeploymentSquare
    | OrderPickedWithoutActiveMenu UnitOrder.Order
    | OrderUnitHasNoPosition UnitId
    | LoadingOrderNotFound UnitId
    | DismountTruckOrderNotFound UnitId
    | MovementInvariantViolated Movement.InvariantViolation
    | PassengerNotAboard { passengerId : UnitId, truckId : UnitId }
    | TransportInvariantViolated PlannedTransport.InvariantViolation
    | OrderDependenciesInvariantViolated OrderDependencies.InvariantViolation
    | DirectionInvariantViolated DirectionPlanning.InvariantViolation
    | IndirectFireInvariantViolated IndirectFirePlanning.InvariantViolation



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Model
init =
    OrdinaryPlanning { orders = [], selection = Nothing }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


orders : Model -> List PlannedOrder
orders model =
    case model of
        OrdinaryPlanning drafts ->
            drafts.orders

        ConfirmingSubmission drafts ->
            drafts.orders

        ChoosingCargo _ _ pickup ->
            pickup.drafts.orders

        ChoosingExitCrate draft _ _ ->
            draft.orders

        ChoosingDeploymentCargo pickup ->
            pickup.orders

        ChoosingPassengers choice ->
            UnloadingTruck.toOrder choice.truck :: choice.otherOrders

        ChoosingExits unloading ->
            UnloadingTruck.toOrder unloading.truck :: unloading.otherOrders

        ChoosingDismountedInfantry _ drafts ->
            drafts

        ChoosingFactoryDeployment draft ->
            draft.orders

        ChoosingCrateDeployment draft ->
            draft.orders

        FactoryDeploymentOrdered _ drafts ->
            drafts


setOrders : List PlannedOrder -> Model -> Model
setOrders draftsOrders model =
    case model of
        OrdinaryPlanning drafts ->
            OrdinaryPlanning
                (drafts
                    |> setDraftOrders draftsOrders
                )

        _ ->
            model


selection : Model -> Maybe Selection
selection model =
    case model of
        OrdinaryPlanning drafts ->
            drafts.selection

        ConfirmingSubmission drafts ->
            drafts.selection

        ChoosingCargo id _ _ ->
            Just (Inspecting (UnitInspection id))

        ChoosingExitCrate draft _ _ ->
            Just (Inspecting (UnitInspection draft.unit.id))

        ChoosingDeploymentCargo pickup ->
            Just (Inspecting (UnitInspection pickup.unit.id))

        ChoosingPassengers choice ->
            Just (Inspecting (UnitInspection (UnloadingTruck.unitId choice.truck)))

        ChoosingExits unloading ->
            Just (Inspecting (UnitInspection (UnloadCargo.inspectionUnit unloading.truck unloading.cargo)))

        ChoosingDismountedInfantry truckId _ ->
            Just (Inspecting (UnitInspection truckId))

        ChoosingFactoryDeployment draft ->
            case draft.stage of
                ChoosingDeploymentSquare _ ->
                    Nothing

                OrderingDeployment interaction ->
                    Just (UnitSelection { id = draft.unit.id, interaction = interaction })

        ChoosingCrateDeployment _ ->
            Nothing

        FactoryDeploymentOrdered _ _ ->
            Nothing


{-| Return to ordinary planning with this selection. Leaving passenger or exit
selection cancels the pending truck order and unload choices, keeping other orders.
-}
setSelection : Maybe Selection -> Model -> Model
setSelection selected model =
    let
        retainedOrders : List PlannedOrder
        retainedOrders =
            case model of
                ChoosingPassengers choice ->
                    choice.otherOrders

                ChoosingExits unloading ->
                    unloading.otherOrders

                _ ->
                    orders model
    in
    OrdinaryPlanning { orders = retainedOrders, selection = selected }


{-| Escape abandons an unfinished transport and all orders depending on it.
The passenger order sequence is complete when every dismount has an order.
Other interactions retain their normal dismissal behavior.
-}
cancelInteraction : Map -> List Unit -> Model -> InvariantCheck InvariantViolation Model
cancelInteraction map units model =
    let
        canceled : List PlannedOrder -> Model
        canceled retained =
            OrdinaryPlanning { orders = retained, selection = Nothing }

        cancel : Maybe UnitId -> InvariantCheck InvariantViolation Model
        cancel activeTruck =
            case activeTruck of
                Just truckId ->
                    OrderDependencies.revoke units [ truckId ] (orders model)
                        |> IC.mapError OrderDependenciesInvariantViolated
                        |> IC.map canceled

                Nothing ->
                    if hasDialog model then
                        dismissDialog model
                            |> promptDismountedOrders map units

                    else
                        setSelection Nothing model |> IC.happy
    in
    activeTruckSequence units model
        |> IC.andThen cancel


activeTruckSequence : List Unit -> Model -> InvariantCheck InvariantViolation (Maybe UnitId)
activeTruckSequence units model =
    let
        unloadingTruck : UnitId -> Maybe UnitId
        unloadingTruck id =
            let
                hasUnloads : PlannedOrder -> Bool
                hasUnloads order =
                    (order.unitId == id) && not (List.isEmpty (PlannedOrder.unloads order))
            in
            if List.any hasUnloads (orders model) then
                Just id

            else
                Nothing

        pendingPassengers : Unit -> InvariantCheck InvariantViolation (Maybe UnitId)
        pendingPassengers unit =
            let
                truckId : UnitId
                truckId =
                    Maybe.withDefault unit.id (Unit.carrierId unit)

                active : List DismountedInfantry -> Maybe UnitId
                active pending =
                    if List.isEmpty pending then
                        Nothing

                    else
                        Just truckId
            in
            unorderedDismounts units truckId (orders model)
                |> IC.map active
    in
    case model of
        ChoosingPassengers choice ->
            IC.happy (Just (UnloadingTruck.unitId choice.truck))

        ChoosingExits unloading ->
            IC.happy (Just (UnloadingTruck.unitId unloading.truck))

        ChoosingDismountedInfantry truckId _ ->
            IC.happy (Just truckId)

        ChoosingCargo id _ _ ->
            IC.happy (unloadingTruck id)

        ChoosingExitCrate _ _ _ ->
            IC.happy Nothing

        ChoosingDeploymentCargo _ ->
            IC.happy Nothing

        OrdinaryPlanning _ ->
            case selectedUnitFromSelection units (selection model) of
                Just unit ->
                    pendingPassengers unit

                Nothing ->
                    missingSelectedUnit (selection model) Nothing

        ConfirmingSubmission _ ->
            IC.happy Nothing

        ChoosingFactoryDeployment _ ->
            IC.happy Nothing

        ChoosingCrateDeployment _ ->
            IC.happy Nothing

        FactoryDeploymentOrdered _ _ ->
            IC.happy Nothing


{-| The lifecycle consumes these drafts only after planning is ready or its
warning has been confirmed.
-}
submissionDrafts : Model -> Maybe Drafts
submissionDrafts model =
    case model of
        OrdinaryPlanning drafts ->
            if orderGuideOpen model || choosingDirection model then
                Nothing

            else
                Just drafts

        ConfirmingSubmission drafts ->
            Just drafts

        _ ->
            Nothing


startCrateDeployment :
    Coordinate
    -> List Coordinate
    -> Model
    -> Maybe Model
startCrateDeployment factory squares model =
    case ( model, squares ) of
        ( OrdinaryPlanning drafts, _ :: _ ) ->
            Just
                (ChoosingCrateDeployment
                    { factory = factory
                    , squares = squares
                    , orders = drafts.orders
                    }
                )

        _ ->
            Nothing


startFactoryDeployment :
    Map
    -> List Unit
    -> List Movement.Rule
    -> List Factory.Reinforcement
    -> QueuedUnit
    -> Unit
    -> Maybe Plan.Preload
    -> Model
    -> Maybe Model
startFactoryDeployment map units rules reinforcements queued preview preload model =
    let
        deployed : Bool
        deployed =
            List.any (\entry -> entry.unit.id == queued.id) reinforcements
    in
    case ( model, deployed ) of
        ( OrdinaryPlanning drafts, False ) ->
            let
                exits : Factory.ExitReservations
                exits =
                    Factory.exitReservations
                        preview.playerNumber
                        units
                        drafts.orders
                        reinforcements

                targets : List Factory.DeploymentTarget
                targets =
                    Factory.deploymentTargets
                        map
                        rules
                        exits
                        queued
                        preview
            in
            case targets of
                [] ->
                    Nothing

                _ ->
                    Just
                        (ChoosingFactoryDeployment
                            { factory = queued.factory
                            , unit = preview
                            , exitCrate = Nothing
                            , preload = preload
                            , stage = ChoosingDeploymentSquare targets
                            , orders = drafts.orders
                            }
                        )

        _ ->
            Nothing


activeDeployment : Model -> Maybe ActiveDeployment
activeDeployment model =
    case model of
        ChoosingFactoryDeployment draft ->
            Just
                { factory = draft.factory
                , item = Factory.StoredUnit draft.unit.id
                }

        ChoosingCrateDeployment draft ->
            Just
                { factory = draft.factory
                , item = Factory.StoredCrate
                }

        _ ->
            Nothing


factoryDeploymentSquares : Model -> Maybe (List Coordinate)
factoryDeploymentSquares model =
    case model of
        ChoosingCrateDeployment draft ->
            Just draft.squares

        ChoosingFactoryDeployment draft ->
            case draft.stage of
                ChoosingDeploymentSquare targets ->
                    Just (List.map .position targets)

                OrderingDeployment _ ->
                    Nothing

        _ ->
            Nothing


{-| A deployment has an exit once the player can give the unit an
order or choose additional cargo at the exit or destination.
-}
type alias PlacedDeployment =
    { unit : Unit
    , preload : Maybe Plan.Preload
    , exitCrate : Maybe ExitCrate
    }


placedDeployment : Model -> Maybe PlacedDeployment
placedDeployment model =
    let
        placed : FactoryDraft -> Maybe PlacedDeployment
        placed draft =
            Just (PlacedDeployment draft.unit draft.preload draft.exitCrate)
    in
    case model of
        ChoosingPassengers choice ->
            unloadingDeployment choice.truck

        ChoosingExits planning ->
            unloadingDeployment planning.truck

        ChoosingExitCrate draft _ _ ->
            placed draft

        ChoosingDeploymentCargo pickup ->
            Just
                (PlacedDeployment
                    pickup.unit
                    pickup.deployment.preload
                    pickup.deployment.exitCrate
                )

        ChoosingFactoryDeployment draft ->
            case draft.stage of
                OrderingDeployment _ ->
                    placed draft

                ChoosingDeploymentSquare _ ->
                    Nothing

        _ ->
            Nothing


unloadingDeployment : UnloadingTruck -> Maybe PlacedDeployment
unloadingDeployment truck =
    case UnloadingTruck.deployment truck of
        Just pending ->
            Just (PlacedDeployment pending.unit pending.deployment.preload pending.deployment.exitCrate)

        Nothing ->
            Nothing


afterDeployment : List Unit -> CompletedDeployment -> Model -> Model
afterDeployment units completed model =
    let
        finished : Model
        finished =
            setSelection Nothing model
    in
    case completed of
        UnitDeployment deployment ->
            let
                picking : Model
                picking =
                    ChoosingDismountedInfantry deployment.unitId (orders model)
            in
            if List.isEmpty (dismountedInfantryChoices units picking) then
                finished

            else
                picking

        CrateDeployment _ ->
            finished


completedFactoryDeployment : Model -> Maybe CompletedDeployment
completedFactoryDeployment model =
    case model of
        FactoryDeploymentOrdered completed _ ->
            Just completed

        _ ->
            Nothing


startUnload : UnitId -> Movement.Option -> Model -> Model
startUnload truckId move model =
    startTruckUnload (UnloadingTruck.moving truckId move) model


startStationaryUnload : UnitId -> Coordinate -> Model -> Model
startStationaryUnload truckId position model =
    startTruckUnload (UnloadingTruck.stationary truckId position) model


unloadChoice : Model -> Maybe UnloadChoice
unloadChoice model =
    case model of
        ChoosingPassengers choice ->
            Just choice

        _ ->
            Nothing


{-| Unlike boarding moves, dismounts always need a free exit.
-}
reservePlanDestinations : Plan -> Model -> Model
reservePlanDestinations factoryPlan model =
    case model of
        ChoosingPassengers choice ->
            let
                deployments : List Plan.Deployment
                deployments =
                    case UnloadingTruck.deployment choice.truck of
                        Just pending ->
                            pending.deployment :: Plan.deployments factoryPlan

                        Nothing ->
                            Plan.deployments factoryPlan
            in
            ChoosingPassengers
                { choice
                    | reserved =
                        { passengers = Plan.reservedSquares deployments
                        , crates =
                            List.map .destination (Plan.crateDeployments factoryPlan)
                        }
                }

        _ ->
            model


unloadPlanning : Model -> Maybe UnloadPlanning
unloadPlanning model =
    case model of
        ChoosingExits unloading ->
            Just unloading

        _ ->
            Nothing


{-| Check the whole selection, including scarce exits and passenger supplies.
Checked cargo always remains removable.
-}
canSelectUnloadCargo :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> UnloadCargo
    -> Model
    -> InvariantCheck InvariantViolation Bool
canSelectUnloadCargo map units ownPlayer movementRules supplyCrates cargo model =
    case model of
        ChoosingPassengers choice ->
            UnloadPlanning.canSelectCargo
                (unloadOptions map units ownPlayer movementRules supplyCrates)
                cargo
                choice

        _ ->
            IC.happy False


toggleAvailableUnloadCargo :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> UnloadCargo
    -> Bool
    -> Model
    -> InvariantCheck InvariantViolation Model
toggleAvailableUnloadCargo map units ownPlayer movementRules supplyCrates cargo checked model =
    if not checked then
        IC.happy (toggleUnloadCargo cargo False model)

    else
        let
            toggleIfAvailable : Bool -> Model
            toggleIfAvailable available =
                if available then
                    toggleUnloadCargo cargo True model

                else
                    model
        in
        canSelectUnloadCargo map units ownPlayer movementRules supplyCrates cargo model
            |> IC.map toggleIfAvailable


toggleUnloadPassenger : UnitId -> Bool -> Model -> Model
toggleUnloadPassenger id =
    toggleUnloadCargo (UnloadCargo.Passenger id)


toggleUnloadCargo : UnloadCargo -> Bool -> Model -> Model
toggleUnloadCargo cargo checked model =
    case model of
        ChoosingPassengers choice ->
            ChoosingPassengers (UnloadPlanning.toggleCargo cargo checked choice)

        _ ->
            model


confirmUnloadPassengers :
    List Unit
    -> List Supply.GroundCrate
    -> List Building
    -> (UnloadPlanning -> InvariantCheck InvariantViolation (List Movement.Option))
    -> Model
    -> InvariantCheck InvariantViolation Model
confirmUnloadPassengers units supplyCrates depots exitOptions model =
    case model of
        ChoosingPassengers choice ->
            UnloadPlanning.confirm exitOptions choice
                |> IC.map (applyUnloadStep units supplyCrates depots)

        _ ->
            IC.happy model


saveUnloadDestination :
    List Unit
    -> List Supply.GroundCrate
    -> List Building
    -> (UnloadPlanning -> InvariantCheck InvariantViolation (List Movement.Option))
    -> Coordinate
    -> Model
    -> InvariantCheck InvariantViolation Model
saveUnloadDestination units supplyCrates depots exitOptions destination model =
    case model of
        ChoosingExits planning ->
            UnloadPlanning.saveDestination exitOptions destination planning
                |> IC.map (applyUnloadStep units supplyCrates depots)

        _ ->
            IC.happy model


showSubmissionWarning : Model -> Model
showSubmissionWarning model =
    case model of
        OrdinaryPlanning drafts ->
            if orderGuideOpen model || choosingDirection model then
                model

            else
                ConfirmingSubmission drafts

        _ ->
            model


submissionWarningOpen : Model -> Bool
submissionWarningOpen model =
    case model of
        ConfirmingSubmission _ ->
            True

        _ ->
            False


dismissDialog : Model -> Model
dismissDialog model =
    case model of
        ConfirmingSubmission drafts ->
            OrdinaryPlanning drafts

        ChoosingCargo _ _ pickup ->
            OrdinaryPlanning pickup.drafts

        ChoosingExitCrate draft _ _ ->
            ChoosingFactoryDeployment { draft | exitCrate = Just ExitCrate.Leave }

        ChoosingDeploymentCargo pickup ->
            saveUnitDeployment pickup.deployment pickup.orders

        ChoosingPassengers choice ->
            if UnloadingTruck.deployment choice.truck /= Nothing then
                setSelection Nothing model

            else
                setSelection (selection model) model

        _ ->
            case selection model of
                Just (UnitSelection { id, interaction }) ->
                    case interaction of
                        OrderMenu (ReadingGuide menu) ->
                            setUnitInteraction id (OrderMenu (ChoosingOrder menu)) model

                        _ ->
                            model

                _ ->
                    model


setPickupChoices : List CargoChoice -> Model -> Model
setPickupChoices choices model =
    case model of
        ChoosingCargo id source pickup ->
            ChoosingCargo id source { pickup | choices = choices }

        ChoosingExitCrate draft freight _ ->
            ChoosingExitCrate draft freight choices

        ChoosingDeploymentCargo pickup ->
            ChoosingDeploymentCargo { pickup | choices = choices }

        _ ->
            model


confirmCargoPickup :
    Int
    -> Model
    -> InvariantCheck InvariantViolation Model
confirmCargoPickup drumCapacity model =
    case model of
        ChoosingExitCrate draft freight choices ->
            if List.member GroundLoad choices then
                ChoosingFactoryDeployment
                    { draft
                        | exitCrate = Just ExitCrate.Load
                        , unit = Factory.loadCrate freight.stock draft.unit
                    }
                    |> IC.happy

            else
                IC.happy model

        ChoosingDeploymentCargo pickup ->
            let
                ground : Maybe ResourceKind
                ground =
                    selectedGroundFreight pickup.choices pickup.ground

                route : List Coordinate
                route =
                    Plan.path deployment

                deployment : Plan.Deployment
                deployment =
                    pickup.deployment

                order : Plan.DeploymentOrder
                order =
                    case selectedBuildingLoad drumCapacity pickup.target pickup.choices of
                        Just (PlannedOrder.LoadingCrates count) ->
                            Plan.LoadDepot route count ground

                        Just (PlannedOrder.LoadingRefineryFuel load) ->
                            Plan.LoadDrums route load ground

                        _ ->
                            Plan.routeWithGroundPickup route ground
            in
            saveUnitDeployment
                { deployment | order = order }
                pickup.orders
                |> IC.happy

        ChoosingCargo id source pickup ->
            let
                drafts : Drafts
                drafts =
                    pickup.drafts

                truckOrder : Maybe PlannedOrder
                truckOrder =
                    ListUtil.find (\order -> order.unitId == id) drafts.orders
            in
            case truckOrder of
                Just order ->
                    savePickup drumCapacity order source pickup
                        |> IC.happy

                Nothing ->
                    IC.violated (LoadingOrderNotFound id) (OrdinaryPlanning drafts)

        _ ->
            IC.happy model


selectedGroundFreight :
    List CargoChoice
    -> Maybe Supply.GroundCrate
    -> Maybe ResourceKind
selectedGroundFreight choices freight =
    if List.member GroundLoad choices then
        Maybe.map (.stock >> .kind) freight

    else
        Nothing


selectedDrums :
    Int
    -> Supply.Stock
    -> List CargoChoice
    -> Maybe PlannedOrder.RefineryLoad
selectedDrums drumCapacity stock choices =
    let
        count : Int
        count =
            List.length (CargoChoice.stockIndices choices)
    in
    if (count > 0) && (stock.current > 0) then
        Just
            { drums = count
            , fuel = min stock.current (count * drumCapacity)
            }

    else
        Nothing


savePickup :
    Int
    -> PlannedOrder
    -> PickupSource
    -> PickupDraft
    -> Model
savePickup drumCapacity order source pickup =
    let
        drafts : Drafts
        drafts =
            pickup.drafts

        building : Maybe PlannedOrder.BuildingLoad
        building =
            case source of
                GroundOnly _ ->
                    Nothing

                AtBuilding target _ ->
                    selectedBuildingLoad
                        drumCapacity
                        target
                        pickup.choices

        ground : Maybe ResourceKind
        ground =
            case source of
                GroundOnly freight ->
                    selectedGroundFreight pickup.choices (Just freight)

                AtBuilding _ freight ->
                    selectedGroundFreight pickup.choices freight

        selected : Maybe Selection
        selected =
            case building of
                Just (PlannedOrder.LoadingFactoryCargo _) ->
                    drafts.selection

                Nothing ->
                    drafts.selection

                Just _ ->
                    Just (Inspecting (UnitInspection order.unitId))

        save : PlannedOrder.SupplyHandling -> Model
        save handling =
            let
                transfer : PlannedOrder
                transfer =
                    { unitId = order.unitId
                    , action =
                        PlannedOrder.SupplyTransfer
                            { route = PlannedOrder.path order
                            , destination = PlannedOrder.destination order
                            , passengers = PlannedOrder.unloads order
                            , handling = handling
                            }
                    }

                others : List PlannedOrder
                others =
                    List.filter
                        (\other -> other.unitId /= order.unitId)
                        drafts.orders
            in
            OrdinaryPlanning
                { orders = transfer :: others
                , selection = selected
                }
    in
    PlannedOrder.supplyHandling
        ground
        (PlannedOrder.crateUnloads order)
        building
        |> Maybe.map save
        |> Maybe.withDefault (OrdinaryPlanning drafts)


selectedBuildingLoad :
    Int
    -> LoadingTarget
    -> List CargoChoice
    -> Maybe PlannedOrder.BuildingLoad
selectedBuildingLoad drumCapacity target choices =
    let
        count : Int
        count =
            List.length (CargoChoice.stockIndices choices)

        passenger : CargoChoice -> Maybe UnitId
        passenger choice =
            case choice of
                FactoryPassenger id ->
                    Just id

                _ ->
                    Nothing
    in
    case target of
        FactoryLoading _ ->
            let
                passengers : List UnitId
                passengers =
                    List.filterMap passenger choices
            in
            if (count == 0) && List.isEmpty passengers then
                Nothing

            else
                Just
                    (PlannedOrder.LoadingFactoryCargo
                        { crates = count
                        , passengers = passengers
                        }
                    )

        RefineryLoading stock ->
            selectedDrums drumCapacity stock choices
                |> Maybe.map PlannedOrder.LoadingRefineryFuel

        DepotLoading _ ->
            if count > 0 then
                Just (PlannedOrder.LoadingCrates count)

            else
                Nothing


chooseUnloadSquare :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Coordinate
    -> Model
    -> InvariantCheck InvariantViolation Model
chooseUnloadSquare map units ownPlayer movementRules supplyCrates depots destination model =
    model
        |> saveUnloadDestination units
            supplyCrates
            depots
            (UnloadPlanning.availableOptions (unloadOptions map units ownPlayer movementRules supplyCrates))
            destination
        |> IC.andThen (promptDismountedOrders map units)


promptDismountedOrders : Map -> List Unit -> Model -> InvariantCheck InvariantViolation Model
promptDismountedOrders map units model =
    case selectedUnitFromSelection units (selection model) of
        Just unit ->
            case ( model, Unit.carrierId unit, selection model ) of
                ( OrdinaryPlanning _, Just truckId, Just (Inspecting _) ) ->
                    advanceDismountedOrders units truckId model

                ( _, Nothing, _ ) ->
                    promptTruckDismountedOrders map units unit.id model

                _ ->
                    IC.happy model

        Nothing ->
            missingSelectedUnit (selection model) model


withoutStalePickupHolds : Map -> List Unit -> PickupDraft -> PickupDraft
withoutStalePickupHolds map units pickup =
    let
        freshOrders : List PlannedOrder
        freshOrders =
            PlannedTransport.withoutStalePassengerHolds map units pickup.drafts.orders
    in
    { pickup | drafts = setDraftOrders freshOrders pickup.drafts }


{-| Open the infantry picker once the truck finishes its cargo choices.
Loading dialogs keep precedence when both workflows are available.
-}
promptTruckDismountedOrders : Map -> List Unit -> UnitId -> Model -> InvariantCheck InvariantViolation Model
promptTruckDismountedOrders map units truckId original =
    let
        model : Model
        model =
            case original of
                OrdinaryPlanning drafts ->
                    OrdinaryPlanning
                        (drafts
                            |> setDraftOrders (PlannedTransport.withoutStalePassengerHolds map units drafts.orders)
                        )

                ChoosingCargo id source pickup ->
                    ChoosingCargo
                        id
                        source
                        (withoutStalePickupHolds map units pickup)

                _ ->
                    original
    in
    case model of
        OrdinaryPlanning drafts ->
            let
                openPicker : List DismountedInfantry -> Model
                openPicker passengers =
                    if List.isEmpty passengers then
                        model

                    else
                        ChoosingDismountedInfantry truckId drafts.orders
            in
            unorderedDismounts units truckId drafts.orders
                |> IC.map openPicker

        _ ->
            IC.happy model


advanceDismountedOrders : List Unit -> UnitId -> Model -> InvariantCheck InvariantViolation Model
advanceDismountedOrders units truckId model =
    let
        openNext : List DismountedInfantry -> Model
        openNext passengers =
            case List.head passengers of
                Just passenger ->
                    openDismountedOrderMenu passenger.unit.id model

                Nothing ->
                    model
    in
    unorderedDismounts units truckId (orders model)
        |> IC.map openNext


unorderedDismounts :
    List Unit
    -> UnitId
    -> List PlannedOrder
    -> InvariantCheck InvariantViolation (List DismountedInfantry)
unorderedDismounts units truckId drafts =
    case ListUtil.find (\order -> order.unitId == truckId) drafts of
        Just order ->
            unorderedPassengers units drafts order

        Nothing ->
            IC.happy []


unorderedPassengers :
    List Unit
    -> List PlannedOrder
    -> PlannedOrder
    -> InvariantCheck InvariantViolation (List DismountedInfantry)
unorderedPassengers units drafts order =
    PlannedTransport.dismountedInfantry units order
        |> IC.mapError TransportInvariantViolated
        |> IC.map (List.filter (needsDismountOrder drafts))


needsDismountOrder : List PlannedOrder -> DismountedInfantry -> Bool
needsDismountOrder drafts passenger =
    not (List.any (\order -> order.unitId == passenger.unit.id) drafts)


dismountedInfantryChoices : List Unit -> Model -> List DismountedInfantry
dismountedInfantryChoices units model =
    case model of
        ChoosingDismountedInfantry truckId drafts ->
            unorderedDismounts units truckId drafts
                |> IC.resolve (\_ valid -> valid)

        _ ->
            []


selectDismountedInfantry : List Unit -> UnitId -> Model -> InvariantCheck InvariantViolation Model
selectDismountedInfantry units id model =
    case model of
        ChoosingDismountedInfantry truckId drafts ->
            let
                choose : List DismountedInfantry -> Model
                choose passengers =
                    if List.any (\passenger -> passenger.unit.id == id) passengers then
                        openDismountedOrderMenu id model

                    else
                        model
            in
            dismountPickerPassengers units truckId drafts
                |> IC.map choose

        _ ->
            IC.happy model


dismountPickerPassengers :
    List Unit
    -> UnitId
    -> List PlannedOrder
    -> InvariantCheck InvariantViolation (List DismountedInfantry)
dismountPickerPassengers units truckId drafts =
    case ListUtil.find (\order -> order.unitId == truckId) drafts of
        Just order ->
            unorderedPassengers units drafts order

        Nothing ->
            IC.violated (DismountTruckOrderNotFound truckId) []


openDismountedOrderMenu : UnitId -> Model -> Model
openDismountedOrderMenu id =
    setUnitInteraction id Selection.openOrderMenu


dismountOrderProgress : List Unit -> Model -> Maybe DismountOrderProgress
dismountOrderProgress units model =
    let
        selected : Maybe Selection
        selected =
            selection model
    in
    case ( selected, selectedUnitFromSelection units selected ) of
        ( Just (UnitSelection _), Just unit ) ->
            let
                progressForTruck : UnitId -> Maybe DismountOrderProgress
                progressForTruck truckId =
                    let
                        drafts : List PlannedOrder
                        drafts =
                            orders model

                        pending : List DismountedInfantry
                        pending =
                            List.filter (needsDismountOrder drafts) passengers

                        passengers : List DismountedInfantry
                        passengers =
                            case ListUtil.find (\order -> order.unitId == truckId) drafts of
                                Just order ->
                                    PlannedTransport.dismountedInfantry units order
                                        |> IC.resolve (\_ valid -> valid)

                                Nothing ->
                                    []

                        total : Int
                        total =
                            List.length passengers
                    in
                    if List.any (\passenger -> passenger.unit.id == unit.id) pending then
                        Just
                            { current = total - List.length pending + 1
                            , total = total
                            }

                    else
                        Nothing
            in
            Unit.carrierId unit |> Maybe.andThen progressForTruck

        _ ->
            Nothing


holdRemainingInfantry : List Unit -> Model -> InvariantCheck InvariantViolation Model
holdRemainingInfantry units model =
    let
        finish : UnitId -> List PlannedOrder -> List DismountedInfantry -> Model
        finish truckId drafts passengers =
            let
                holdAtExit : DismountedInfantry -> PlannedOrder
                holdAtExit passenger =
                    { unitId = passenger.unit.id
                    , action = PlannedOrder.Hold passenger.destination
                    }

                holds : List PlannedOrder
                holds =
                    List.map holdAtExit passengers
            in
            OrdinaryPlanning
                { orders = holds ++ drafts
                , selection = Just (Inspecting (UnitInspection truckId))
                }
    in
    case model of
        ChoosingDismountedInfantry truckId drafts ->
            dismountPickerPassengers units truckId drafts
                |> IC.map (finish truckId drafts)

        _ ->
            IC.happy model


{-| After revoking a pickup hold the passenger can move away or
wait for the truck. Other stationary actions would block its arrival.
-}
availableOrders :
    Factory.Transport
    -> List Building
    -> Unit
    -> Model
    -> List UnitOrder.Order
availableOrders projected buildings unit model =
    let
        available : List UnitOrder.Order
        available =
            UnitOrder.available buildings unit

        truckArriving : Coordinate -> Bool
        truckArriving position =
            PlannedTransport.loadingTarget
                projected.units
                unit
                position
                projected.orders
                /= Nothing

        waitingForPickup : Bool
        waitingForPickup =
            Unit.canRide unit
                && (Maybe.map truckArriving (Unit.mapPosition unit) == Just True)
    in
    if (activeDeployment model /= Nothing) || waitingForPickup then
        List.filter UnitOrder.isMoveOrHold available

    else
        available


orderChoices :
    List Factory.Reinforcement
    -> Map
    -> List Unit
    -> List Movement.Rule
    -> List Building
    -> Unit
    -> Model
    -> InvariantCheck InvariantViolation (List UnitOrder.Choice)
orderChoices reinforcements map units rules buildings unit model =
    let
        projected : Factory.Transport
        projected =
            Factory.transport reinforcements units (orders model)

        movementStatus :
            MovePurpose
            -> InvariantCheck InvariantViolation UnitOrder.Availability
        movementStatus purpose =
            let
                status : Bool -> UnitOrder.Availability
                status allowed =
                    if allowed then
                        UnitOrder.Enabled

                    else
                        case purpose of
                            NormalMove ->
                                UnitOrder.NoMoveDestination

                            AttackMove ->
                                UnitOrder.NoAttackDestination
            in
            MovePlanning.canStart purpose map projected rules unit
                |> IC.mapError MovementInvariantViolated
                |> IC.map status

        availability :
            UnitOrder.Order
            -> InvariantCheck InvariantViolation UnitOrder.Availability
        availability order =
            if not (UnitOrder.canUse map buildings unit order) then
                IC.happy UnitOrder.Disabled

            else
                case order of
                    UnitOrder.Move ->
                        movementStatus NormalMove

                    UnitOrder.AttackMove ->
                        movementStatus AttackMove

                    _ ->
                        IC.happy UnitOrder.Enabled

        addChoice :
            UnitOrder.Order
            -> InvariantCheck InvariantViolation (List UnitOrder.Choice)
            -> InvariantCheck InvariantViolation (List UnitOrder.Choice)
        addChoice order rest =
            let
                prepend :
                    UnitOrder.Availability
                    -> InvariantCheck InvariantViolation (List UnitOrder.Choice)
                prepend status =
                    IC.map ((::) (UnitOrder.Choice order status)) rest
            in
            IC.andThen prepend (availability order)
    in
    availableOrders projected buildings unit model
        |> List.foldr addChoice (IC.happy [])


applyOrder :
    List Factory.Reinforcement
    -> Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> UnitOrder.Order
    -> Model
    -> InvariantCheck InvariantViolation Model
applyOrder reinforcements map units ownPlayer movementRules supplyCrates depots order model =
    case ( selection model, hasDialog model ) of
        ( Just (UnitSelection { interaction }), False ) ->
            case interaction of
                OrderMenu _ ->
                    case selectedUnit map units model of
                        Just unit ->
                            applyUnitOrder
                                reinforcements
                                map
                                units
                                ownPlayer
                                movementRules
                                supplyCrates
                                depots
                                order
                                unit
                                model

                        Nothing ->
                            missingSelectedUnit (selection model) model

                _ ->
                    IC.happy model

        _ ->
            IC.violated (OrderPickedWithoutActiveMenu order) model


orderGuideOpen : Model -> Bool
orderGuideOpen model =
    case selection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                OrderMenu (ReadingGuide _) ->
                    True

                _ ->
                    False

        _ ->
            False


openOrderGuide : Map -> List Unit -> PlayerNumber -> Model -> Model
openOrderGuide map units ownPlayer model =
    case ( selection model, orderMenuUnit map units model ) of
        ( Just (UnitSelection { id, interaction }), Just unit ) ->
            case interaction of
                OrderMenu (ChoosingOrder menu) ->
                    if isOwnUnit ownPlayer unit then
                        setUnitInteraction id (OrderMenu (ReadingGuide menu)) model

                    else
                        model

                _ ->
                    model

        _ ->
            model


orderMenuUnit : Map -> List Unit -> Model -> Maybe Unit
orderMenuUnit map units model =
    orderMenuUnitId model
        |> Maybe.andThen (\_ -> selectedUnit map units model)


{-| The desktop menu remains visible behind the guide while input is disabled.
-}
visibleOrderMenuUnit : Map -> List Unit -> Model -> Maybe Unit
visibleOrderMenuUnit map units model =
    if orderGuideOpen model then
        selectedUnit map units model

    else
        orderMenuUnit map units model


{-| Identify the open menu even if its unit is missing from the board. A
matching order pick still needs to report that failed lookup.
-}
orderMenuUnitId : Model -> Maybe UnitId
orderMenuUnitId model =
    case ( selection model, hasDialog model ) of
        ( Just (UnitSelection { id, interaction }), False ) ->
            case interaction of
                OrderMenu _ ->
                    Just id

                _ ->
                    Nothing

        _ ->
            Nothing


focusOrder : Map -> List Unit -> UnitOrder.MenuOption -> Model -> Model
focusOrder map units order model =
    case ( selection model, orderMenuUnit map units model ) of
        ( Just (UnitSelection selected), Just _ ) ->
            case selected.interaction of
                OrderMenu (ChoosingOrder menu) ->
                    model
                        |> setUnitInteraction selected.id
                            (OrderMenu (ChoosingOrder { menu | focused = Just order }))

                _ ->
                    model

        _ ->
            model


canRevokeOrder : Map -> List Unit -> PlayerNumber -> UnitId -> Model -> Bool
canRevokeOrder map units ownPlayer unitId model =
    case ( model, selectedUnit map units model ) of
        ( OrdinaryPlanning drafts, Just unit ) ->
            let
                selectionAllowsRevoking : Bool
                selectionAllowsRevoking =
                    case drafts.selection of
                        Just (Inspecting (UnitInspection _)) ->
                            True

                        Just (UnitSelection { interaction }) ->
                            case interaction of
                                OrderMenu _ ->
                                    True

                                _ ->
                                    False

                        _ ->
                            False
            in
            selectionAllowsRevoking
                && (unit.id == unitId)
                && isOwnUnit ownPlayer unit
                && (Unit.carrierId unit == Nothing)
                && List.any (\order -> order.unitId == unitId) drafts.orders

        _ ->
            False


revokeOrders :
    List Unit
    -> List UnitId
    -> Model
    -> InvariantCheck InvariantViolation Model
revokeOrders units ids model =
    OrderDependencies.revoke units ids (orders model)
        |> IC.mapError OrderDependenciesInvariantViolated
        |> IC.map (\retained -> setOrders retained model)


revokeSelectedOrder :
    Map
    -> List Unit
    -> PlayerNumber
    -> Model
    -> InvariantCheck InvariantViolation Model
revokeSelectedOrder map units ownPlayer model =
    case selectedUnit map units model of
        Just unit ->
            if canRevokeOrder map units ownPlayer unit.id model then
                revokeOrders units [ unit.id ] model
                    |> IC.andThen (inspectSelectedUnit map units)

            else
                IC.happy model

        Nothing ->
            missingSelectedUnit (selection model) model


saveDirection :
    Map
    -> List Unit
    -> PlayerNumber
    -> Direction
    -> Model
    -> InvariantCheck InvariantViolation Model
saveDirection map units ownPlayer direction model =
    case selection model of
        Just (UnitSelection { id, interaction }) ->
            let
                saveOrder : Maybe PlannedOrder -> InvariantCheck InvariantViolation Model
                saveOrder maybeOrder =
                    case maybeOrder of
                        Just order ->
                            case model of
                                ChoosingFactoryDeployment draft ->
                                    saveDeploymentAttack draft order

                                _ ->
                                    model
                                        |> setOrders (order :: List.filter (\other -> other.unitId /= id) (orders model))
                                        |> finishUnitOrder map units

                        Nothing ->
                            IC.happy model
            in
            case interaction of
                ChoosingDirection planning ->
                    case planning of
                        DirectionPlanning.AttackMove move _ ->
                            DirectionPlanning.attackOrder id move direction
                                |> saveOrder

                        DirectionPlanning.Stationary purpose _ ->
                            case selectedUnit map units model of
                                Just unit ->
                                    let
                                        canSave : Bool
                                        canSave =
                                            isOwnUnit ownPlayer unit
                                                && not (PlannedTransport.receivingLoad units unit (orders model))
                                    in
                                    if canSave then
                                        DirectionPlanning.stationaryOrder purpose unit direction
                                            |> IC.mapError DirectionInvariantViolated
                                            |> IC.andThen saveOrder

                                    else
                                        IC.happy model

                                Nothing ->
                                    missingSelectedUnit (selection model) model

                _ ->
                    IC.happy model

        _ ->
            IC.happy model


selectUnit :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> UnitId
    -> Model
    -> InvariantCheck InvariantViolation Model
selectUnit map units ownPlayer movementRules supplyCrates depots id model =
    case ListUtil.find (\unit -> unit.id == id) units of
        Nothing ->
            IC.happy model

        Just unit ->
            let
                selected : Maybe Unit
                selected =
                    selectedUnit map units model

                isSelected : Bool
                isSelected =
                    Maybe.map .id selected == Just id

                choosingMoveOrUnload : Bool
                choosingMoveOrUnload =
                    if isSelected then
                        Maybe.map MovePlanning.purpose (movementPlanning model) == Just AttackMove

                    else
                        (pathPreview model /= Nothing) || (unloadPlanning model /= Nothing)

                destination : Maybe Coordinate
                destination =
                    if isSelected then
                        -- Dismounting infantry attack from the planned exit.
                        Maybe.andThen Unit.mapPosition selected

                    else
                        Unit.mapPosition unit

                choosingOccupiedDestination : Bool
                choosingOccupiedDestination =
                    choosingIndirectFire model || choosingMoveOrUnload

                nextSelection : Selection
                nextSelection =
                    unitSelection map units ownPlayer unit model

                reopeningOrders : Bool
                reopeningOrders =
                    (selection model == Just (Inspecting (UnitInspection id)))
                        && (nextSelection /= Inspecting (UnitInspection id))
            in
            if choosingOccupiedDestination then
                destination
                    |> Maybe.map
                        (\position ->
                            selectTile
                                map
                                units
                                ownPlayer
                                movementRules
                                supplyCrates
                                depots
                                position
                                model
                        )
                    |> Maybe.withDefault (IC.happy model)

            else if isSelected && not reopeningOrders then
                IC.happy (setSelection Nothing model)

            else
                IC.happy (setSelection (Just nextSelection) model)


selectNextUnorderedUnit : Map -> List Unit -> PlayerNumber -> Model -> Model
selectNextUnorderedUnit map units ownPlayer model =
    case ( model, hasDialog model ) of
        ( OrdinaryPlanning _, False ) ->
            let
                candidates : List Unit
                candidates =
                    missingOrders map units ownPlayer (orders model)

                currentId : Maybe UnitId
                currentId =
                    selectedUnit map units model |> Maybe.map .id

                afterCurrent : List Unit -> List Unit
                afterCurrent remaining =
                    case remaining of
                        [] ->
                            []

                        first :: rest ->
                            if Just first.id == currentId then
                                rest

                            else
                                afterCurrent rest

                next : Maybe Unit
                next =
                    case List.head (afterCurrent candidates) of
                        Just unit ->
                            Just unit

                        Nothing ->
                            List.head candidates
            in
            case next of
                Just unit ->
                    setSelection (Just (unitSelection map units ownPlayer unit model)) model

                Nothing ->
                    model

        _ ->
            model


selectTile :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Coordinate
    -> Model
    -> InvariantCheck InvariantViolation Model
selectTile map units ownPlayer movementRules supplyCrates depots position model =
    case factoryDeploymentSquares model of
        Just squares ->
            if List.member position squares then
                chooseDeploymentSquare supplyCrates position model |> IC.happy

            else
                IC.happy model

        Nothing ->
            if choosingIndirectFire model then
                saveIndirectFire map units position model

            else
                selectTransportTile map units ownPlayer movementRules supplyCrates depots position model


chooseDeploymentSquare :
    List Supply.GroundCrate
    -> Coordinate
    -> Model
    -> Model
chooseDeploymentSquare freight position model =
    case model of
        ChoosingCrateDeployment draft ->
            FactoryDeploymentOrdered
                (CrateDeployment
                    { factory = draft.factory
                    , destination = position
                    }
                )
                draft.orders

        ChoosingFactoryDeployment draft ->
            case draft.stage of
                ChoosingDeploymentSquare targets ->
                    ListUtil.find (\target -> target.position == position) targets
                        |> Maybe.map (deployUnit freight draft)
                        |> Maybe.withDefault model

                OrderingDeployment _ ->
                    model

        _ ->
            model


deployUnit :
    List Supply.GroundCrate
    -> FactoryDraft
    -> Factory.DeploymentTarget
    -> Model
deployUnit freight draft target =
    let
        fullTruck : Bool
        fullTruck =
            Unit.freightCount draft.unit
                + List.length (Plan.passengerIds draft.preload)
                >= draft.unit.cargoCapacity

        deployForPickup : List PlannedOrder -> Model
        deployForPickup =
            saveUnitDeployment
                (Plan.Deployment draft.unit.id target.position Nothing Nothing Plan.Hold)
    in
    case target.action of
        Factory.ChooseOrder ->
            let
                placed : FactoryDraft
                placed =
                    { draft
                        | unit =
                            Factory.deployPreview
                                draft.factory
                                target.position
                                draft.unit
                        , stage = OrderingDeployment Selection.openOrderMenu
                    }
            in
            case ( draft.unit.kind, groundFreightAt freight target.position ) of
                ( Kind.Truck, Just crate ) ->
                    if crate.stock.kind == ResourceKind.Supply then
                        if fullTruck then
                            ChoosingFactoryDeployment { placed | exitCrate = Just ExitCrate.Leave }

                        else
                            ChoosingExitCrate placed crate []

                    else
                        ChoosingFactoryDeployment placed

                _ ->
                    ChoosingFactoryDeployment placed

        Factory.WaitForTruck ->
            deployForPickup draft.orders

        Factory.BoardParkedTruck truckId ->
            if List.any (\order -> order.unitId == truckId) draft.orders then
                deployForPickup draft.orders

            else
                deployForPickup
                    ({ unitId = truckId
                     , action = PlannedOrder.Hold target.position
                     }
                        :: draft.orders
                    )


selectTransportTile :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Coordinate
    -> Model
    -> InvariantCheck InvariantViolation Model
selectTransportTile map units ownPlayer movementRules supplyCrates depots position model =
    if unloadPlanning model /= Nothing then
        chooseUnloadSquare
            map
            units
            ownPlayer
            movementRules
            supplyCrates
            depots
            position
            model

    else
        selectMovementTile
            map
            units
            ownPlayer
            movementRules
            supplyCrates
            depots
            position
            model


previewTile :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> Coordinate
    -> Model
    -> Model
previewTile map units ownPlayer movementRules position model =
    case selection model of
        Just (UnitSelection selected) ->
            case selected.interaction of
                ChoosingMove planning ->
                    let
                        savePreview : MovePlanning -> Model
                        savePreview updated =
                            setUnitInteraction selected.id (ChoosingMove updated) model
                    in
                    case selectedUnit map units model of
                        Just unit ->
                            if isOwnUnit ownPlayer unit then
                                MovePlanning.previewTo map units movementRules unit position planning
                                    |> Maybe.map savePreview
                                    |> Maybe.withDefault model

                            else
                                model

                        Nothing ->
                            model

                ChoosingIndirectFire planning ->
                    setUnitInteraction selected.id
                        (ChoosingIndirectFire (IndirectFirePlanning.previewTo map position planning))
                        model

                _ ->
                    model

        _ ->
            model


extendPath :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> Direction
    -> Model
    -> Model
extendPath map units ownPlayer movementRules direction model =
    case ( selectedUnit map units model, movementPlanning model ) of
        ( Just unit, Just planning ) ->
            let
                savePreview : MovePlanning -> Model
                savePreview updated =
                    setUnitInteraction unit.id (ChoosingMove updated) model
            in
            if isOwnUnit ownPlayer unit then
                MovePlanning.extendPath map units movementRules unit direction planning
                    |> Maybe.map savePreview
                    |> Maybe.withDefault model

            else
                model

        _ ->
            model


confirmPath :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Model
    -> InvariantCheck InvariantViolation Model
confirmPath map units ownPlayer movementRules supplyCrates depots model =
    case pathPreview model of
        Just preview ->
            selectMovementTile
                map
                units
                ownPlayer
                movementRules
                supplyCrates
                depots
                preview.destination
                model

        Nothing ->
            IC.happy model


choosingIndirectFire : Model -> Bool
choosingIndirectFire model =
    case selection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                ChoosingIndirectFire _ ->
                    True

                _ ->
                    False

        _ ->
            False


indirectTargetPreview : Model -> Maybe Coordinate
indirectTargetPreview model =
    case selection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                ChoosingIndirectFire planning ->
                    IndirectFirePlanning.targetPreview planning

                _ ->
                    Nothing

        _ ->
            Nothing


clearTargetPreview : Model -> Model
clearTargetPreview model =
    case selection model of
        Just (UnitSelection selected) ->
            case selected.interaction of
                ChoosingIndirectFire planning ->
                    setUnitInteraction selected.id (ChoosingIndirectFire (IndirectFirePlanning.clearPreview planning)) model

                _ ->
                    model

        _ ->
            model


indirectTargets : Map -> Model -> List Coordinate
indirectTargets map model =
    case selection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                ChoosingIndirectFire planning ->
                    IndirectFirePlanning.targets map planning

                _ ->
                    []

        _ ->
            []


choosingDirection : Model -> Bool
choosingDirection model =
    case selection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                ChoosingDirection _ ->
                    True

                _ ->
                    False

        _ ->
            False


previewDirection : Direction -> Model -> Model
previewDirection direction model =
    case selection model of
        Just (UnitSelection selected) ->
            case selected.interaction of
                ChoosingDirection planning ->
                    setUnitInteraction selected.id
                        (ChoosingDirection (DirectionPlanning.preview direction planning))
                        model

                _ ->
                    model

        _ ->
            model


movementPlanning : Model -> Maybe MovePlanning
movementPlanning model =
    case selection model of
        Just (UnitSelection selected) ->
            case selected.interaction of
                ChoosingMove planning ->
                    Just planning

                _ ->
                    Nothing

        _ ->
            Nothing


destinationFeedback : Model -> DestinationFeedback
destinationFeedback model =
    case unloadPlanning model of
        Just planning ->
            planning.destinationFeedback

        Nothing ->
            movementPlanning model
                |> Maybe.map .destinationFeedback
                |> Maybe.withDefault NoDestinationFeedback


pathPreview : Model -> Maybe Movement.Option
pathPreview model =
    Maybe.map .preview (movementPlanning model)


moveOptions : Model -> List Movement.Option
moveOptions model =
    case unloadPlanning model of
        Just planning ->
            planning.options

        _ ->
            movementPlanning model
                |> Maybe.map MovePlanning.options
                |> Maybe.withDefault []


isOwnUnit : PlayerNumber -> Unit -> Bool
isOwnUnit ownPlayer unit =
    unit.playerNumber == ownPlayer


selectedUnitFromSelection : List Unit -> Maybe Selection -> Maybe Unit
selectedUnitFromSelection units selected =
    let
        id : Maybe UnitId
        id =
            case selected of
                Just (Inspecting (UnitInspection unitId)) ->
                    Just unitId

                Just (UnitSelection unit) ->
                    Just unit.id

                _ ->
                    Nothing
    in
    id |> Maybe.andThen (\unitId -> ListUtil.find (\unit -> unit.id == unitId) units)


missingOrders : Map -> List Unit -> PlayerNumber -> List PlannedOrder -> List Unit
missingOrders map units ownPlayer drafts =
    let
        missing : Unit -> Bool
        missing unit =
            isOwnUnit ownPlayer unit
                && Unit.onMap unit
                && not (List.any (\order -> order.unitId == unit.id) drafts)
    in
    units
        |> List.map (PlannedTransport.planningUnit map drafts)
        |> List.filter missing


submissionOrders :
    SubmissionContext
    -> List PlannedOrder
    -> Plan
    -> Result InvariantViolation (List PlannedOrder)
submissionOrders context drafts factoryPlan =
    let
        missing : Unit -> Bool
        missing unit =
            isOwnUnit context.ownPlayer unit
                && not (List.member unit.id (Plan.preloadedPassengers factoryPlan))
                && not (List.any (\order -> order.unitId == unit.id) drafts)

        addHold :
            Unit
            -> List PlannedOrder
            -> Result InvariantViolation (List PlannedOrder)
        addHold unit collected =
            case PlannedOrder.hold context.units (PlannedTransport.planningUnit context.map drafts unit) of
                Just hold ->
                    Ok (hold :: collected)

                Nothing ->
                    Err (OrderUnitHasNoPosition unit.id)

        collectHold :
            Unit
            -> Result InvariantViolation (List PlannedOrder)
            -> Result InvariantViolation (List PlannedOrder)
        collectHold unit =
            Result.andThen (addHold unit)

        validate :
            List PlannedOrder
            -> Result InvariantViolation (List PlannedOrder)
        validate =
            case Plan.deployments factoryPlan of
                [] ->
                    Ok

                deployments ->
                    validateFactoryDeployments context deployments
    in
    context.units
        |> List.filter missing
        |> List.foldl collectHold (Ok [])
        |> Result.map (List.reverse >> (++) drafts)
        |> Result.andThen validate


confirmPassengers :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Model
    -> InvariantCheck InvariantViolation Model
confirmPassengers map units ownPlayer movementRules supplyCrates depots model =
    case model of
        ChoosingPassengers choice ->
            let
                rawOptions :
                    UnloadPlanning
                    -> InvariantCheck InvariantViolation (List Movement.Option)
                rawOptions =
                    unloadOptions map units ownPlayer movementRules supplyCrates

                confirmIfPossible : Bool -> InvariantCheck InvariantViolation Model
                confirmIfPossible possible =
                    if possible then
                        confirmUnloadPassengers units supplyCrates depots (UnloadPlanning.availableOptions rawOptions) model

                    else
                        IC.happy model
            in
            UnloadPlanning.canConfirm rawOptions choice
                |> IC.andThen confirmIfPossible

        _ ->
            IC.happy model


focusedOrder : Model -> Maybe UnitOrder.MenuOption
focusedOrder model =
    orderMenu model |> Maybe.andThen .focused


orderMenu : Model -> Maybe Selection.Menu
orderMenu model =
    case selection model of
        Just (UnitSelection selected) ->
            case selected.interaction of
                OrderMenu (ChoosingOrder menu) ->
                    Just menu

                OrderMenu (ReadingGuide menu) ->
                    Just menu

                ChoosingIndirectFire _ ->
                    Nothing

                ChoosingMove _ ->
                    Nothing

                ChoosingDirection _ ->
                    Nothing

        _ ->
            Nothing


setOrderChoices : List UnitOrder.Choice -> Model -> Model
setOrderChoices choices model =
    case selection model of
        Just (UnitSelection { id, interaction }) ->
            case interaction of
                OrderMenu (ChoosingOrder menu) ->
                    setUnitInteraction id
                        (OrderMenu (ChoosingOrder { menu | choices = Just choices }))
                        model

                _ ->
                    model

        _ ->
            model



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


validateFactoryDeployments :
    SubmissionContext
    -> List Plan.Deployment
    -> List PlannedOrder
    -> Result InvariantViolation (List PlannedOrder)
validateFactoryDeployments context deployments prepared =
    let
        reinforcements : List Factory.Reinforcement
        reinforcements =
            List.filterMap context.reinforcement deployments

        reserved : Factory.Reservations
        reserved =
            Factory.reservations
                context.ownPlayer
                context.units
                prepared
                reinforcements

        blockedSquare :
            Plan.Deployment
            -> QueuedUnit
            -> Maybe BlockedDeploymentSquare
        blockedSquare deployment unit =
            let
                blocker : Maybe Factory.ExitBlocker
                blocker =
                    Factory.deploymentExitBlocker
                        context.map
                        context.movementRules
                        reserved.exits
                        unit
                        deployment.destination

                destination : Coordinate
                destination =
                    Plan.finalPosition deployment
            in
            case blocker of
                Just reason ->
                    Just (DeploymentExit deployment.destination reason)

                Nothing ->
                    Factory.destinationReservationAt
                        reserved
                        unit
                        destination
                        |> Maybe.map (DeploymentDestination destination)

        validate : List Plan.Deployment -> Result InvariantViolation (List PlannedOrder)
        validate remaining =
            case remaining of
                [] ->
                    Ok prepared

                deployment :: rest ->
                    case ListUtil.find (\entry -> entry.deployment == deployment) reinforcements of
                        Just entry ->
                            case blockedSquare deployment entry.queued of
                                Just square ->
                                    Err (FactoryDeploymentBlocked entry.queued square)

                                Nothing ->
                                    validate rest

                        Nothing ->
                            Err
                                (FactoryDeploymentUnitNotFound
                                    { unitId = deployment.unitId
                                    , exit = deployment.destination
                                    , destination = Plan.finalPosition deployment
                                    }
                                )
    in
    validate deployments


setDraftOrders : List PlannedOrder -> Drafts -> Drafts
setDraftOrders value model =
    { model | orders = value }


applyUnitOrder :
    List Factory.Reinforcement
    -> Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> UnitOrder.Order
    -> Unit
    -> Model
    -> InvariantCheck InvariantViolation Model
applyUnitOrder reinforcements map units ownPlayer movementRules supplyCrates depots order unit model =
    let
        projected : Factory.Transport
        projected =
            Factory.transport reinforcements units (orders model)

        beginMove : MovePurpose -> InvariantCheck InvariantViolation Model
        beginMove purpose =
            beginMovement
                purpose
                map
                projected
                movementRules
                unit
                model

        canApply : Bool
        canApply =
            isOwnUnit ownPlayer unit
                && not (receivingPassengers units unit model)
                && List.member order
                    (availableOrders projected depots unit model)
                && UnitOrder.canUse map depots unit order
    in
    if canApply then
        case order of
            UnitOrder.IndirectFire ->
                let
                    beginTargeting : Maybe IndirectFirePlanning -> Model
                    beginTargeting maybePlanning =
                        case maybePlanning of
                            Just planning ->
                                setUnitInteraction unit.id (ChoosingIndirectFire planning) model

                            Nothing ->
                                model
                in
                IndirectFirePlanning.start unit
                    |> IC.mapError IndirectFireInvariantViolated
                    |> IC.map beginTargeting

            UnitOrder.Move ->
                beginMove NormalMove

            UnitOrder.AttackMove ->
                beginMove AttackMove

            UnitOrder.Ambush ->
                setUnitInteraction unit.id (ChoosingDirection (DirectionPlanning.ambush unit)) model
                    |> IC.happy

            UnitOrder.StandGround ->
                setUnitInteraction unit.id (ChoosingDirection (DirectionPlanning.standGround unit)) model
                    |> IC.happy

            UnitOrder.HoldPosition ->
                case model of
                    ChoosingFactoryDeployment draft ->
                        planDeployment supplyCrates depots draft Nothing

                    _ ->
                        holdPosition map units movementRules supplyCrates depots unit model

            UnitOrder.Sabotage ->
                saveStationaryOrder map units unit PlannedOrder.Sabotage model

            UnitOrder.DigIn ->
                saveStationaryOrder map units unit PlannedOrder.DigIn model

    else
        IC.happy model


{-| Called only after resolving the selected unit failed. An active order
requires that unit; an absent selection or stale inspection is an expected no-op.
Keep the caller's existing fallback value in either case.
-}
missingSelectedUnit : Maybe Selection -> value -> InvariantCheck InvariantViolation value
missingSelectedUnit selected fallback =
    case selected of
        Just (UnitSelection { id }) ->
            IC.violated (PlanningUnitNotFound id) fallback

        _ ->
            IC.happy fallback


saveIndirectFire :
    Map
    -> List Unit
    -> Coordinate
    -> Model
    -> InvariantCheck InvariantViolation Model
saveIndirectFire map units target model =
    case selectedUnit map units model of
        Just unit ->
            let
                saveOrder : Maybe PlannedOrder -> InvariantCheck InvariantViolation Model
                saveOrder maybeOrder =
                    case maybeOrder of
                        Just planned ->
                            model
                                |> setOrders (planned :: List.filter (\other -> other.unitId /= unit.id) (orders model))
                                |> finishUnitOrder map units

                        Nothing ->
                            IC.happy model
            in
            IndirectFirePlanning.order map unit target
                |> IC.mapError IndirectFireInvariantViolated
                |> IC.andThen saveOrder

        Nothing ->
            missingSelectedUnit (selection model) model


planDeployment :
    List Supply.GroundCrate
    -> List Building
    -> FactoryDraft
    -> Maybe Movement.Option
    -> InvariantCheck InvariantViolation Model
planDeployment freight buildings draft movement =
    case Unit.mapPosition draft.unit of
        Just exit ->
            let
                order : Plan.DeploymentOrder
                order =
                    movement |> Maybe.map (.path >> Plan.Move) |> Maybe.withDefault Plan.Hold

                deployment : Plan.Deployment
                deployment =
                    Plan.Deployment draft.unit.id exit draft.exitCrate draft.preload order
            in
            case draft.preload of
                Just _ ->
                    let
                        truck : UnloadingTruck
                        truck =
                            UnloadingTruck.fromFactory draft.unit deployment movement
                    in
                    UnloadPlanning.startChoice truck draft.orders
                        |> ChoosingPassengers
                        |> IC.happy

                Nothing ->
                    deploymentPickup freight buildings draft.unit deployment draft.orders
                        |> IC.happy

        Nothing ->
            IC.violated (OrderUnitHasNoPosition draft.unit.id) (ChoosingFactoryDeployment draft)


deploymentPickup :
    List Supply.GroundCrate
    -> List Building
    -> Unit
    -> Plan.Deployment
    -> List PlannedOrder
    -> Model
deploymentPickup freight buildings unit deployment drafts =
    let
        destination : Coordinate
        destination =
            Plan.finalPosition deployment

        unloads : List PlannedOrder.CrateUnload
        unloads =
            ListUtil.find (\order -> order.unitId == unit.id) drafts
                |> Maybe.map PlannedOrder.crateUnloads
                |> Maybe.withDefault []

        handledExit : Bool
        handledExit =
            (destination == deployment.destination)
                && (deployment.exitCrate /= Nothing)

        ground : Maybe Supply.GroundCrate
        ground =
            if handledExit || not (List.isEmpty unloads) then
                Nothing

            else
                groundFreightAt freight destination

        offer : LoadingTarget -> Model
        offer target =
            ChoosingDeploymentCargo
                { unit = unit
                , deployment = deployment
                , target = target
                , ground = ground
                , choices = []
                , orders = drafts
                }

        save : () -> Model
        save _ =
            saveUnitDeployment deployment drafts
    in
    case ( unit.kind, loadingTargetAt buildings unit destination ) of
        ( Kind.Truck, Just ((RefineryLoading _) as target) ) ->
            if List.isEmpty unloads then
                offer target

            else
                save ()

        ( Kind.Truck, Just ((DepotLoading depot) as target) ) ->
            if canLoadAtDepot depot unloads unit then
                offer target

            else
                save ()

        _ ->
            save ()


groundFreightAt :
    List Supply.GroundCrate
    -> Coordinate
    -> Maybe Supply.GroundCrate
groundFreightAt freight position =
    ListUtil.find (\crate -> crate.position == position) freight


{-| Only fuel drum drops can share a turn with supply depot loading.
-}
canLoadAtDepot :
    LoadingSource
    -> List PlannedOrder.CrateUnload
    -> Unit
    -> Bool
canLoadAtDepot depot unloads truck =
    let
        stock : List Supply.CargoStock
        stock =
            truck.resources
                |> Maybe.map .supplyCargo
                |> Maybe.withDefault []

        unloadsFuel : PlannedOrder.CrateUnload -> Bool
        unloadsFuel unload =
            stock
                |> List.drop unload.cargoIndex
                |> List.head
                |> Maybe.map .kind
                |> (==) (Just ResourceKind.Fuel)
    in
    List.isEmpty unloads
        || ((depot.kind == ResourceKind.Supply)
                && List.all unloadsFuel unloads
           )


loadingTargetAt :
    List Building
    -> Unit
    -> Coordinate
    -> Maybe LoadingTarget
loadingTargetAt buildings unit position =
    ListUtil.find (\building -> building.position == position) buildings
        |> Maybe.andThen (loadingTarget unit.playerNumber)


{-| A truck can pick up visible ground freight alongside building cargo.
Unloading freight rules out ground pickup, but allows factory loading.
The truck must have a free berth after planned boarding and exits.
A fuel drum drop can free a berth for loading at a supply depot.
-}
offerCrateLoading :
    List Unit
    -> List Supply.GroundCrate
    -> List Building
    -> PlannedOrder
    -> Drafts
    -> Model
offerCrateLoading units supplyCrates depots order drafts =
    let
        destination : Coordinate
        destination =
            PlannedOrder.destination order

        truck : Maybe Unit
        truck =
            ListUtil.find (\unit -> unit.id == order.unitId) units

        hasFreeBerth : Unit -> Bool
        hasFreeBerth unit =
            PlannedTransport.cargoRoom units unit drafts.orders > 0

        hasCargoRoom : Bool
        hasCargoRoom =
            Maybe.map hasFreeBerth truck == Just True

        destinationSource : Maybe LoadingTarget
        destinationSource =
            truck
                |> Maybe.andThen (\unit -> loadingTargetAt depots unit destination)

        offer : PickupSource -> Model
        offer source =
            ChoosingCargo order.unitId
                source
                { drafts = drafts
                , choices = []
                }
    in
    if not hasCargoRoom then
        OrdinaryPlanning drafts

    else
        case PlannedOrder.crateUnloads order of
            [] ->
                let
                    ground : Maybe Supply.GroundCrate
                    ground =
                        groundFreightAt supplyCrates destination
                in
                case destinationSource of
                    Just target ->
                        offer (AtBuilding target ground)

                    Nothing ->
                        case ground of
                            Just freight ->
                                offer (GroundOnly freight)

                            Nothing ->
                                OrdinaryPlanning drafts

            exits ->
                case destinationSource of
                    Just ((FactoryLoading _) as target) ->
                        offer (AtBuilding target Nothing)

                    Just ((DepotLoading depot) as target) ->
                        let
                            fuelForSupplies : Bool
                            fuelForSupplies =
                                Maybe.map (canLoadAtDepot depot exits) truck
                                    == Just True
                        in
                        if fuelForSupplies then
                            offer (AtBuilding target Nothing)

                        else
                            OrdinaryPlanning drafts

                    _ ->
                        OrdinaryPlanning drafts


loadingTarget : PlayerNumber -> Building -> Maybe LoadingTarget
loadingTarget player building =
    let
        ownedAndIntact : Bool
        ownedAndIntact =
            (building.owner == Just player) && not (Building.isDestroyed building)
    in
    case building.kind of
        BuildingKind.Factory ->
            if ownedAndIntact then
                Just (FactoryLoading building.position)

            else
                Nothing

        BuildingKind.Refinery ->
            if ownedAndIntact then
                Maybe.map RefineryLoading building.stock

            else
                Nothing

        _ ->
            Building.loadingSource building |> Maybe.map DepotLoading


offerTruckLoading :
    List Unit
    -> List Supply.GroundCrate
    -> List Building
    -> Unit
    -> Model
    -> InvariantCheck InvariantViolation Model
offerTruckLoading units supplyCrates depots unit model =
    case ( unit.kind, model ) of
        ( Kind.Truck, OrdinaryPlanning drafts ) ->
            case ListUtil.find (\order -> order.unitId == unit.id) drafts.orders of
                Just order ->
                    IC.happy (offerCrateLoading units supplyCrates depots order drafts)

                Nothing ->
                    IC.violated (LoadingOrderNotFound unit.id) model

        _ ->
            IC.happy model


applyUnloadStep : List Unit -> List Supply.GroundCrate -> List Building -> UnloadPlanning.Step -> Model
applyUnloadStep units supplyCrates depots step =
    case step of
        UnloadPlanning.ChoosingExit planning ->
            ChoosingExits planning

        UnloadPlanning.Finished truck otherOrders ->
            finishUnloading units
                supplyCrates
                depots
                truck
                otherOrders
                (Just (Inspecting (UnitInspection (UnloadingTruck.unitId truck))))


finishUnloading : List Unit -> List Supply.GroundCrate -> List Building -> UnloadingTruck -> List PlannedOrder -> Maybe Selection -> Model
finishUnloading units supplyCrates depots truck otherOrders selected =
    let
        order : PlannedOrder
        order =
            UnloadingTruck.toOrder truck
    in
    case UnloadingTruck.deployment truck of
        Nothing ->
            offerCrateLoading units
                supplyCrates
                depots
                order
                { orders = order :: otherOrders
                , selection = selected
                }

        Just pending ->
            let
                -- Keep exits for reservations, cargo room, and infantry orders.
                hasUnloads : Bool
                hasUnloads =
                    not (List.isEmpty (PlannedOrder.unloads order))
                        || not (List.isEmpty (PlannedOrder.crateUnloads order))

                retained : List PlannedOrder
                retained =
                    if hasUnloads then
                        order :: otherOrders

                    else
                        otherOrders
            in
            deploymentPickup
                supplyCrates
                depots
                pending.unit
                pending.deployment
                retained


skipUnloading : Map -> List Unit -> List Supply.GroundCrate -> List Building -> Model -> InvariantCheck InvariantViolation Model
skipUnloading map units supplyCrates depots model =
    case model of
        ChoosingPassengers choice ->
            finishUnloading
                units
                supplyCrates
                depots
                choice.truck
                choice.otherOrders
                Nothing
                |> promptTruckDismountedOrders
                    map
                    units
                    (UnloadingTruck.unitId choice.truck)

        ChoosingExits unloading ->
            finishUnloading
                units
                supplyCrates
                depots
                unloading.truck
                unloading.otherOrders
                (Just (Inspecting (UnitInspection (UnloadingTruck.unitId unloading.truck))))
                |> promptTruckDismountedOrders
                    map
                    units
                    (UnloadingTruck.unitId unloading.truck)

        _ ->
            IC.happy model


startTruckUnload : UnloadingTruck -> Model -> Model
startTruckUnload truck model =
    case model of
        OrdinaryPlanning drafts ->
            ChoosingPassengers (UnloadPlanning.startChoice truck drafts.orders)

        _ ->
            model


{-| Check the passengers' rules as the checklist becomes available. A passenger
with a missing rule cannot be checked, so the checkbox handler would never see it.
-}
openCheckedUnloadChoice :
    List Unit
    -> List Movement.Rule
    -> UnloadingTruck
    -> Model
    -> InvariantCheck InvariantViolation Model
openCheckedUnloadChoice units movementRules truck model =
    case model of
        OrdinaryPlanning _ ->
            let
                truckId : UnitId
                truckId =
                    UnloadingTruck.unitId truck

                missingRule : Unit -> Maybe Movement.InvariantViolation
                missingRule passenger =
                    case Movement.planningRule movementRules passenger of
                        Ok _ ->
                            Nothing

                        Err violation ->
                            Just violation

                next : Model
                next =
                    startTruckUnload truck model
            in
            case
                units
                    |> List.filter (\unit -> Unit.carrierId unit == Just truckId)
                    |> List.filterMap missingRule
                    |> List.head
            of
                Just violation ->
                    IC.violated (MovementInvariantViolated violation) next

                Nothing ->
                    IC.happy next

        _ ->
            IC.happy model


openUnloadPrompt :
    List Unit
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Unit
    -> Movement.Option
    -> Model
    -> InvariantCheck InvariantViolation Model
openUnloadPrompt units movementRules supplyCrates depots truck move model =
    if PlannedTransport.hasCargo units truck then
        model
            |> openCheckedUnloadChoice units
                movementRules
                (UnloadingTruck.moving truck.id move)

    else
        offerTruckLoading units supplyCrates depots truck model


holdPosition :
    Map
    -> List Unit
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Unit
    -> Model
    -> InvariantCheck InvariantViolation Model
holdPosition map units movementRules supplyCrates depots unit model =
    case PlannedOrder.hold units unit of
        Just hold ->
            let
                next : InvariantCheck InvariantViolation Model
                next =
                    setOrders
                        (hold
                            :: List.filter
                                (\plan -> plan.unitId /= unit.id)
                                (orders model)
                        )
                        model
                        |> finishUnitOrder map units
            in
            if PlannedTransport.hasCargo units unit then
                next
                    |> IC.andThen
                        (openCheckedUnloadChoice units
                            movementRules
                            (UnloadingTruck.stationary unit.id (PlannedOrder.destination hold))
                        )

            else
                next |> IC.andThen (offerTruckLoading units supplyCrates depots unit)

        Nothing ->
            IC.violated (OrderUnitHasNoPosition unit.id) model


unloadOptions :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> UnloadPlanning
    -> InvariantCheck InvariantViolation (List Movement.Option)
unloadOptions map units ownPlayer movementRules supplyCrates planning =
    let
        violation : UnloadPlanning.InvariantViolation -> InvariantViolation
        violation error =
            case error of
                UnloadPlanning.PassengerNotFound id ->
                    PlanningUnitNotFound id

                UnloadPlanning.PassengerNotAboard relationship ->
                    PassengerNotAboard relationship

                UnloadPlanning.MovementInvariantViolated movement ->
                    MovementInvariantViolated movement
    in
    UnloadPlanning.options map
        units
        ownPlayer
        movementRules
        supplyCrates
        (PlannedTransport.occupancy units)
        planning
        |> IC.mapError violation


selectedUnit : Map -> List Unit -> Model -> Maybe Unit
selectedUnit map units model =
    case Maybe.map .unit (placedDeployment model) of
        Just unit ->
            Just unit

        Nothing ->
            selectedUnitFromSelection units (selection model)
                |> Maybe.map (PlannedTransport.planningUnit map (orders model))


traceTo :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> Coordinate
    -> Model
    -> Maybe Movement.Option
traceTo map units ownPlayer movementRules position model =
    case ( selectedUnit map units model, movementPlanning model ) of
        ( Just unit, Just planning ) ->
            if isOwnUnit ownPlayer unit then
                MovePlanning.traceTo map units movementRules unit position planning

            else
                Nothing

        _ ->
            Nothing


beginMovement :
    MovePurpose
    -> Map
    -> Factory.Transport
    -> List Movement.Rule
    -> Unit
    -> Model
    -> InvariantCheck InvariantViolation Model
beginMovement purpose map projected movementRules unit model =
    case Unit.physicalPosition projected.units unit of
        Just origin ->
            let
                chooseMove : MovePlanning -> Model
                chooseMove planning =
                    let
                        attackInPlace : Bool
                        attackInPlace =
                            (purpose == AttackMove)
                                && (MovePlanning.options planning == [ planning.preview ])
                    in
                    if attackInPlace then
                        aimAttackMove unit planning.preview model

                    else
                        setUnitInteraction unit.id (ChoosingMove planning) model
            in
            MovePlanning.start purpose map projected movementRules unit origin
                |> IC.mapError MovementInvariantViolated
                |> IC.map (Maybe.map chooseMove >> Maybe.withDefault model)

        Nothing ->
            IC.violated (OrderUnitHasNoPosition unit.id) model


aimAttackMove : Unit -> Movement.Option -> Model -> Model
aimAttackMove unit move model =
    setUnitInteraction unit.id
        (ChoosingDirection (DirectionPlanning.attackMove move unit))
        model


inspectSelectedUnit : Map -> List Unit -> Model -> InvariantCheck InvariantViolation Model
inspectSelectedUnit map units model =
    case selectedUnit map units model of
        Just unit ->
            IC.happy (setSelection (Just (Inspecting (UnitInspection unit.id))) model)

        Nothing ->
            missingSelectedUnit (selection model) model


finishUnitOrder : Map -> List Unit -> Model -> InvariantCheck InvariantViolation Model
finishUnitOrder map units model =
    inspectSelectedUnit map units model
        |> IC.andThen (promptDismountedOrders map units)


restoreOrderMenu :
    Map
    -> List Unit
    -> PlayerNumber
    -> Model
    -> InvariantCheck InvariantViolation Model
restoreOrderMenu map units ownPlayer model =
    case selectedUnit map units model of
        Just unit ->
            IC.happy (setSelection (Just (unitSelection map units ownPlayer unit model)) model)

        Nothing ->
            missingSelectedUnit (selection model) model


receivingPassengers : List Unit -> Unit -> Model -> Bool
receivingPassengers units unit model =
    (unit.kind == Kind.Truck)
        && PlannedTransport.receivingLoad units unit (orders model)


unitSelection : Map -> List Unit -> PlayerNumber -> Unit -> Model -> Selection
unitSelection map units ownPlayer original model =
    let
        unit : Unit
        unit =
            PlannedTransport.planningUnit map (orders model) original

        hasOrder : Bool
        hasOrder =
            List.any (\order -> order.unitId == unit.id) (orders model)

        canChooseOrder : Bool
        canChooseOrder =
            isOwnUnit ownPlayer unit
                && Unit.onMap unit
                && not hasOrder
                && not (receivingPassengers units unit model)
    in
    if canChooseOrder then
        UnitSelection { id = unit.id, interaction = Selection.openOrderMenu }

    else
        Inspecting (UnitInspection unit.id)


selectMovementTile :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> Coordinate
    -> Model
    -> InvariantCheck InvariantViolation Model
selectMovementTile map units ownPlayer movementRules supplyCrates depots position model =
    let
        notOwnUnit : () -> Model
        notOwnUnit _ =
            setSelection (Just (Inspecting (TileInspection position))) model
    in
    case ( selectedUnit map units model, movementPlanning model ) of
        ( Just unit, Just planning ) ->
            if isOwnUnit ownPlayer unit then
                let
                    destinationOption : Movement.Option -> Maybe Movement.Option
                    destinationOption preview =
                        if MovePlanning.canStop planning preview.destination then
                            Just preview

                        else
                            Nothing
                in
                case
                    traceTo map units ownPlayer movementRules position model
                        |> Maybe.andThen destinationOption
                of
                    Just move ->
                        let
                            saveOrders :
                                List PlannedOrder
                                -> InvariantCheck InvariantViolation Model
                            saveOrders drafts =
                                case model of
                                    ChoosingFactoryDeployment draft ->
                                        saveDeploymentMove
                                            supplyCrates
                                            depots
                                            draft
                                            drafts

                                    _ ->
                                        setOrders drafts model
                                            |> finishUnitOrder map units
                                            |> IC.andThen
                                                (openUnloadPrompt units
                                                    movementRules
                                                    supplyCrates
                                                    depots
                                                    unit
                                                    move
                                                )
                        in
                        if MovePlanning.purpose planning == AttackMove then
                            IC.happy (aimAttackMove unit move model)

                        else
                            PlannedTransport.moveOrders
                                units
                                unit
                                move
                                (orders model)
                                |> IC.mapError TransportInvariantViolated
                                |> IC.andThen saveOrders

                    Nothing ->
                        IC.happy (setMoveDestinationFeedback DestinationUnavailable model)

            else
                IC.happy (notOwnUnit ())

        ( Just _, Nothing ) ->
            IC.happy (notOwnUnit ())

        ( Nothing, _ ) ->
            missingSelectedUnit (selection model) (notOwnUnit ())


{-| Keep the boarding partner's order with the battlefield orders.
Only the reinforcement's move belongs in the factory plan.
-}
saveDeploymentMove :
    List Supply.GroundCrate
    -> List Building
    -> FactoryDraft
    -> List PlannedOrder
    -> InvariantCheck InvariantViolation Model
saveDeploymentMove freight buildings draft drafts =
    let
        deploying : PlannedOrder -> Bool
        deploying order =
            order.unitId == draft.unit.id
    in
    case List.partition deploying drafts of
        ( [ { action } ], others ) ->
            case action of
                PlannedOrder.Move { move } ->
                    planDeployment freight
                        buildings
                        { draft | orders = others }
                        (Just move)

                _ ->
                    IC.happy (ChoosingFactoryDeployment draft)

        _ ->
            -- A failed transport check retained the original orders.
            IC.happy (ChoosingFactoryDeployment draft)


saveDeploymentAttack :
    FactoryDraft
    -> PlannedOrder
    -> InvariantCheck InvariantViolation Model
saveDeploymentAttack draft order =
    case ( Unit.mapPosition draft.unit, order.action ) of
        ( Just square, PlannedOrder.AttackMove attack ) ->
            let
                deploymentOrder : Plan.DeploymentOrder
                deploymentOrder =
                    Plan.AttackMove attack.move.path attack.direction
            in
            saveUnitDeployment
                (Plan.Deployment order.unitId square Nothing Nothing deploymentOrder)
                draft.orders
                |> IC.happy

        ( Nothing, _ ) ->
            IC.violated (OrderUnitHasNoPosition draft.unit.id) (ChoosingFactoryDeployment draft)

        _ ->
            IC.happy (ChoosingFactoryDeployment draft)


saveUnitDeployment :
    Plan.Deployment
    -> List PlannedOrder
    -> Model
saveUnitDeployment deployment retained =
    FactoryDeploymentOrdered (UnitDeployment deployment) retained


setUnitInteraction : UnitId -> UnitInteraction -> Model -> Model
setUnitInteraction id interaction model =
    case model of
        ChoosingFactoryDeployment draft ->
            ChoosingFactoryDeployment { draft | stage = OrderingDeployment interaction }

        _ ->
            model
                |> setSelection (Just (UnitSelection { id = id, interaction = interaction }))


setMoveDestinationFeedback : DestinationFeedback -> Model -> Model
setMoveDestinationFeedback feedback model =
    case selection model of
        Just (UnitSelection selected) ->
            case selected.interaction of
                ChoosingMove planning ->
                    model
                        |> setUnitInteraction selected.id
                            (ChoosingMove
                                (MovePlanning.setDestinationFeedback feedback planning)
                            )

                _ ->
                    model

        _ ->
            model


hasDialog : Model -> Bool
hasDialog model =
    case model of
        ChoosingCargo _ _ _ ->
            True

        ChoosingExitCrate _ _ _ ->
            True

        ChoosingDeploymentCargo _ ->
            True

        ChoosingDismountedInfantry _ _ ->
            True

        _ ->
            orderGuideOpen model || submissionWarningOpen model || unloadChoice model /= Nothing


saveStationaryOrder :
    Map
    -> List Unit
    -> Unit
    -> (Coordinate -> PlannedOrder.Action)
    -> Model
    -> InvariantCheck InvariantViolation Model
saveStationaryOrder map units unit action model =
    case Unit.mapPosition unit of
        Just position ->
            let
                planned : PlannedOrder
                planned =
                    { unitId = unit.id, action = action position }

                otherOrders : List PlannedOrder
                otherOrders =
                    List.filter (\other -> other.unitId /= unit.id) (orders model)
            in
            model
                |> setOrders (planned :: otherOrders)
                |> finishUnitOrder map units

        Nothing ->
            IC.violated (OrderUnitHasNoPosition unit.id) model
