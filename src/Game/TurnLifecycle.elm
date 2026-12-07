module Game.TurnLifecycle exposing
    ( AcceptedPlan
    , Phase(..)
    , PlaybackCamera
    , SavedDeployment
    , Submission
    , WaitingState
    , acknowledgeLoss
    , applyPlanningEdit
    , beginPlanning
    , canPoll
    , combatEnterHeld
    , continueCombat
    , discardFactoryDraft
    , draftFactoryPlan
    , finishSubmission
    , mapFactoryPlan
    , mapPlanning
    , observeSubmission
    , orders
    , planning
    , planningLocked
    , playback
    , selection
    , setCombatEnterHeld
    , setCombatMapView
    , setFactoryPlan
    , setOrders
    , setPlaybackCamera
    , setSelection
    , startReplay
    , startSubmission
    , startTurn
    , tick
    , tickUntilLoss
    , toLabel
    )

import Game.Coordinate exposing (Coordinate)
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Inspection as Inspection exposing (Inspection(..))
import Game.OrderDependencies as OrderDependencies
import Game.OrderPlanning as OrderPlanning
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.PlaybackPresentation as PlaybackPresentation
import Game.Selection as Selection exposing (Selection(..))
import Game.TurnPlayback as TurnPlayback
import Game.Unit exposing (Unit)
import Game.UnitId as UnitId exposing (UnitId)


type Phase
    = Planning PlanningState
    | Submitting Submission
    | WaitingForOpponent WaitingState
    | Playing PlaybackState


type alias PlanningState =
    { unitPlanning : OrderPlanning.Model
    , factoryPlan : Plan
    }


type alias SavedDeployment =
    { factory : Coordinate
    , unitId : UnitId
    }


type alias PlaybackState =
    { animation : TurnPlayback.Playback
    , inspection : Maybe Inspection
    , afterPlayback : AfterPlayback
    , camera : Maybe PlaybackCamera
    , combatEnterHeld : Bool
    }


type alias PlaybackCamera =
    PlaybackPresentation.PlaybackCamera


type AfterPlayback
    = StartPlanning PlanningState
    | WaitForOpponent AcceptedPlan


type alias Submission =
    { turnNumber : Int
    , orders : List PlannedOrder
    , factoryPlan : Plan
    , inspection : Maybe Inspection
    }


type alias AcceptedPlan =
    { orders : List PlannedOrder
    , factoryPlan : Plan
    }


type alias WaitingState =
    { acceptedPlan : AcceptedPlan
    , inspection : Maybe Inspection
    }


beginPlanning : OrderPlanning.Model -> Phase
beginPlanning unitPlanning =
    Planning { initialPlanning | unitPlanning = unitPlanning }


initialPlanning : PlanningState
initialPlanning =
    { unitPlanning = OrderPlanning.init, factoryPlan = Plan.empty }


setPlaybackAnimation : TurnPlayback.Playback -> PlaybackState -> PlaybackState
setPlaybackAnimation animation model =
    let
        sameEncounter : Bool
        sameEncounter =
            Maybe.map .encounter (TurnPlayback.panels model.animation)
                == Maybe.map .encounter (TurnPlayback.panels animation)
    in
    { model
        | animation = animation
        , combatEnterHeld = model.combatEnterHeld && sameEncounter
    }


setPlaybackCamera : Maybe PlaybackCamera -> PlaybackState -> PlaybackState
setPlaybackCamera camera model =
    { model | camera = camera }


toLabel : Phase -> String
toLabel phase =
    case phase of
        Playing _ ->
            "playing turn…"

        Submitting _ ->
            "submitting…"

        WaitingForOpponent _ ->
            "turn submitted"

        Planning _ ->
            "submit turn"


orders : Phase -> List PlannedOrder
orders phase =
    case phase of
        Planning state ->
            OrderPlanning.orders state.unitPlanning

        Submitting submission ->
            submission.orders

        WaitingForOpponent submitted ->
            submitted.acceptedPlan.orders

        Playing _ ->
            []


draftFactoryPlan : Phase -> Plan
draftFactoryPlan phase =
    case phase of
        Planning state ->
            state.factoryPlan

        Submitting submission ->
            submission.factoryPlan

        _ ->
            Plan.empty


setFactoryPlan : Plan -> Phase -> Phase
setFactoryPlan plan phase =
    mapFactoryPlan (always plan) phase


mapFactoryPlan : (Plan -> Plan) -> Phase -> Phase
mapFactoryPlan edit phase =
    case phase of
        Planning state ->
            Planning { state | factoryPlan = edit state.factoryPlan }

        _ ->
            phase


discardFactoryDraft : Phase -> Phase
discardFactoryDraft phase =
    case phase of
        Submitting submission ->
            Submitting { submission | factoryPlan = Plan.empty }

        Playing playbackState ->
            case playbackState.afterPlayback of
                StartPlanning state ->
                    Playing
                        { playbackState
                            | afterPlayback = StartPlanning { state | factoryPlan = Plan.empty }
                        }

                _ ->
                    phase

        _ ->
            setFactoryPlan Plan.empty phase


planningLocked : Phase -> Bool
planningLocked phase =
    case phase of
        Planning _ ->
            False

        Submitting _ ->
            True

        WaitingForOpponent _ ->
            True

        Playing _ ->
            True


{-| Apply a planning transition only while planning remains editable.
-}
mapPlanning : (OrderPlanning.Model -> OrderPlanning.Model) -> Phase -> Phase
mapPlanning transition phase =
    case phase of
        Planning state ->
            Planning
                { state
                    | unitPlanning =
                        state.unitPlanning
                            |> transition
                            |> OrderPlanning.reservePlanDestinations state.factoryPlan
                }

        _ ->
            phase


{-| A planning edit commits a finished deployment and reconciles any ordinary
orders it depended on before returning control to the page.
-}
applyPlanningEdit :
    List Unit
    -> PlanningState
    -> OrderPlanning.Model
    -> { phase : Phase, savedDeployment : Maybe SavedDeployment }
applyPlanningEdit units state updated =
    let
        retained : Plan
        retained =
            OrderDependencies.revokeDependentDeployments
                units
                { before = OrderPlanning.orders state.unitPlanning
                , after = OrderPlanning.orders updated
                }
                state.factoryPlan
    in
    case OrderPlanning.completedFactoryDeployment updated of
        Just { factory, deployment } ->
            { phase =
                Planning
                    { unitPlanning = OrderPlanning.setSelection Nothing updated
                    , factoryPlan = Plan.addDeployment deployment retained
                    }
            , savedDeployment = Just { factory = factory, unitId = deployment.unitId }
            }

        Nothing ->
            { phase =
                Planning
                    { unitPlanning = OrderPlanning.reservePlanDestinations retained updated
                    , factoryPlan = retained
                    }
            , savedDeployment = Nothing
            }


planning : Phase -> Maybe OrderPlanning.Model
planning phase =
    case phase of
        Planning state ->
            Just state.unitPlanning

        _ ->
            Nothing


setOrders : List PlannedOrder -> Phase -> Phase
setOrders drafts =
    mapPlanning (OrderPlanning.setOrders drafts)


{-| Each phase owns exactly one selection. Locked phases store only inspection;
editable interactions can be stored only in OrderPlanning.
-}
selection : Phase -> Maybe Selection
selection phase =
    case phase of
        Planning state ->
            OrderPlanning.selection state.unitPlanning

        Submitting submission ->
            Maybe.map Inspecting submission.inspection

        WaitingForOpponent waiting ->
            Maybe.map Inspecting waiting.inspection

        Playing playing ->
            Maybe.map Inspecting playing.inspection


setSelection : Maybe Selection -> Phase -> Phase
setSelection selected phase =
    case phase of
        Planning _ ->
            mapPlanning (OrderPlanning.setSelection selected) phase

        _ ->
            case selected of
                Nothing ->
                    setInspection Nothing phase

                Just (Inspecting inspection) ->
                    setInspection (Just inspection) phase

                _ ->
                    phase


setInspection : Maybe Inspection -> Phase -> Phase
setInspection inspection phase =
    case phase of
        Planning _ ->
            mapPlanning
                (OrderPlanning.setSelection
                    (Maybe.map Inspecting inspection)
                )
                phase

        Submitting submission ->
            Submitting { submission | inspection = inspection }

        WaitingForOpponent waiting ->
            WaitingForOpponent { waiting | inspection = inspection }

        Playing playing ->
            Playing { playing | inspection = inspection }


startSubmission : Int -> Phase -> Phase
startSubmission turnNumber phase =
    case phase of
        Planning state ->
            case OrderPlanning.submissionDrafts state.unitPlanning of
                Just drafts ->
                    Submitting
                        { turnNumber = turnNumber
                        , orders = drafts.orders
                        , factoryPlan = state.factoryPlan
                        , inspection = Maybe.map Selection.toInspection drafts.selection
                        }

                Nothing ->
                    phase

        _ ->
            phase


{-| Return drafts after the matching request finishes. A poll may already have
confirmed submission or advanced the turn; neither state may be unlocked here.
-}
finishSubmission : Int -> Phase -> Phase
finishSubmission turnNumber phase =
    case phase of
        Submitting submission ->
            if submission.turnNumber == turnNumber then
                beginPlanning
                    (OrderPlanning.setOrders submission.orders OrderPlanning.init)
                    |> setFactoryPlan submission.factoryPlan
                    |> setInspection submission.inspection

            else
                phase

        _ ->
            phase


observeSubmission : Maybe AcceptedPlan -> Phase -> Phase
observeSubmission accepted phase =
    case accepted of
        Just plan ->
            case phase of
                Planning state ->
                    let
                        inspection : Maybe Inspection
                        inspection =
                            case OrderPlanning.factoryDraft state.unitPlanning of
                                Just _ ->
                                    Nothing

                                Nothing ->
                                    Maybe.map Selection.toInspection (selection phase)
                    in
                    WaitingForOpponent { acceptedPlan = plan, inspection = inspection }

                Submitting submission ->
                    WaitingForOpponent { acceptedPlan = plan, inspection = submission.inspection }

                WaitingForOpponent _ ->
                    phase

                Playing playing ->
                    Playing { playing | afterPlayback = WaitForOpponent plan }

        Nothing ->
            phase


playback : Phase -> Maybe TurnPlayback.Playback
playback phase =
    case phase of
        Playing playing ->
            Just playing.animation

        _ ->
            Nothing


combatEnterHeld : Phase -> Bool
combatEnterHeld phase =
    case phase of
        Playing playing ->
            playing.combatEnterHeld

        _ ->
            False


setCombatEnterHeld : Bool -> Phase -> Phase
setCombatEnterHeld held phase =
    case phase of
        Playing playing ->
            Playing { playing | combatEnterHeld = held && (TurnPlayback.panels playing.animation /= Nothing) }

        _ ->
            phase


continueCombat : Phase -> Maybe { phase : Phase, frame : TurnPlayback.Frame }
continueCombat phase =
    case phase of
        Playing playing ->
            let
                continued :
                    { animation : TurnPlayback.Playback
                    , frame : TurnPlayback.Frame
                    }
                    -> { phase : Phase, frame : TurnPlayback.Frame }
                continued next =
                    { phase =
                        Playing
                            (playing
                                |> setPlaybackAnimation next.animation
                            )
                    , frame = next.frame
                    }
            in
            TurnPlayback.continueCombat playing.animation |> Maybe.map continued

        _ ->
            Nothing


acknowledgeLoss : UnitId -> Phase -> Phase
acknowledgeLoss unitId phase =
    case phase of
        Playing playing ->
            Playing
                (playing
                    |> setPlaybackAnimation (TurnPlayback.acknowledgeLoss unitId playing.animation)
                )

        _ ->
            phase


setCombatMapView : TurnPlayback.MapView -> Phase -> Phase
setCombatMapView mapView phase =
    case phase of
        Playing playing ->
            Playing
                (playing
                    |> setPlaybackAnimation (TurnPlayback.setMapView mapView playing.animation)
                )

        _ ->
            phase


canPoll : Phase -> Bool
canPoll phase =
    case phase of
        Planning _ ->
            True

        WaitingForOpponent _ ->
            True

        Submitting _ ->
            False

        Playing _ ->
            False


startTurn : Maybe AcceptedPlan -> List TurnPlayback.Frame -> Phase
startTurn accepted frames =
    let
        ready : Phase
        ready =
            observeSubmission accepted (Planning initialPlanning)

        afterPlayback : AfterPlayback
        afterPlayback =
            case accepted of
                Just plan ->
                    WaitForOpponent plan

                Nothing ->
                    StartPlanning initialPlanning
    in
    case TurnPlayback.start frames of
        Just animation ->
            Playing
                { animation = animation
                , inspection = Nothing
                , afterPlayback = afterPlayback
                , camera = Nothing
                , combatEnterHeld = False
                }

        Nothing ->
            ready


startReplay : List TurnPlayback.Frame -> Phase -> Maybe Phase
startReplay frames phase =
    case ( phase, startTurn Nothing frames ) of
        ( Planning state, Playing playbackState ) ->
            Just
                (Playing
                    { playbackState
                        | afterPlayback =
                            StartPlanning
                                { state | unitPlanning = OrderPlanning.setSelection Nothing state.unitPlanning }
                    }
                )

        _ ->
            Nothing


tick : Float -> Phase -> Maybe { phase : Phase, frame : TurnPlayback.Frame }
tick =
    tickWith TurnPlayback.tick


tickUntilLoss : Float -> Phase -> Maybe { phase : Phase, frame : TurnPlayback.Frame }
tickUntilLoss =
    tickWith TurnPlayback.tickUntilLoss


tickWith : (Float -> TurnPlayback.Playback -> ( Maybe TurnPlayback.Playback, TurnPlayback.Frame )) -> Float -> Phase -> Maybe { phase : Phase, frame : TurnPlayback.Frame }
tickWith advance delta phase =
    case phase of
        Playing playing ->
            let
                ( remaining, frame ) =
                    advance delta playing.animation

                ready : Phase
                ready =
                    case playing.afterPlayback of
                        StartPlanning state ->
                            Planning state |> setInspection playing.inspection

                        WaitForOpponent plan ->
                            WaitingForOpponent
                                { acceptedPlan = plan, inspection = playing.inspection }

                next : Phase
                next =
                    case remaining of
                        Just animation ->
                            Playing
                                (playing
                                    |> setPlaybackAnimation animation
                                )

                        Nothing ->
                            ready
            in
            Just { phase = next, frame = frame }

        _ ->
            Nothing
