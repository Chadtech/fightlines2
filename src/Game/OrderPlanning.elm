module Game.OrderPlanning exposing
    ( DismountOrderProgress
    , Drafts
    , InvariantViolation(..)
    , Model(..)
    , applyOrder
    , canRevokeOrder
    , canSelectUnloadCargo
    , cancelInteraction
    , chooseUnloadSquare
    , choosingDirection
    , choosingIndirectFire
    , clearTargetPreview
    , confirmDepotLoading
    , confirmGroundPickup
    , confirmPassengers
    , confirmPath
    , confirmUnloadPassengers
    , destinationFeedback
    , dismissDialog
    , dismountOrderProgress
    , dismountedInfantryChoices
    , extendPath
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
    , orderGuideOpen
    , orderMenuUnit
    , orderMenuUnitId
    , orders
    , pathPreview
    , previewDirection
    , previewTile
    , promptDismountedOrders
    , restoreOrderMenu
    , revokeSelectedOrder
    , saveDirection
    , saveUnloadDestination
    , selectDismountedInfantry
    , selectNextUnorderedUnit
    , selectTile
    , selectUnit
    , selectedUnitFromSelection
    , selection
    , setOrders
    , setSelection
    , showSubmissionWarning
    , skipUnloading
    , startStationaryUnload
    , startUnload
    , submissionDrafts
    , submissionOrders
    , submissionWarningOpen
    , toggleAvailableUnloadCargo
    , toggleUnloadCargo
    , toggleUnloadPassenger
    , unloadChoice
    , unloadPlanning
    )

import Api.Enum.Direction exposing (Direction)
import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind
import Api.Enum.UnitKind as Kind
import Game.Building as Building
    exposing
        ( Building
        , LoadingSource
        )
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.DestinationFeedback exposing (DestinationFeedback(..))
import Game.DirectionPlanning as DirectionPlanning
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
    | ChoosingCrates UnitId LoadingSource Drafts
    | ChoosingGroundFreight UnitId Supply.GroundCrate Drafts
    | ChoosingPassengers UnloadChoice
    | ChoosingExits UnloadPlanning
    | ChoosingDismountedInfantry UnitId (List PlannedOrder)


type alias Drafts =
    { orders : List PlannedOrder
    , selection : Maybe Selection
    }


type alias DismountOrderProgress =
    { current : Int
    , total : Int
    }


type InvariantViolation
    = PlanningUnitNotFound UnitId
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

        ChoosingCrates _ _ drafts ->
            drafts.orders

        ChoosingGroundFreight _ _ drafts ->
            drafts.orders

        ChoosingPassengers choice ->
            UnloadingTruck.toOrder choice.truck :: choice.otherOrders

        ChoosingExits unloading ->
            UnloadingTruck.toOrder unloading.truck :: unloading.otherOrders

        ChoosingDismountedInfantry _ drafts ->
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

        ChoosingCrates id _ _ ->
            Just (Inspecting (UnitInspection id))

        ChoosingGroundFreight id _ _ ->
            Just (Inspecting (UnitInspection id))

        ChoosingPassengers choice ->
            Just (Inspecting (UnitInspection (UnloadingTruck.unitId choice.truck)))

        ChoosingExits unloading ->
            Just (Inspecting (UnitInspection (UnloadCargo.inspectionUnit unloading.truck unloading.cargo)))

        ChoosingDismountedInfantry truckId _ ->
            Just (Inspecting (UnitInspection truckId))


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

        ChoosingCrates id _ _ ->
            IC.happy (unloadingTruck id)

        ChoosingGroundFreight id _ _ ->
            IC.happy (unloadingTruck id)

        OrdinaryPlanning _ ->
            case selectedUnitFromSelection units (selection model) of
                Just unit ->
                    pendingPassengers unit

                Nothing ->
                    missingSelectedUnit (selection model) Nothing

        ConfirmingSubmission _ ->
            IC.happy Nothing


{-| Unfinished unloading cannot become a submission. The lifecycle consumes
these drafts only after planning is ready or its warning has been confirmed.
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
        OrdinaryPlanning drafts ->
            case drafts.selection of
                Just (UnitSelection selected) ->
                    case selected.interaction of
                        OrderMenu (ReadingGuide focused) ->
                            setSelection
                                (Just
                                    (UnitSelection
                                        (selected
                                            |> Selection.setInteraction (OrderMenu (ChoosingOrder focused))
                                        )
                                    )
                                )
                                model

                        _ ->
                            model

                _ ->
                    model

        ConfirmingSubmission drafts ->
            OrdinaryPlanning drafts

        ChoosingCrates _ _ drafts ->
            OrdinaryPlanning drafts

        ChoosingGroundFreight _ _ drafts ->
            OrdinaryPlanning drafts

        ChoosingPassengers _ ->
            setSelection (selection model) model

        _ ->
            model


confirmDepotLoading :
    UnitId
    -> Int
    -> Model
    -> InvariantCheck InvariantViolation Model
confirmDepotLoading id count model =
    case model of
        ChoosingCrates truckId _ drafts ->
            if id /= truckId then
                IC.happy model

            else if count == 0 then
                IC.happy
                    (OrdinaryPlanning
                        { drafts | selection = Just (Inspecting (UnitInspection id)) }
                    )

            else
                case ListUtil.find (\order -> order.unitId == id) drafts.orders of
                    Just order ->
                        let
                            handling : PlannedOrder.SupplyHandling
                            handling =
                                case PlannedOrder.crateUnloads order of
                                    [] ->
                                        PlannedOrder.LoadingCrates count

                                    exits ->
                                        PlannedOrder.LoadingCratesAfterFuelUnload count exits

                            loading : PlannedOrder
                            loading =
                                { unitId = id
                                , action =
                                    PlannedOrder.SupplyTransfer
                                        { route = PlannedOrder.path order
                                        , destination = PlannedOrder.destination order
                                        , passengers = PlannedOrder.unloads order
                                        , handling = handling
                                        }
                                }
                        in
                        IC.happy
                            (OrdinaryPlanning
                                { orders =
                                    loading
                                        :: List.filter (\other -> other.unitId /= id) drafts.orders
                                , selection = Just (Inspecting (UnitInspection id))
                                }
                            )

                    Nothing ->
                        IC.violated (LoadingOrderNotFound id) model

        _ ->
            IC.happy model


confirmGroundPickup : Model -> InvariantCheck InvariantViolation Model
confirmGroundPickup model =
    case model of
        ChoosingGroundFreight id freight drafts ->
            case ListUtil.find (\order -> order.unitId == id) drafts.orders of
                Just order ->
                    let
                        pickup : PlannedOrder
                        pickup =
                            { unitId = id
                            , action =
                                PlannedOrder.SupplyTransfer
                                    { route = PlannedOrder.path order
                                    , destination = PlannedOrder.destination order
                                    , passengers = PlannedOrder.unloads order
                                    , handling = PlannedOrder.PickingUpGroundFreight freight.stock.kind
                                    }
                            }
                    in
                    OrdinaryPlanning
                        (drafts
                            |> setDraftOrders
                                (pickup
                                    :: List.filter
                                        (\other -> other.unitId /= id)
                                        drafts.orders
                                )
                        )
                        |> IC.happy

                Nothing ->
                    IC.violated (LoadingOrderNotFound id) model

        _ ->
            IC.happy model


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

                ChoosingCrates id depot drafts ->
                    ChoosingCrates
                        id
                        depot
                        (drafts
                            |> setDraftOrders (PlannedTransport.withoutStalePassengerHolds map units drafts.orders)
                        )

                ChoosingGroundFreight id freight drafts ->
                    ChoosingGroundFreight
                        id
                        freight
                        (drafts
                            |> setDraftOrders (PlannedTransport.withoutStalePassengerHolds map units drafts.orders)
                        )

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
    setUnitInteraction id (OrderMenu (ChoosingOrder Nothing))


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


applyOrder :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> UnitOrder.Order
    -> Model
    -> InvariantCheck InvariantViolation Model
applyOrder map units ownPlayer movementRules supplyCrates depots order model =
    case ( selection model, hasDialog model ) of
        ( Just (UnitSelection { interaction }), False ) ->
            case interaction of
                OrderMenu _ ->
                    case selectedUnit map units model of
                        Just unit ->
                            applyUnitOrder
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
    case model of
        OrdinaryPlanning drafts ->
            case drafts.selection of
                Just (UnitSelection { interaction }) ->
                    case interaction of
                        OrderMenu (ReadingGuide _) ->
                            True

                        _ ->
                            False

                _ ->
                    False

        _ ->
            False


openOrderGuide : Map -> List Unit -> PlayerNumber -> Model -> Model
openOrderGuide map units ownPlayer model =
    case ( model, orderMenuUnit map units model ) of
        ( OrdinaryPlanning drafts, Just unit ) ->
            case drafts.selection of
                Just (UnitSelection selected) ->
                    case selected.interaction of
                        OrderMenu (ChoosingOrder focused) ->
                            if isOwnUnit ownPlayer unit then
                                setSelection
                                    (Just
                                        (UnitSelection
                                            (selected
                                                |> Selection.setInteraction (OrderMenu (ReadingGuide focused))
                                            )
                                        )
                                    )
                                    model

                            else
                                model

                        _ ->
                            model

                _ ->
                    model

        _ ->
            model


orderMenuUnit : Map -> List Unit -> Model -> Maybe Unit
orderMenuUnit map units model =
    orderMenuUnitId model
        |> Maybe.andThen (\_ -> selectedUnit map units model)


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
                OrderMenu _ ->
                    model
                        |> setUnitInteraction selected.id
                            (OrderMenu (ChoosingOrder (Just order)))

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
                let
                    saveOrders : List PlannedOrder -> Model
                    saveOrders retained =
                        setOrders retained model
                in
                OrderDependencies.revoke units [ unit.id ] (orders model)
                    |> IC.mapError OrderDependenciesInvariantViolated
                    |> IC.map saveOrders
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
                choosingTransportDestination : Bool
                choosingTransportDestination =
                    ((pathPreview model /= Nothing) || (unloadPlanning model /= Nothing))
                        && (Maybe.map .id (selectedUnit map units model) /= Just id)

                choosingOccupiedDestination : Bool
                choosingOccupiedDestination =
                    choosingIndirectFire model || choosingTransportDestination

                nextSelection : Selection
                nextSelection =
                    unitSelection map units ownPlayer unit model

                reopeningOrders : Bool
                reopeningOrders =
                    (selection model == Just (Inspecting (UnitInspection id)))
                        && (nextSelection /= Inspecting (UnitInspection id))
            in
            if choosingOccupiedDestination then
                Unit.mapPosition unit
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

            else if (Maybe.map .id (selectedUnit map units model) == Just id) && not reopeningOrders then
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
    if choosingIndirectFire model then
        saveIndirectFire map units position model

    else
        selectTransportTile map units ownPlayer movementRules supplyCrates depots position model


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
                |> Maybe.map .options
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
    Map
    -> List Unit
    -> PlayerNumber
    -> List PlannedOrder
    -> InvariantCheck InvariantViolation (List PlannedOrder)
submissionOrders map units ownPlayer drafts =
    let
        missing : Unit -> Bool
        missing unit =
            isOwnUnit ownPlayer unit
                && not (List.any (\order -> order.unitId == unit.id) drafts)

        addHold :
            Unit
            -> List PlannedOrder
            -> InvariantCheck InvariantViolation (List PlannedOrder)
        addHold unit collected =
            case PlannedOrder.hold units (PlannedTransport.planningUnit map drafts unit) of
                Just hold ->
                    IC.happy (hold :: collected)

                Nothing ->
                    IC.violated (OrderUnitHasNoPosition unit.id) collected

        collectHold :
            Unit
            -> InvariantCheck InvariantViolation (List PlannedOrder)
            -> InvariantCheck InvariantViolation (List PlannedOrder)
        collectHold unit =
            IC.andThen (addHold unit)

        holds : InvariantCheck InvariantViolation (List PlannedOrder)
        holds =
            units
                |> List.filter missing
                |> List.foldl collectHold (IC.happy [])
    in
    IC.map (List.reverse >> (++) drafts) holds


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
    case selection model of
        Just (UnitSelection selected) ->
            case selected.interaction of
                OrderMenu (ChoosingOrder focused) ->
                    focused

                OrderMenu (ReadingGuide focused) ->
                    focused

                ChoosingIndirectFire _ ->
                    Nothing

                ChoosingMove _ ->
                    Nothing

                ChoosingDirection _ ->
                    Nothing

        _ ->
            Nothing



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setDraftOrders : List PlannedOrder -> Drafts -> Drafts
setDraftOrders value model =
    { model | orders = value }


applyUnitOrder :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Building
    -> UnitOrder.Order
    -> Unit
    -> Model
    -> InvariantCheck InvariantViolation Model
applyUnitOrder map units ownPlayer movementRules supplyCrates depots order unit model =
    let
        canApply : Bool
        canApply =
            isOwnUnit ownPlayer unit
                && not (PlannedTransport.receivingLoad units unit (orders model))
                && List.member order (UnitOrder.available depots unit)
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
                beginMovement NormalMove map units movementRules unit model

            UnitOrder.AttackMove ->
                beginMovement AttackMove map units movementRules unit model

            UnitOrder.Ambush ->
                setUnitInteraction unit.id (ChoosingDirection (DirectionPlanning.ambush unit)) model
                    |> IC.happy

            UnitOrder.StandGround ->
                setUnitInteraction unit.id (ChoosingDirection (DirectionPlanning.standGround unit)) model
                    |> IC.happy

            UnitOrder.HoldPosition ->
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


{-| A saved truck order offers the ground load or depot at its own destination.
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
        atDestination : Building -> Bool
        atDestination depot =
            depot.position == PlannedOrder.destination order

        truck : Maybe Unit
        truck =
            ListUtil.find (\unit -> unit.id == order.unitId) units

        hasFreeBerth : Unit -> Bool
        hasFreeBerth unit =
            PlannedTransport.cargoRoom units unit drafts.orders > 0

        hasCargoRoom : Bool
        hasCargoRoom =
            Maybe.map hasFreeBerth truck == Just True

        stock : List Supply.CargoStock
        stock =
            truck
                |> Maybe.andThen .resources
                |> Maybe.map .supplyCargo
                |> Maybe.withDefault []

        unloadsFuel : PlannedOrder.CrateUnload -> Bool
        unloadsFuel unload =
            stock
                |> List.drop unload.cargoIndex
                |> List.head
                |> Maybe.map .kind
                |> (==) (Just ResourceKind.Fuel)

        destinationDepot : Maybe LoadingSource
        destinationDepot =
            ListUtil.find atDestination depots
                |> Maybe.andThen Building.loadingSource

        atGroundDestination : Supply.GroundCrate -> Bool
        atGroundDestination freight =
            freight.position == PlannedOrder.destination order

        offerGroundOrDepot : Maybe LoadingSource -> Model
        offerGroundOrDepot depot =
            case ListUtil.find atGroundDestination supplyCrates of
                Just freight ->
                    ChoosingGroundFreight order.unitId freight drafts

                Nothing ->
                    case depot of
                        Just source ->
                            ChoosingCrates order.unitId source drafts

                        Nothing ->
                            OrdinaryPlanning drafts
    in
    if not hasCargoRoom then
        OrdinaryPlanning drafts

    else
        case order.action of
            PlannedOrder.SupplyTransfer { handling } ->
                case ( handling, destinationDepot ) of
                    ( PlannedOrder.UnloadingCrates exits, Just source ) ->
                        if (source.kind == ResourceKind.Supply) && List.all unloadsFuel exits then
                            ChoosingCrates order.unitId source drafts

                        else
                            OrdinaryPlanning drafts

                    _ ->
                        OrdinaryPlanning drafts

            _ ->
                offerGroundOrDepot destinationDepot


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
    offerCrateLoading units
        supplyCrates
        depots
        order
        { orders = order :: otherOrders
        , selection = selected
        }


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
    -> List Unit
    -> List Movement.Rule
    -> Unit
    -> Model
    -> InvariantCheck InvariantViolation Model
beginMovement purpose map units movementRules unit model =
    case Unit.physicalPosition units unit of
        Just origin ->
            let
                chooseMove : MovePlanning -> Model
                chooseMove planning =
                    setUnitInteraction unit.id (ChoosingMove planning) model
            in
            MovePlanning.start purpose map units movementRules (orders model) unit origin
                |> IC.mapError MovementInvariantViolated
                |> IC.map chooseMove

        Nothing ->
            IC.violated (OrderUnitHasNoPosition unit.id) model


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
                && not (PlannedTransport.receivingLoad units unit (orders model))
                && not hasOrder
    in
    if canChooseOrder then
        UnitSelection { id = unit.id, interaction = OrderMenu (ChoosingOrder Nothing) }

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
    case selectedUnit map units model of
        Just unit ->
            if isOwnUnit ownPlayer unit && pathPreview model /= Nothing then
                let
                    destinationOption : Movement.Option -> Maybe Movement.Option
                    destinationOption preview =
                        if MovePlanning.canStop (movePurpose model) units unit (orders model) preview then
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
                            offerReceiverLoading : Model -> InvariantCheck InvariantViolation Model
                            offerReceiverLoading state =
                                let
                                    offerToReceiver : Maybe Unit -> InvariantCheck InvariantViolation Model
                                    offerToReceiver receiver =
                                        case receiver of
                                            Just target ->
                                                offerTruckLoading units supplyCrates depots target state

                                            Nothing ->
                                                IC.happy state
                                in
                                PlannedTransport.moveReceiver units unit move (orders model)
                                    |> IC.mapError TransportInvariantViolated
                                    |> IC.andThen offerToReceiver

                            saveOrders : List PlannedOrder -> Model
                            saveOrders drafts =
                                setOrders drafts model
                        in
                        if movePurpose model == AttackMove then
                            setUnitInteraction unit.id
                                (ChoosingDirection (DirectionPlanning.attackMove move unit))
                                model
                                |> IC.happy

                        else
                            PlannedTransport.moveOrders units unit move (orders model)
                                |> IC.mapError TransportInvariantViolated
                                |> IC.map saveOrders
                                |> IC.andThen (finishUnitOrder map units)
                                |> IC.andThen
                                    (openUnloadPrompt units
                                        movementRules
                                        supplyCrates
                                        depots
                                        unit
                                        move
                                    )
                                |> IC.andThen offerReceiverLoading

                    Nothing ->
                        IC.happy (setMoveDestinationFeedback DestinationUnavailable model)

            else
                IC.happy (notOwnUnit ())

        Nothing ->
            missingSelectedUnit (selection model) (notOwnUnit ())


setUnitInteraction : UnitId -> UnitInteraction -> Model -> Model
setUnitInteraction id interaction model =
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
        ChoosingCrates _ _ _ ->
            True

        ChoosingGroundFreight _ _ _ ->
            True

        ChoosingDismountedInfantry _ _ ->
            True

        _ ->
            orderGuideOpen model || submissionWarningOpen model || unloadChoice model /= Nothing


movePurpose : Model -> MovePurpose
movePurpose model =
    movementPlanning model
        |> Maybe.map .purpose
        |> Maybe.withDefault NormalMove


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
