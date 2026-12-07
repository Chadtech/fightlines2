module Game.CurrentTurn exposing
    ( Model
    , Msg(..)
    , Observation
    , PlanningEdit
    , RequestError(..)
    , acknowledgeIntroduction
    , canReplay
    , dismissError
    , init
    , introductionPending
    , mapPhase
    , mapPlanning
    , pollFailed
    , pollSucceeded
    , replay
    , setError
    , setPhase
    , setRefreshing
    , setSelection
    , startSubmission
    , submissionFailed
    , submissionSucceeded
    , subscriptions
    )

import Game.OrderPlanning as OrderPlanning
import Game.Outcome as GameOutcome exposing (GameOutcome)
import Game.PlaybackPresentation as PlaybackPresentation
import Game.Selection exposing (Selection)
import Game.Turn as Turn
import Game.TurnLifecycle as TurnLifecycle exposing (Phase)
import Game.TurnPlayback as TurnPlayback
import Game.Unit exposing (Unit)
import InvariantCheck as IC exposing (InvariantCheck)
import Time



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Model =
    { number : Int
    , outcome : Maybe GameOutcome
    , opponentSubmitted : Bool
    , resolution : Maybe Turn.Resolution
    , phase : Phase
    , refreshing : Bool
    , error : Maybe RequestError
    , introduction : Introduction
    }


type alias PlanningEdit =
    { currentTurn : Model
    , savedDeployment : Maybe TurnLifecycle.SavedDeployment
    }


type RequestError
    = SubmissionError String
    | PollError String
    | DismissedPollError
    | ResignationError String


type Introduction
    = AwaitingIntroduction (List TurnPlayback.Frame)
    | IntroductionAcknowledged


type Msg
    = PollTimerElapsed
    | GotPlaybackPresentationMsg PlaybackPresentation.Msg


type alias Observation =
    { turn : Turn.Snapshot
    , playbackFrames : List TurnPlayback.Frame
    , acceptedPlan : Maybe TurnLifecycle.AcceptedPlan
    }



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Observation -> Model
init observation =
    let
        turn : Turn.Snapshot
        turn =
            observation.turn
    in
    { number = turn.number
    , outcome = turn.outcome
    , opponentSubmitted = turn.opponentSubmitted
    , resolution = turn.resolution
    , phase = TurnLifecycle.startTurn observation.acceptedPlan []
    , refreshing = False
    , error = Nothing
    , introduction = AwaitingIntroduction observation.playbackFrames
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


introductionPending : Model -> Bool
introductionPending model =
    case model.introduction of
        AwaitingIntroduction _ ->
            not (TurnLifecycle.planningLocked model.phase)

        IntroductionAcknowledged ->
            False


acknowledgeIntroduction : Model -> Model
acknowledgeIntroduction model =
    model
        |> setIntroduction IntroductionAcknowledged


{-| Replay is available only before acknowledging the new turn's introduction.
Retain the viewer-projected frames until then, including during replay itself.
-}
canReplay : Model -> Bool
canReplay model =
    case model.introduction of
        AwaitingIntroduction (_ :: _ :: _) ->
            (model.outcome == Nothing) && introductionPending model

        _ ->
            False


replay : Model -> Maybe { currentTurn : Model, frame : TurnPlayback.Frame }
replay model =
    if canReplay model then
        case model.introduction of
            AwaitingIntroduction ((first :: _) as frames) ->
                let
                    replayFrom : Phase -> { currentTurn : Model, frame : TurnPlayback.Frame }
                    replayFrom phase =
                        { currentTurn = setPhase phase model
                        , frame = first
                        }
                in
                TurnLifecycle.startReplay frames model.phase
                    |> Maybe.map replayFrom

            _ ->
                Nothing

    else
        Nothing


{-| Apply a checked transition only while the turn permits planning edits.
The caller supplies the planning rules and diagnostic type.
-}
mapPlanning :
    List Unit
    -> (OrderPlanning.Model -> InvariantCheck error OrderPlanning.Model)
    -> Model
    -> InvariantCheck error PlanningEdit
mapPlanning units transition model =
    case ( model.outcome, model.phase ) of
        ( Nothing, TurnLifecycle.Planning state ) ->
            let
                withPlanning : OrderPlanning.Model -> PlanningEdit
                withPlanning unitPlanning =
                    let
                        edit : { phase : Phase, savedDeployment : Maybe TurnLifecycle.SavedDeployment }
                        edit =
                            TurnLifecycle.applyPlanningEdit units state unitPlanning
                    in
                    { currentTurn = setPhase edit.phase model
                    , savedDeployment = edit.savedDeployment
                    }
            in
            transition state.unitPlanning
                |> IC.map withPlanning

        _ ->
            IC.happy { currentTurn = model, savedDeployment = Nothing }


setSelection : Maybe Selection -> Model -> Model
setSelection selected model =
    model
        |> mapPhase (TurnLifecycle.setSelection selected)


startSubmission :
    Model
    -> Maybe { currentTurn : Model, submission : TurnLifecycle.Submission }
startSubmission model =
    let
        phase : Phase
        phase =
            TurnLifecycle.startSubmission model.number model.phase
    in
    case ( model.outcome, model.phase, phase ) of
        ( Nothing, TurnLifecycle.Planning _, TurnLifecycle.Submitting submission ) ->
            Just
                { currentTurn =
                    model
                        |> setPhase phase
                        |> setError Nothing
                , submission = submission
                }

        _ ->
            Nothing


submissionSucceeded : Int -> Observation -> Model -> Model
submissionSucceeded originatingTurn observation model =
    if originatingTurn /= model.number then
        model

    else
        receive observation
            (model
                |> mapPhase (TurnLifecycle.finishSubmission originatingTurn)
                |> setError Nothing
            )


submissionFailed : Int -> String -> Model -> Model
submissionFailed originatingTurn error model =
    case model.phase of
        TurnLifecycle.Submitting _ ->
            if originatingTurn == model.number then
                model
                    |> mapPhase
                        (TurnLifecycle.finishSubmission originatingTurn)
                    |> setError (Just (SubmissionError error))

            else
                model

        _ ->
            model


pollSucceeded : Observation -> Model -> Model
pollSucceeded observation model =
    let
        recovered : Model
        recovered =
            case model.error of
                Just (PollError _) ->
                    model |> setError Nothing

                Just DismissedPollError ->
                    model |> setError Nothing

                Just (SubmissionError _) ->
                    if observation.turn.submitted && (observation.turn.number >= model.number) then
                        model |> setError Nothing

                    else
                        model

                _ ->
                    model

        preservePlayback : Bool
        preservePlayback =
            (TurnLifecycle.playback model.phase /= Nothing) && not (GameOutcome.interruptsPlayback observation.turn.outcome)
    in
    if preservePlayback then
        recovered
            |> mapPhase
                (if observation.turn.number == model.number then
                    TurnLifecycle.observeSubmission observation.acceptedPlan

                 else
                    identity
                )
            |> setRefreshing False

    else
        receive observation
            (recovered
                |> setRefreshing False
            )


pollFailed : String -> Model -> Model
pollFailed error model =
    case model.error of
        Just (SubmissionError _) ->
            model
                |> setRefreshing False

        Just (ResignationError _) ->
            model
                |> setRefreshing False

        Just DismissedPollError ->
            model
                |> setRefreshing False

        _ ->
            model
                |> setRefreshing False
                |> setError (Just (PollError error))


{-| Dismissing a connection error stays quiet until polling recovers.
-}
dismissError : Model -> Model
dismissError model =
    case model.error of
        Just (PollError _) ->
            model |> setError (Just DismissedPollError)

        Just DismissedPollError ->
            model

        _ ->
            model |> setError Nothing



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setIntroduction : Introduction -> Model -> Model
setIntroduction introduction model =
    { model | introduction = introduction }


setPhase : Phase -> Model -> Model
setPhase phase model =
    { model | phase = phase }


mapPhase : (Phase -> Phase) -> Model -> Model
mapPhase change model =
    setPhase (change model.phase) model


setError : Maybe RequestError -> Model -> Model
setError error model =
    { model | error = error }


setRefreshing : Bool -> Model -> Model
setRefreshing refreshing model =
    { model | refreshing = refreshing }


setNumber : Int -> Model -> Model
setNumber number model =
    { model | number = number }


setOutcome : Maybe GameOutcome -> Model -> Model
setOutcome outcome model =
    { model | outcome = outcome }


setOpponentSubmitted : Bool -> Model -> Model
setOpponentSubmitted opponentSubmitted model =
    { model | opponentSubmitted = opponentSubmitted }


setResolution : Maybe Turn.Resolution -> Model -> Model
setResolution resolution model =
    { model | resolution = resolution }


receive : Observation -> Model -> Model
receive observation model =
    if model.outcome /= Nothing then
        model

    else if GameOutcome.interruptsPlayback observation.turn.outcome then
        model
            |> setNumber observation.turn.number
            |> setOutcome observation.turn.outcome
            |> setOpponentSubmitted observation.turn.opponentSubmitted
            |> setResolution Nothing
            |> setPhase (TurnLifecycle.beginPlanning OrderPlanning.init)
            |> setError Nothing
            |> setIntroduction (AwaitingIntroduction [])

    else if observation.turn.number < model.number then
        model

    else if observation.turn.number == model.number then
        let
            choosingExits : Bool
            choosingExits =
                TurnLifecycle.planning model.phase
                    |> Maybe.andThen OrderPlanning.unloadPlanning
                    |> (/=) Nothing

            phase : Phase
            phase =
                TurnLifecycle.observeSubmission observation.acceptedPlan model.phase

            reconciledPhase : Phase
            reconciledPhase =
                if (observation.acceptedPlan /= Nothing) && choosingExits then
                    TurnLifecycle.setSelection Nothing phase

                else
                    phase
        in
        model
            |> setOutcome observation.turn.outcome
            |> setOpponentSubmitted (model.opponentSubmitted || observation.turn.opponentSubmitted)
            |> setResolution observation.turn.resolution
            |> setPhase reconciledPhase

    else
        model
            |> setNumber observation.turn.number
            |> setOutcome observation.turn.outcome
            |> setOpponentSubmitted observation.turn.opponentSubmitted
            |> setResolution observation.turn.resolution
            |> setPhase
                (TurnLifecycle.startTurn observation.acceptedPlan observation.playbackFrames)
            |> setError Nothing
            |> setIntroduction (AwaitingIntroduction observation.playbackFrames)



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


subscriptions : Bool -> Model -> Sub Msg
subscriptions cameraReady model =
    Sub.batch
        [ Time.every 500 (\_ -> PollTimerElapsed)
        , PlaybackPresentation.subscriptions
            cameraReady
            (TurnLifecycle.playback model.phase)
            |> Sub.map GotPlaybackPresentationMsg
        ]
