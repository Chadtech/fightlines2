module Fightlines.Page.GamePage exposing
    ( Flags
    , Model
    , Msg
    , dialog
    , init
    , keyCommands
    , load
    , setBuildings
    , setShared
    , setUnits
    , stopPlaybackAudio
    , subscriptions
    , superUpdate
    , track
    , view
    )

import Analytics
import Api.Enum.Direction as DirectionEnum exposing (Direction)
import Api.Enum.InactivityRenewalReason as RenewalReason exposing (InactivityRenewalReason)
import Api.Enum.PlayerNumber as PlayerNumberEnum exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind
import Api.Enum.TurnEventKind as TurnEventKind
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.Mutation
import Api.Object
import Api.Object.GameEntry as GameEntryApi
import Api.Object.GameSnapshot as SnapshotApi
import Api.Object.Scenario as Scenario
import Api.Query
import Api.Scalar
    exposing
        ( MapId
        )
import ApiRequest
import AppVersion
import Audio
import Browser.Dom
import Browser.Events
import Css exposing (Style)
import Deployment
import Effect as E
    exposing
        ( Eff
        )
import Error exposing (Error)
import Features
import Fightlines.Feedback as Feedback
import Fightlines.GameChat as GameChat
import Fightlines.GameOrigin as GameOrigin
    exposing
        ( GameOrigin
        )
import Fightlines.Route as Route
import Fightlines.View.About as About
import Fightlines.View.FactoryDialog as FactoryDialog
import Fightlines.View.Feedback as FeedbackView
import Fightlines.View.GameMenu as GameMenu
import Fightlines.View.MobileBattlefield as MobileBattlefield
import Fightlines.View.OrderGuide as OrderGuide
import Fightlines.View.OrderMenu as OrderMenu
import Fightlines.View.Settings as Settings
import Fightlines.View.TurnIntroduction as TurnIntroduction
import Fightlines.View.UnloadPassenger as UnloadPassenger
import Fightlines.View.WelcomeBriefing as WelcomeBriefing
import Game.AcceptedUnitOrder as AcceptedUnitOrder
import Game.AnimationFrame as AnimationFrame
import Game.ArmyStyle exposing (ArmyStyle)
import Game.Assets as Assets
import Game.BattlefieldNavigation as BattlefieldNavigation
import Game.BattlefieldSnapshot as BattlefieldSnapshot
import Game.Building as Building
    exposing
        ( Building
        , LoadingSource
        )
import Game.Camera as Camera
import Game.Chat as Chat
import Game.CombatRules as CombatRules
import Game.CombatTheaterCalibrations as CombatTheaterCalibrations
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.CurrentTurn as CurrentTurn
import Game.DestinationFeedback exposing (DestinationFeedback(..))
import Game.Direction as Direction
import Game.DirectionPlanning as DirectionPlanning
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory as Factory
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.Price as Price
import Game.Factory.QueuedUnit as QueuedUnit exposing (QueuedUnit)
import Game.Finances as Finances exposing (Finances)
import Game.Inactivity as Inactivity exposing (Inactivity)
import Game.IndirectFirePlanning as IndirectFirePlanning
import Game.Inspection as Inspection exposing (Inspection(..))
import Game.Map as Map exposing (Map)
import Game.Matchup as Matchup
    exposing
        ( Matchup
        )
import Game.MovePlanning as MovePlanning
import Game.Movement as Movement
import Game.OrderPlanning as OrderPlanning
import Game.Outcome as GameOutcome exposing (GameOutcome)
import Game.PlannedOrder as PlannedOrder
    exposing
        ( PlannedOrder
        , UnloadOrder
        )
import Game.PlannedTransport as PlannedTransport exposing (DismountedInfantry)
import Game.PlaybackPresentation as PlaybackPresentation
import Game.PlayerNumber as PlayerNumber
import Game.Purse exposing (Purse)
import Game.Selection
    exposing
        ( Selection(..)
        , UnitInteraction(..)
        )
import Game.Supply as Supply
import Game.Turn as Turn
import Game.TurnLifecycle as TurnLifecycle exposing (Phase)
import Game.TurnPlayback as TurnPlayback
import Game.Unit as Unit exposing (Unit)
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitOrder as UnitOrder
import Game.UnitStats exposing (UnitStats)
import Game.UnloadCargo as UnloadCargo exposing (UnloadCargo)
import Game.UnloadPlanning
    exposing
        ( UnloadChoice
        , UnloadPlanning
        )
import Game.UnloadingTruck as UnloadingTruck exposing (UnloadingTruck)
import Game.View.Battlefield as Battlefield
    exposing
        ( UnloadRoute
        )
import Game.View.BattlefieldInspection as BattlefieldInspection
import Game.View.BattlefieldWorkspace as BattlefieldWorkspace
import Game.View.Cargo as Cargo
import Game.View.Chat as ChatView
import Game.View.CombatTheater as CombatTheater
import Game.View.InspectionHelp as InspectionHelp
import Game.View.LoadingNotice as LoadingNotice
import Game.View.RotationChoices as RotationChoices
import Game.View.TurnControls as TurnControls
import Game.View.UnitDeath as UnitDeath
import Game.View.UnitSprite as UnitSprite
import Game.View.UnitStatus as UnitStatus
import Graphql.Http
import Graphql.OptionalArgument as OptionalArgument
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Html.Styled as H
    exposing
        ( Html
        )
import Html.Styled.Attributes as A
import Html.Styled.Lazy as Lazy
import InvariantCheck as IC exposing (InvariantCheck)
import Json.Decode as Decode
import Json.Encode as Encode
import KeyCmd exposing (KeyCmd)
import LobbyId
    exposing
        ( LobbyId
        )
import Point exposing (Point)
import Ports.Js.To as ToJs
import Preference
import Random
import ScreenSize exposing (ScreenSize)
import Shared
import Style as S
import Svg.Styled as Svg
import Svg.Styled.Attributes as SA
import Time
import Util.Html.Event as HtmlEvent
import Util.List as ListUtil
import Util.Maybe as MaybeUtil
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.Checkbox as Checkbox
import View.Dialog as Dialog exposing (Dialog)
import View.Layout as Layout exposing (Layout)
import View.RequestError as RequestError



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| The mobile rail occludes touch destinations while the full surface
still determines board scale and playback framing.
-}
type alias BattlefieldViewport =
    { origin : Point
    , camera : Camera.Viewport
    , mobileRailInset : Float
    }


type alias PlaybackAudio =
    { movement : List Audio.MovingUnit
    , ambience : List Audio.AmbientScene
    , infantryFire : List Audio.FiringInfantry
    }


type alias PlaybackAudioInputs =
    { animation : Maybe TurnPlayback.Playback
    , map : Map
    , movementPaused : Bool
    , skipLossDialogs : Bool
    }


type alias Model =
    { session : GameSession
    , currentTurn : CurrentTurn.Model
    , feedback : Feedback.Draft
    , chat : Chat.Model
    , shared : Shared.Model
    , origin : GameOrigin
    , welcomeBriefingPending : Bool
    , skipTurnIntroduction : Bool
    , skipUnplannedUnitsWarning : Bool
    , skipUnitLossDialogs : Bool
    , automaticallyCloseCombatTheater : Bool
    , name : String
    , mapType : MapId
    , matchup : Matchup
    , finances : Finances
    , factory : Factory.Snapshot
    , map : Map
    , units : List Unit
    , buildings : List Building
    , supplyCrates : List Supply.GroundCrate
    , supplyRules : Supply.Rules
    , visibleTiles : List Coordinate
    , movementRules : List Movement.Rule
    , navigation : BattlefieldNavigation.Model
    , battlefieldViewport : Maybe BattlefieldViewport
    , frame : AnimationFrame.Frame
    , menu : Menu
    , inspectionHelp : Maybe InspectionHelp.Help
    , unitStats : List UnitStats
    , mobileTab : MobileBattlefield.Tab
    , planningReports : PlanningReports
    }


type alias PlanningReports =
    { seen : List OrderPlanning.InvariantViolation
    , pending : List PlanningReport
    , nextSendAt : Maybe Time.Posix
    }


type alias PlanningReport =
    { turnNumber : Int
    , violation : OrderPlanning.InvariantViolation
    }


type alias WorkspaceLayout =
    { inspectorOpen : Bool
    , activity : TurnControls.Activity
    , outcome : Maybe GameOutcome
    , playing : Bool
    }


type alias Snapshot =
    { inactivity : Inactivity
    , finances : Finances
    , factory : Factory.Observation
    , battlefield : BattlefieldSnapshot.Snapshot
    , supplyRules : Supply.Rules
    , turn : Turn.Snapshot
    , playbackFrames : List TurnPlayback.Frame
    , acceptedUnitOrders : Maybe (List PlannedOrder)
    }


type ResignationDestination
    = RemainInGame
    | GoHome


type alias PollStatus =
    { inactivity : Inactivity
    , number : Int
    , outcome : Maybe GameOutcome
    , submitted : Bool
    , opponentSubmitted : Bool
    }


type Menu
    = MenuClosed
    | MainMenu
    | MobileOrdersHelp
    | ConfirmingResignation ResignationDestination
    | FeedbackMenu
    | AboutMenu
    | SettingsMenu Settings.Tab
    | FactoryOpen Coordinate (Maybe FactoryDialog.Focus)


{-| The cached battlefield can outlive its server session. Only the available
session carries the inactivity timer and pending resignation.
-}
type GameSession
    = SessionAvailable AvailableSession
    | SessionUnavailable


type alias AvailableSession =
    { inactivity : Inactivity.Model
    , inactivityWakeAt : Maybe Time.Posix
    , resigning : Maybe ResignationDestination
    }


type alias RotationSelection =
    { unitId : UnitId
    , position : Coordinate
    , direction : Direction
    }


type ThumbnailUse
    = UnloadPortrait
    | SubmissionPortrait


type alias RequestErrorDetails =
    { title : String
    , message : String
    , guidance : String
    , retryEnabled : Bool
    }


type Msg
    = StillHereClicked
    | InactivityWakeElapsed Time.Posix
    | InactivityWakeTimeReceived Time.Posix Time.Posix
    | InactivityRenewalResponseReceived Inactivity.Report (ApiRequest.Response PollStatus)
    | WindowResized ScreenSize
    | GotWindowSizeMeasurement ScreenSize
    | BattlefieldSizeReceived (Result Browser.Dom.Error Browser.Dom.Element)
    | FeedbackMsg FeedbackView.Msg
    | FeedbackResponseReceived Feedback.RequestId (ApiRequest.Response Bool)
    | PlanningErrorReportTick Time.Posix
    | PlanningErrorReportReceived (ApiRequest.Response Bool)
    | ChatMsg GameChat.Msg
    | CombatEnterPressed
    | InspectorSizeReceived { battlefield : Browser.Dom.Element, mobile : Bool } (Result Browser.Dom.Error Browser.Dom.Element)
    | ControlsSizeReceived { battlefield : Browser.Dom.Element, inspector : Browser.Dom.Element } (Result Browser.Dom.Error Browser.Dom.Element)
    | CameraReturnFinished
    | BattlefieldMsg Battlefield.Msg
    | BattlefieldNavigationMsg BattlefieldNavigation.Msg
    | RouteEdgeFrameElapsed Float
    | OrderMenuMsg OrderMenu.Msg
    | GameMenuMsg GameMenu.Msg
    | SettingsMsg Settings.Msg
    | RotationNoticeCanceled
    | FocusCompleted (Result Browser.Dom.Error ())
    | PreviousOrderPressed
    | NextOrderPressed
    | OrderFocusCompleted (Result Browser.Dom.Error ())
    | PanLeftKeyPressed
    | PanRightKeyPressed
    | PanUpKeyPressed
    | PanDownKeyPressed
    | ZoomInKeyPressed
    | ZoomOutKeyPressed
    | AnimationTimerElapsed Time.Posix
    | TurnIntroductionMsg TurnIntroduction.Msg
    | UnitDeathMsg UnitDeath.Msg
    | LossDialogOpened String
    | CombatTheaterMsg CombatTheater.Msg
    | DirectionKeyPressed Direction
    | PathDirectionKeyPressed Direction
    | PathEnterPressed
    | NextUnorderedUnitKeyPressed
    | ClearMoveClicked
    | CancelOrderClicked
    | CargoUnitClicked UnitId
    | LoadCratesClicked UnitId Int
    | GroundFreightPickupClicked
    | UnloadCrateToggled Int Bool
    | UnloadUnitToggled UnitId Bool
    | UnloadChoicesConfirmed
    | UnloadSkipped
    | DismountedInfantryClicked UnitId
    | HoldRemainingInfantryClicked
    | CancelTruckOrderClicked
    | InspectClicked
    | InspectorCloseClicked
    | MobileTabClicked MobileBattlefield.Tab
    | MobileTabNavigationPressed MobileBattlefield.Tab
    | InspectionHelpClicked InspectionHelp.Help
    | InspectionHelpFocusReturned (Result Browser.Dom.Error ())
    | InspectedFactoryClicked Coordinate
    | FactoryMsg FactoryDialog.Msg
    | EscapePressed
    | WelcomeBriefingDismissed
    | DialogDismissed
    | SubmissionCancelled
    | SubmissionConfirmed
    | SubmitKeyPressed
    | SkipUnplannedUnitsWarningChanged Bool
    | TurnControlsMsg TurnControls.Msg
    | RequestRetryClicked
    | RequestErrorDismissed
    | SubmitResponseReceived Int (ApiRequest.Response Snapshot)
    | CurrentTurnMsg CurrentTurn.Msg
    | ResignResponseReceived (ApiRequest.Response Snapshot)
    | PollStatusResponseReceived Int (ApiRequest.Response PollStatus)
    | PollResponseReceived (ApiRequest.Response Snapshot)


type alias Flags =
    { snapshot : Snapshot
    , messages : List Chat.Message
    , matchup : Matchup
    }



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Shared.Model -> GameOrigin -> Flags -> ( Model, Eff Msg )
init shared origin flags =
    let
        ( automaticallyCloseCombatTheater, maybeError ) =
            PlaybackPresentation.loadPreference
                PlaybackPresentation.AutomaticallyCloseCombat
                shared.localStorage

        ( welcomeBriefingDismissed, welcomePreferenceError ) =
            Preference.load
                { key = welcomeBriefingPreferenceKey
                , decoder = Decode.bool
                , defaultValue = False
                }
                shared.localStorage

        ( skipTurnIntroduction, introductionPreferenceError ) =
            Preference.load
                { key = turnIntroductionPreferenceKey
                , decoder = Decode.bool
                , defaultValue = False
                }
                shared.localStorage

        ( skipUnplannedUnitsWarning, submissionPreferenceError ) =
            Preference.load
                { key = unplannedUnitsWarningPreferenceKey
                , decoder = Decode.bool
                , defaultValue = False
                }
                shared.localStorage

        ( skipLossDialogs, lossPreferenceError ) =
            PlaybackPresentation.loadPreference
                PlaybackPresentation.SkipLossDialogs
                shared.localStorage

        model : Model
        model =
            { session =
                SessionAvailable
                    { inactivity = Inactivity.init shared.now flags.snapshot.inactivity
                    , inactivityWakeAt = Nothing
                    , resigning = Nothing
                    }
            , currentTurn = CurrentTurn.init (turnObservation flags.snapshot)
            , chat = Chat.initGame flags.messages
            , shared =
                shared
                    |> Shared.maybeAddError maybeError
                    |> Shared.maybeAddError lossPreferenceError
                    |> Shared.maybeAddError welcomePreferenceError
                    |> Shared.maybeAddError introductionPreferenceError
                    |> Shared.maybeAddError submissionPreferenceError
            , origin = origin
            , welcomeBriefingPending = not welcomeBriefingDismissed && (flags.snapshot.turn.outcome == Nothing)
            , skipTurnIntroduction = skipTurnIntroduction
            , skipUnplannedUnitsWarning = skipUnplannedUnitsWarning
            , skipUnitLossDialogs = skipLossDialogs
            , automaticallyCloseCombatTheater = automaticallyCloseCombatTheater
            , name = flags.snapshot.battlefield.name
            , mapType = flags.snapshot.battlefield.mapType
            , matchup = flags.matchup
            , finances = flags.snapshot.finances
            , factory = flags.snapshot.factory.stock
            , map = flags.snapshot.battlefield.map
            , units = flags.snapshot.battlefield.units
            , buildings = flags.snapshot.battlefield.depots
            , supplyCrates = flags.snapshot.battlefield.supplyCrates
            , supplyRules = flags.snapshot.supplyRules
            , visibleTiles = flags.snapshot.battlefield.visibleTiles
            , movementRules = List.map .movement flags.snapshot.battlefield.unitStats
            , unitStats = flags.snapshot.battlefield.unitStats
            , navigation =
                BattlefieldNavigation.init
                    |> BattlefieldNavigation.setMaxZoom
                        (maxBattlefieldZoom
                            (Shared.isMobileView shared)
                            flags.snapshot.battlefield.map
                        )
            , battlefieldViewport = Nothing
            , frame = AnimationFrame.first
            , feedback = Feedback.init
            , menu = MenuClosed
            , inspectionHelp = Nothing
            , mobileTab = MobileBattlefield.Orders
            , planningReports = { seen = [], pending = [], nextSendAt = Nothing }
            }

        eff : Eff Msg
        eff =
            if hasDialog model then
                E.none

            else
                chatExpiration model
    in
    ( model
    , E.batch
        [ eff
        , measureWorkspace
        , E.readScreenSize GotWindowSizeMeasurement
        , E.toJs (ToJs.PreloadImages (Assets.imagePaths model.map.theme))
        ]
    )
        |> E.andThen (scheduleInactivity shared.now 0)


load : LobbyId -> Graphql.Http.Request (Maybe Flags)
load id =
    let
        matchupSelection : SelectionSet Matchup Api.Object.GameSnapshot
        matchupSelection =
            BattlefieldSnapshot.playersSelection
                |> SS.mapOrFail Matchup.fromPlayers

        entrySelection : SelectionSet Flags Api.Object.GameEntry
        entrySelection =
            SS.succeed Flags
                |> SS.with (GameEntryApi.snapshot snapshotSelection)
                |> SS.with (GameEntryApi.messages Chat.selection)
                |> SS.with (GameEntryApi.snapshot matchupSelection)
    in
    Api.Query.gameEntry { id = LobbyId.toString id } entrySelection
        |> ApiRequest.queryRequest



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


isMobileView : Model -> Bool
isMobileView model =
    Shared.isMobileView model.shared


{-| Match the tile size at maximum zoom on the 17-tile-wide Supply Point map.
-}
maxBattlefieldZoom : Bool -> Map -> Float
maxBattlefieldZoom mobile map =
    let
        supplyPointMaxZoom : Float
        supplyPointMaxZoom =
            if mobile then
                6

            else
                3
    in
    max 1 (supplyPointMaxZoom * toFloat map.width / 17)


setShared : Shared.Model -> Model -> Model
setShared shared model =
    { model | shared = shared }


mapShared : (Shared.Model -> Shared.Model) -> Model -> Model
mapShared change model =
    setShared (change model.shared) model


limitPlaybackZoom : Float -> Phase -> Phase
limitPlaybackZoom maxZoom phase =
    case phase of
        TurnLifecycle.Playing playing ->
            playing
                |> TurnLifecycle.setPlaybackCamera
                    (Maybe.map (PlaybackPresentation.limitZoom maxZoom) playing.camera)
                |> TurnLifecycle.Playing

        _ ->
            phase


setChat : Chat.Model -> Model -> Model
setChat chat model =
    { model | chat = chat }


mapChat : (Chat.Model -> Chat.Model) -> Model -> Model
mapChat change model =
    setChat (change model.chat) model


setFeedback : Feedback.Draft -> Model -> Model
setFeedback feedback model =
    { model | feedback = feedback }


mapFeedback : (Feedback.Draft -> Feedback.Draft) -> Model -> Model
mapFeedback change model =
    setFeedback (change model.feedback) model


setCurrentTurn : CurrentTurn.Model -> Model -> Model
setCurrentTurn currentTurn model =
    { model | currentTurn = currentTurn }


mapCurrentTurn :
    (CurrentTurn.Model -> CurrentTurn.Model)
    -> Model
    -> Model
mapCurrentTurn change model =
    setCurrentTurn (change model.currentTurn) model


setCombatEnterHeld : Bool -> Model -> Model
setCombatEnterHeld held model =
    model
        |> mapCurrentTurn
            (CurrentTurn.mapPhase
                (TurnLifecycle.setCombatEnterHeld held)
            )


canContinueCombatWithEnter : Model -> Bool
canContinueCombatWithEnter model =
    TurnLifecycle.combatEnterHeld model.currentTurn.phase && not (hasDialog model)


setMenu : Menu -> Model -> Model
setMenu menu model =
    { model | menu = menu }


setMap : Map -> Model -> Model
setMap map model =
    { model | map = map }


setBuildings : List Building -> Model -> Model
setBuildings buildings model =
    { model | buildings = buildings }


setSupplyCrates : List Supply.GroundCrate -> Model -> Model
setSupplyCrates supplyCrates model =
    { model | supplyCrates = supplyCrates }


setUnits : List Unit -> Model -> Model
setUnits units model =
    { model | units = units }
        |> resetMobileTab (selectedUnitId model)


setVisibleTiles : List Coordinate -> Model -> Model
setVisibleTiles visibleTiles model =
    { model | visibleTiles = visibleTiles }


setNavigation : BattlefieldNavigation.Model -> Model -> Model
setNavigation navigation model =
    { model | navigation = navigation }


mapNavigation :
    (BattlefieldNavigation.Model -> BattlefieldNavigation.Model)
    -> Model
    -> Model
mapNavigation change model =
    setNavigation (change model.navigation) model


availableSession : Model -> Maybe AvailableSession
availableSession model =
    case model.session of
        SessionAvailable session ->
            Just session

        SessionUnavailable ->
            Nothing


sessionIsAvailable : Model -> Bool
sessionIsAvailable model =
    availableSession model /= Nothing


setAvailableSession : AvailableSession -> Model -> Model
setAvailableSession session model =
    { model | session = SessionAvailable session }


mapAvailableSession :
    (AvailableSession -> AvailableSession)
    -> Model
    -> Model
mapAvailableSession change model =
    case model.session of
        SessionAvailable session ->
            setAvailableSession (change session) model

        SessionUnavailable ->
            model


pendingResignation : Model -> Maybe ResignationDestination
pendingResignation =
    availableSession >> Maybe.andThen .resigning


setResigning : Maybe ResignationDestination -> Model -> Model
setResigning resigning =
    mapAvailableSession (\session -> { session | resigning = resigning })


inactivityWakeAt : Model -> Maybe Time.Posix
inactivityWakeAt =
    availableSession >> Maybe.andThen .inactivityWakeAt


setBattlefieldViewport : Maybe BattlefieldViewport -> Model -> Model
setBattlefieldViewport battlefieldViewport model =
    { model | battlefieldViewport = battlefieldViewport }


welcomeBriefingPreferenceKey : String
welcomeBriefingPreferenceKey =
    "welcomeBriefingDismissed"


turnIntroductionPreferenceKey : String
turnIntroductionPreferenceKey =
    "skipTurnIntroduction"


unplannedUnitsWarningPreferenceKey : String
unplannedUnitsWarningPreferenceKey =
    "skipUnplannedUnitsWarning"


rememberPlaybackPreference : PlaybackPresentation.Preference -> Bool -> Eff msg
rememberPlaybackPreference preference enabled =
    PlaybackPresentation.encodePreference preference enabled
        |> E.setLocalStorage


rememberTurnIntroductionPreference : Bool -> Eff Msg
rememberTurnIntroductionPreference skip =
    E.setLocalStorage
        { key = turnIntroductionPreferenceKey
        , value = Encode.bool skip
        }


setSkipTurnIntroduction : Bool -> Model -> Model
setSkipTurnIntroduction skip model =
    { model | skipTurnIntroduction = skip }


showTurnIntroduction : Model -> Bool
showTurnIntroduction model =
    (model.currentTurn.outcome
        /= Nothing
        || (sessionIsAvailable model && not model.skipTurnIntroduction)
    )
        && CurrentTurn.introductionPending model.currentTurn


acknowledgeTurnIntroduction : Model -> ( Model, Eff Msg )
acknowledgeTurnIntroduction model =
    model
        |> mapCurrentTurn CurrentTurn.acknowledgeIntroduction
        |> resumeChatOverlay (showTurnIntroduction model)


depotLoadingRoom : Model -> Unit -> Int
depotLoadingRoom model unit =
    let
        depot : Maybe Building.LoadingSource
        depot =
            plannedDepot model unit.id
                |> Maybe.andThen Building.loadingSource

        stockLimit : Int
        stockLimit =
            case depot of
                Just source ->
                    let
                        capacity : Int
                        capacity =
                            Supply.cargoCapacity model.supplyRules source.kind
                    in
                    source.stock
                        |> Maybe.map (\stock -> (stock.current + capacity - 1) // capacity)
                        |> Maybe.withDefault 2

                Nothing ->
                    2
    in
    min
        stockLimit
        (PlannedTransport.cargoRoom model.units unit (plannedOrders model))


plannedDepot : Model -> UnitId -> Maybe Building
plannedDepot model id =
    let
        atDestination : PlannedOrder -> Maybe Building
        atDestination order =
            ListUtil.find
                (\depot -> depot.position == PlannedOrder.destination order)
                model.buildings
    in
    plannedOrders model
        |> ListUtil.find (\order -> order.unitId == id)
        |> Maybe.andThen atDestination


ownPlayerNumber : Model -> PlayerNumber
ownPlayerNumber model =
    model.matchup.you.playerNumber


visibleSupplyCrates : List Coordinate -> List Supply.GroundCrate -> List Supply.GroundCrate
visibleSupplyCrates tiles =
    List.filter (\crate -> List.member crate.position tiles)


mapPlanning : (OrderPlanning.Model -> OrderPlanning.Model) -> Model -> Model
mapPlanning transition =
    mapCheckedPlanning (transition >> IC.happy)


mapCheckedPlanning :
    (OrderPlanning.Model
     ->
        InvariantCheck
            OrderPlanning.InvariantViolation
            OrderPlanning.Model
    )
    -> Model
    -> Model
mapCheckedPlanning transition model =
    let
        checked : InvariantCheck OrderPlanning.InvariantViolation CurrentTurn.PlanningEdit
        checked =
            CurrentTurn.mapPlanning model.units transition model.currentTurn

        applyChecked : Maybe OrderPlanning.InvariantViolation -> CurrentTurn.PlanningEdit -> Model
        applyChecked violation { currentTurn, savedDeployment } =
            let
                updated : Model
                updated =
                    model
                        |> setCurrentTurn currentTurn
                        |> recordPlanningViolation violation
            in
            case savedDeployment of
                Just { factory, unitId } ->
                    reopenFactoryDialog factory (FactoryDialog.PlannedExit unitId) updated

                Nothing ->
                    updated
    in
    IC.resolve applyChecked checked


recordPlanningViolation : Maybe OrderPlanning.InvariantViolation -> Model -> Model
recordPlanningViolation violation model =
    case violation of
        Just failure ->
            let
                reports : PlanningReports
                reports =
                    model.planningReports
            in
            if List.member failure reports.seen then
                model

            else
                let
                    pending : List PlanningReport
                    pending =
                        if List.length reports.pending < 8 then
                            { turnNumber = model.currentTurn.number
                            , violation = failure
                            }
                                :: reports.pending

                        else
                            reports.pending
                in
                { model
                    | planningReports =
                        { reports
                            | seen = failure :: reports.seen
                            , pending = pending
                        }
                }
                    |> mapShared
                        (Shared.addError
                            (Error.OrderPlanningInvariantViolated failure)
                        )

        Nothing ->
            model


reportPlanningViolations : LobbyId -> Time.Posix -> Model -> ( Model, Eff Msg )
reportPlanningViolations lobbyId now model =
    let
        reports : PlanningReports
        reports =
            model.planningReports

        millis : Int
        millis =
            Time.posixToMillis now

        coolingDown : Bool
        coolingDown =
            reports.nextSendAt
                |> Maybe.map (\deadline -> millis < Time.posixToMillis deadline)
                |> Maybe.withDefault False

        entry : PlanningReport -> { turnNumber : Int, details : String }
        entry report =
            { turnNumber = report.turnNumber
            , details = Shared.planningErrorDetails report.violation
            }
    in
    if not coolingDown && not (List.isEmpty reports.pending) then
        ( { model
            | planningReports =
                { reports
                    | pending = []
                    , nextSendAt = Just (Time.millisToPosix (millis + 60000))
                }
          }
        , Api.Mutation.reportPlanningErrors
            { input =
                { gameId = LobbyId.toString lobbyId
                , clientVersion = AppVersion.current
                , errors = List.reverse reports.pending |> List.map entry
                }
            }
            |> ApiRequest.mutationRequest
            |> E.request PlanningErrorReportReceived
        )

    else
        E.withOut model


unloadChoice : Phase -> Maybe UnloadChoice
unloadChoice phase =
    TurnLifecycle.planning phase
        |> Maybe.andThen OrderPlanning.unloadChoice


unloadingPassengers : UnloadingTruck -> List Unit -> List Unit
unloadingPassengers truck units =
    let
        truckId : UnitId
        truckId =
            UnloadingTruck.unitId truck
    in
    List.filter (\unit -> Unit.carrierId unit == Just truckId) units


unloadPlanning : Phase -> Maybe UnloadPlanning
unloadPlanning phase =
    TurnLifecycle.planning phase |> Maybe.andThen OrderPlanning.unloadPlanning


isChoosingUnload : Model -> Bool
isChoosingUnload model =
    unloadPlanning model.currentTurn.phase /= Nothing


dismissDialog : Model -> ( Model, Eff Msg )
dismissDialog model =
    if model.inspectionHelp /= Nothing then
        { model | inspectionHelp = Nothing }
            |> E.withOut

    else if model.menu /= MenuClosed then
        case model.menu of
            FactoryOpen position _ ->
                closeFactoryDialog position model

            _ ->
                model
                    |> setMenu MenuClosed
                    |> E.withOut

    else if showTurnIntroduction model then
        acknowledgeTurnIntroduction model

    else if orderingFactoryDeployment model then
        model
            |> mapPlanning OrderPlanning.dismissDialog
            |> E.withOut

    else
        model
            |> mapCheckedPlanning
                (OrderPlanning.dismissDialog
                    >> OrderPlanning.promptDismountedOrders model.map model.units
                )
            |> resetMobileTab (selectedUnitId model)
            |> centerDismountOrder (selectedUnitId model)
            |> E.withOut


dismissInspectionHelp : Model -> ( Model, Eff Msg )
dismissInspectionHelp model =
    case model.inspectionHelp of
        Just help ->
            ( { model | inspectionHelp = Nothing }
            , E.focus { htmlId = InspectionHelp.buttonHtmlId help } InspectionHelpFocusReturned
            )

        Nothing ->
            model
                |> E.withOut


partialOrdersDialogHtmlId : String
partialOrdersDialogHtmlId =
    "submit-turn-warning"


orderGuideOpen : Model -> Bool
orderGuideOpen model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.map OrderPlanning.orderGuideOpen
        |> Maybe.withDefault False


hasDialog : Model -> Bool
hasDialog model =
    dialog model /= Nothing


canOpenDialog : Model -> Bool
canOpenDialog model =
    not (hasDialog model) && (playback model == Nothing)


plannedOrders : Model -> List PlannedOrder
plannedOrders model =
    TurnLifecycle.orders model.currentTurn.phase


playback : Model -> Maybe TurnPlayback.Playback
playback model =
    TurnLifecycle.playback model.currentTurn.phase


unitLoss : Model -> Maybe TurnPlayback.Loss
unitLoss model =
    PlaybackPresentation.loss model.skipUnitLossDialogs (playback model)


combatEncounter : Model -> Maybe TurnPlayback.Encounter
combatEncounter model =
    playback model |> Maybe.andThen TurnPlayback.activeEncounter


deathInFocus : Model -> Bool
deathInFocus model =
    List.any
        (\unit -> Unit.onMap unit && Unit.isDying unit)
        model.units


planningLocked : Model -> Bool
planningLocked model =
    not (gameInProgress model)
        || TurnLifecycle.planningLocked model.currentTurn.phase


gameInProgress : Model -> Bool
gameInProgress model =
    sessionIsAvailable model && (model.currentTurn.outcome == Nothing)


unitsWithoutOrders : Model -> List Unit
unitsWithoutOrders model =
    OrderPlanning.missingOrders
        model.map
        model.units
        (ownPlayerNumber model)
        (plannedOrders model)


readyToSubmit : Model -> Bool
readyToSubmit model =
    not (planningLocked model) && List.isEmpty (unitsWithoutOrders model)


submitTurn : LobbyId -> Model -> ( Model, Eff Msg )
submitTurn lobbyId model =
    case CurrentTurn.startSubmission model.currentTurn of
        Just { currentTurn, submission } ->
            let
                context : OrderPlanning.SubmissionContext
                context =
                    { map = model.map
                    , units = model.units
                    , ownPlayer = ownPlayerNumber model
                    , movementRules = model.movementRules
                    , queuedUnits = model.factory.units
                    }
            in
            case OrderPlanning.submissionOrders context submission.orders submission.factoryPlan of
                Ok orders ->
                    model
                        |> setCurrentTurn currentTurn
                        |> resumeChatOverlay (showTurnIntroduction model)
                        |> E.and
                            (E.request
                                (SubmitResponseReceived submission.turnNumber)
                                (submitRequest lobbyId submission orders)
                            )

                Err failure ->
                    model
                        |> setSubmissionPreparationError failure
                        |> E.withOut

        Nothing ->
            ( model, E.none )


canSubmitWithKeyboard : Model -> Bool
canSubmitWithKeyboard model =
    case ( hasDialog model, TurnLifecycle.planning model.currentTurn.phase ) of
        ( False, Just (OrderPlanning.OrdinaryPlanning { selection }) ) ->
            let
                idleSelection : Bool
                idleSelection =
                    case selection of
                        Just (UnitSelection _) ->
                            False

                        _ ->
                            True
            in
            idleSelection
                && gameInProgress model
                && not (BattlefieldNavigation.active model.navigation)

        _ ->
            False


requestSubmission : LobbyId -> Model -> ( Model, Eff Msg )
requestSubmission lobbyId model =
    if
        planningLocked model
            || isChoosingUnload model
            || orderingFactoryDeployment model
            || (unloadChoice model.currentTurn.phase /= Nothing)
    then
        model
            |> E.withOut

    else if model.skipUnplannedUnitsWarning || List.isEmpty (unitsWithoutOrders model) then
        model
            |> submitTurn lobbyId

    else
        model
            |> mapPlanning OrderPlanning.showSubmissionWarning
            |> E.withOut


confirmSubmission : LobbyId -> Model -> ( Model, Eff Msg )
confirmSubmission lobbyId model =
    case TurnLifecycle.planning model.currentTurn.phase of
        Just (OrderPlanning.ConfirmingSubmission _) ->
            submitTurn lobbyId model

        _ ->
            model
                |> E.withOut


setSubmissionPreparationError : OrderPlanning.InvariantViolation -> Model -> Model
setSubmissionPreparationError failure model =
    let
        message : String
        message =
            case failure of
                OrderPlanning.FactoryDeploymentBlocked _ (OrderPlanning.DeploymentExit _ _) ->
                    "the factory exit is blocked. revoke the deployment and choose another square."

                OrderPlanning.FactoryDeploymentBlocked _ (OrderPlanning.DeploymentDestination _ _) ->
                    "the factory unit’s destination is blocked. revoke the deployment and choose another square."

                OrderPlanning.FactoryDeploymentUnitNotFound _ ->
                    "a unit scheduled for deployment is missing from the factory queue."

                OrderPlanning.OrderUnitHasNoPosition _ ->
                    "a unit’s position couldn’t be determined."

                _ ->
                    "there was a problem preparing your orders."
    in
    model
        |> mapPlanning OrderPlanning.dismissDialog
        |> mapCurrentTurn
            (CurrentTurn.setError
                (Just (CurrentTurn.SubmissionError message))
            )
        |> recordPlanningViolation (Just failure)


unloadDialogHtmlId : String
unloadDialogHtmlId =
    "unload-passengers"


selectedUnit : Model -> Maybe Unit
selectedUnit model =
    selectedBattlefieldUnit model
        |> Maybe.map
            (PlannedTransport.planningUnit
                model.map
                (plannedOrders model)
            )


selectedUnitId : Model -> Maybe UnitId
selectedUnitId model =
    selectedBattlefieldUnit model
        |> Maybe.map .id


selectedBattlefieldUnit : Model -> Maybe Unit
selectedBattlefieldUnit model =
    case ( factoryOrderUnit model, currentSelection model ) of
        ( Just unit, _ ) ->
            Just unit

        ( Nothing, Just (Inspecting (UnitInspection id)) ) ->
            battlefieldUnit id model

        ( Nothing, selection ) ->
            OrderPlanning.selectedUnitFromSelection model.units selection


battlefieldUnit : UnitId -> Model -> Maybe Unit
battlefieldUnit id model =
    case
        ListUtil.find
            (\unit -> unit.id == id)
            (unitsWithActiveDeployment model)
    of
        Just unit ->
            Just unit

        Nothing ->
            Plan.deploymentFor id (shownFactoryPlan model)
                |> Maybe.andThen (factoryDeploymentUnit model)


unitsWithActiveDeployment : Model -> List Unit
unitsWithActiveDeployment model =
    case factoryOrderUnit model of
        Just unit ->
            model.units ++ [ unit ]

        Nothing ->
            model.units


selectedPosition : Model -> Maybe Coordinate
selectedPosition model =
    case unloadPlanning model.currentTurn.phase of
        Just planning ->
            Just (UnloadingTruck.destination planning.truck)

        Nothing ->
            inspectionPosition model


inspectionPosition : Model -> Maybe Coordinate
inspectionPosition model =
    case currentSelection model of
        Just (Inspecting (TileInspection position)) ->
            Just position

        Just (Inspecting (UnitInspection _)) ->
            Maybe.andThen Unit.mapPosition (selectedUnit model)

        Just (UnitSelection _) ->
            Maybe.andThen Unit.mapPosition (selectedUnit model)

        Nothing ->
            Nothing


isOwnUnit : Model -> Unit -> Bool
isOwnUnit model unit =
    OrderPlanning.isOwnUnit (ownPlayerNumber model) unit


applyOrder : UnitOrder.Order -> Model -> Model
applyOrder order model =
    model
        |> mapCheckedPlanning
            (OrderPlanning.applyOrder
                model.map
                model.units
                (ownPlayerNumber model)
                model.movementRules
                (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                model.buildings
                order
            )
        |> resetMobileTab (selectedUnitId model)
        |> centerDismountOrder (selectedUnitId model)


plannedUnloadRoutes : Model -> List UnloadRoute
plannedUnloadRoutes model =
    let
        truckUnloads : PlannedOrder -> List UnloadRoute
        truckUnloads plan =
            let
                route : UnloadOrder -> Maybe UnloadRoute
                route unload =
                    let
                        withDirection : Direction -> UnloadRoute
                        withDirection direction =
                            { unitId = unload.unitId
                            , origin = PlannedOrder.destination plan
                            , direction = direction
                            }
                    in
                    Direction.between
                        (PlannedOrder.destination plan)
                        unload.destination
                        |> Maybe.map withDirection
            in
            List.filterMap route (PlannedOrder.unloads plan)
    in
    List.concatMap truckUnloads (plannedOrders model)


plannedFreightUnloads :
    List Unit
    -> List PlannedOrder
    -> List Battlefield.FreightUnload
plannedFreightUnloads units =
    let
        truckUnloads : PlannedOrder -> List Battlefield.FreightUnload
        truckUnloads order =
            let
                resolveExit :
                    PlannedOrder.CrateUnload
                    -> Maybe Battlefield.FreightUnload
                resolveExit exit =
                    freightStock units order.unitId exit.cargoIndex
                        |> Maybe.map
                            (\stock ->
                                { kind = stock.kind
                                , origin = PlannedOrder.destination order
                                , destination = exit.destination
                                }
                            )
            in
            List.filterMap resolveExit (PlannedOrder.crateUnloads order)
    in
    List.concatMap truckUnloads


focusedOrder : Model -> Maybe UnitOrder.MenuOption
focusedOrder model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.focusedOrder


orderMenuUnit : Model -> Maybe Unit
orderMenuUnit model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen
            (OrderPlanning.orderMenuUnit model.map model.units)


orderMenuChoices : Model -> Unit -> OrderMenu.Choices
orderMenuChoices model unit =
    let
        available : List UnitOrder.Order
        available =
            UnitOrder.available model.buildings unit
    in
    { unit = unit
    , orders =
        if orderingFactoryDeployment model then
            List.filter UnitOrder.canDeployWith available

        else
            available
    }


dismountOrderProgress : Model -> Maybe OrderPlanning.DismountOrderProgress
dismountOrderProgress model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen (OrderPlanning.dismountOrderProgress model.units)


centerDismountOrder : Maybe UnitId -> Model -> Model
centerDismountOrder previousUnitId model =
    if previousUnitId == selectedUnitId model then
        model

    else
        case ( dismountOrderProgress model, inspectionPosition model, model.battlefieldViewport ) of
            ( Just _, Just position, Just viewport ) ->
                let
                    camera : Camera.Camera
                    camera =
                        Camera.centerOn
                            Battlefield.projection
                            viewport.camera
                            model.map
                            position
                            (BattlefieldNavigation.camera model.navigation)
                in
                model
                    |> setNavigation
                        (model.navigation
                            |> BattlefieldNavigation.setOffset camera.offset
                            |> BattlefieldNavigation.finishReturn
                        )

            _ ->
                model


holdRemainingInfantry : Model -> Model
holdRemainingInfantry model =
    model
        |> mapCheckedPlanning (OrderPlanning.holdRemainingInfantry model.units)
        |> resetMobileTab (selectedUnitId model)


cancelPlanningInteraction : Model -> Model
cancelPlanningInteraction model =
    model
        |> mapCheckedPlanning (OrderPlanning.cancelInteraction model.map model.units)
        |> resetMobileTab (selectedUnitId model)
        |> centerDismountOrder (selectedUnitId model)


closeOrderMenu : UnitId -> Model -> ( Model, Eff Msg )
closeOrderMenu id model =
    if orderingFactoryDeployment model then
        model
            |> cancelFactoryDeployment
            |> E.withOut

    else
        case dismountOrderProgress model of
            Just _ ->
                cancelPlanningInteraction model
                    |> E.withOut

            Nothing ->
                ( setSelection (Just (Inspecting (UnitInspection id))) model
                , E.focus { htmlId = Battlefield.htmlId } FocusCompleted
                )


submitRequest :
    LobbyId
    -> TurnLifecycle.Submission
    -> List PlannedOrder
    -> Graphql.Http.Request Snapshot
submitRequest lobbyId submission orders =
    Api.Mutation.submitTurn
        (\optionals -> { optionals | factoryOrders = OptionalArgument.Present (Plan.toInput submission.factoryPlan) })
        { id = LobbyId.toString lobbyId
        , turnNumber = submission.turnNumber
        , orders = List.map PlannedOrder.toInput orders
        }
        snapshotSelection
        |> ApiRequest.mutationRequest


turnObservation : Snapshot -> CurrentTurn.Observation
turnObservation snapshot =
    let
        acceptedPlan : List PlannedOrder -> TurnLifecycle.AcceptedPlan
        acceptedPlan orders =
            { orders = orders
            , factoryPlan = snapshot.factory.submitted
            }
    in
    { turn = snapshot.turn
    , playbackFrames = snapshot.playbackFrames
    , acceptedPlan = Maybe.map acceptedPlan snapshot.acceptedUnitOrders
    }


applyTurnSnapshot :
    LobbyId
    -> Snapshot
    -> CurrentTurn.Model
    -> Model
    -> ( Model, Eff Msg )
applyTurnSnapshot lobbyId snapshot currentTurn model =
    let
        turnFinished : Bool
        turnFinished =
            (currentTurn.number > model.currentTurn.number)
                || (currentTurn.outcome /= Nothing)

        reports : PlanningReports
        reports =
            model.planningReports

        planningReports : PlanningReports
        planningReports =
            if currentTurn.number /= model.currentTurn.number then
                { reports | seen = [] }

            else
                reports

        next : Model
        next =
            { model
                | planningReports = planningReports
                , factory =
                    if snapshot.turn.number == currentTurn.number then
                        snapshot.factory.stock

                    else
                        model.factory
                , menu =
                    if turnFinished then
                        closeFactoryMenu model.menu

                    else
                        model.menu
            }
                |> setCurrentTurn currentTurn
                |> resetMobileTab (selectedUnitId model)
                |> reconcileActivityTurn model.currentTurn.number
                |> reconcileTurnSnapshot snapshot model.currentTurn

        transition : ( Model, Eff Msg )
        transition =
            case ( playback model, playback next ) of
                ( Nothing, Just _ ) ->
                    startPlayback next

                ( Just _, Nothing ) ->
                    finishPlayback (playbackCamera model) next

                _ ->
                    next
                        |> closeMenuForTurnIntroduction
                        |> E.withOut
    in
    transition
        |> E.andThen (renewInactivityTimer lobbyId model.shared.now)
        |> E.andThen
            (resumeChatOverlay (chatOverlayPaused model))


reconcileActivityTurn : Int -> Model -> Model
reconcileActivityTurn previousTurn model =
    if model.currentTurn.number > previousTurn then
        model
            |> mapAvailableSession
                (\session -> { session | inactivity = Inactivity.nextTurn session.inactivity })

    else
        model


reconcileTurnSnapshot : Snapshot -> CurrentTurn.Model -> Model -> Model
reconcileTurnSnapshot snapshot previousTurn model =
    if previousTurn.outcome /= Nothing then
        model

    else if GameOutcome.interruptsPlayback model.currentTurn.outcome then
        { model
            | welcomeBriefingPending = False
            , inspectionHelp = Nothing
        }
            |> mapChat Chat.close
            |> setMap snapshot.battlefield.map
            |> setBuildings snapshot.battlefield.depots
            |> setSupplyCrates snapshot.battlefield.supplyCrates
            |> setUnits snapshot.battlefield.units
            |> setVisibleTiles snapshot.battlefield.visibleTiles
            |> setMenu MenuClosed
            |> mapNavigation BattlefieldNavigation.finishReturn

    else if model.currentTurn.number > previousTurn.number then
        let
            applyFrame : Maybe TurnPlayback.InvariantViolation -> TurnPlayback.Frame -> Model
            applyFrame violation frame =
                { model
                    | supplyRules = snapshot.supplyRules
                    , finances = snapshot.finances
                }
                    |> setMap snapshot.battlefield.map
                    |> setBuildings frame.depots
                    |> setSupplyCrates frame.supplyCrates
                    |> setUnits frame.units
                    |> setVisibleTiles frame.visibleTiles
                    |> mapShared
                        (Shared.maybeAddError
                            (Maybe.map Error.TurnPlaybackInvariantViolated violation)
                        )
        in
        TurnPlayback.initial
            { resolvedTurn = snapshot.turn.number - 1
            , frames = snapshot.playbackFrames
            }
            { departures = []
            , collisions = []
            , losses = []
            , sabotages = []
            , indirectImpacts = []
            , shots = []
            , durationMs = 180
            , units = snapshot.battlefield.units
            , visibleTiles = snapshot.battlefield.visibleTiles
            , depots = snapshot.battlefield.depots
            , supplyCrates = snapshot.battlefield.supplyCrates
            }
            |> IC.resolve applyFrame

    else
        model


currentSelection : Model -> Maybe Selection
currentSelection model =
    TurnLifecycle.selection model.currentTurn.phase


setSelection : Maybe Selection -> Model -> Model
setSelection selected model =
    model
        |> mapCurrentTurn (CurrentTurn.setSelection selected)
        |> resetMobileTab (selectedUnitId model)


focusOrder : UnitOrder.MenuOption -> Model -> Model
focusOrder order model =
    model
        |> mapPlanning
            (OrderPlanning.focusOrder model.map model.units order)


revokeSelectedOrder : Model -> Model
revokeSelectedOrder model =
    case revocableInspectedDeployment model of
        Just unit ->
            model
                |> revokeFactoryDeployment unit.id
                |> reopenFactoryDialog unit.factory (FactoryDialog.DeployButton unit.id)

        Nothing ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.revokeSelectedOrder model.map model.units (ownPlayerNumber model))


choosingDirection : Model -> Bool
choosingDirection model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.map OrderPlanning.choosingDirection
        |> Maybe.withDefault False


saveDirection : Direction -> Model -> Model
saveDirection direction model =
    model
        |> mapCheckedPlanning
            (OrderPlanning.saveDirection
                model.map
                model.units
                (ownPlayerNumber model)
                direction
            )
        |> resetMobileTab (selectedUnitId model)
        |> centerDismountOrder (selectedUnitId model)


rotationSelection : Model -> Maybe RotationSelection
rotationSelection model =
    let
        atPosition : UnitId -> Direction -> Coordinate -> RotationSelection
        atPosition unitId direction position =
            { unitId = unitId
            , position = position
            , direction = direction
            }
    in
    case ( currentSelection model, selectedUnit model ) of
        ( Just (UnitSelection selection), Just unit ) ->
            case selection.interaction of
                ChoosingDirection planning ->
                    case planning of
                        DirectionPlanning.AttackMove move direction ->
                            Just { unitId = unit.id, position = move.destination, direction = direction }

                        DirectionPlanning.Stationary _ direction ->
                            Unit.mapPosition unit
                                |> Maybe.map (atPosition unit.id direction)

                OrderMenu _ ->
                    Nothing

                ChoosingIndirectFire _ ->
                    Nothing

                ChoosingMove _ ->
                    Nothing

        _ ->
            Nothing


previewDirection : Direction -> Model -> Model
previewDirection direction model =
    if BattlefieldNavigation.active model.navigation then
        model

    else
        model
            |> mapPlanning (OrderPlanning.previewDirection direction)


loadSnapshot : LobbyId -> Graphql.Http.Request Snapshot
loadSnapshot id =
    Api.Query.game { id = LobbyId.toString id } snapshotSelection
        |> ApiRequest.queryRequest


pollRequest : LobbyId -> Graphql.Http.Request PollStatus
pollRequest id =
    Api.Query.game { id = LobbyId.toString id } pollStatusSelection
        |> ApiRequest.queryRequest


refreshTurn : LobbyId -> Model -> ( Model, Eff Msg )
refreshTurn lobbyId model =
    case model.session of
        SessionAvailable session ->
            if (model.currentTurn.outcome /= Nothing) || model.currentTurn.refreshing then
                E.withOut model

            else
                ( model
                    |> mapCurrentTurn (CurrentTurn.setRefreshing True)
                , E.request
                    (PollStatusResponseReceived (Inactivity.sequence session.inactivity))
                    (pollRequest lobbyId)
                )

        SessionUnavailable ->
            E.withOut model


pollStatusSelection : SelectionSet PollStatus Api.Object.GameSnapshot
pollStatusSelection =
    SS.succeed PollStatus
        |> SS.with Inactivity.selection
        |> SS.with SnapshotApi.turnNumber
        |> SS.with (SnapshotApi.outcome GameOutcome.selection)
        |> SS.with SnapshotApi.submitted
        |> SS.with SnapshotApi.opponentSubmitted


snapshotSelection : SelectionSet Snapshot Api.Object.GameSnapshot
snapshotSelection =
    SS.succeed Snapshot
        |> SS.with Inactivity.selection
        |> SS.with Finances.selection
        |> SS.with (SnapshotApi.factory Factory.selection)
        |> SS.with BattlefieldSnapshot.selection
        |> SS.with (SnapshotApi.scenario (Scenario.supplyRules Supply.rulesSelection))
        |> SS.with Turn.selection
        |> SS.with (TurnPlayback.selection Unit.liveSelection Coordinate.selection)
        |> SS.with (SnapshotApi.acceptedUnitOrders AcceptedUnitOrder.selection)


destinationFeedback : Model -> DestinationFeedback
destinationFeedback model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.map OrderPlanning.destinationFeedback
        |> Maybe.withDefault NoDestinationFeedback


pathPreview : Model -> Maybe Movement.Option
pathPreview model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.pathPreview


clearSelection : Model -> Model
clearSelection model =
    setSelection Nothing model


selectUnit : UnitId -> Model -> Model
selectUnit id model =
    case Plan.deploymentFor id (shownFactoryPlan model) of
        Just deployment ->
            let
                choosingTile : Bool
                choosingTile =
                    orderingFactoryDeployment model
                        || (pathPreview model /= Nothing)
                        || isChoosingUnload model
                        || choosingIndirectFire model
            in
            if choosingTile then
                selectTile deployment.destination model

            else
                toggleUnitInspection id model

        Nothing ->
            selectBattlefieldUnit id model


selectBattlefieldUnit : UnitId -> Model -> Model
selectBattlefieldUnit id model =
    if orderingFactoryDeployment model then
        let
            choosingRoute : Bool
            choosingRoute =
                pathPreview model /= Nothing
        in
        if choosingRoute && (selectedUnitId model == Just id) then
            cancelFactoryDeployment model

        else if (factoryDeploymentSquares model /= Nothing) || choosingRoute then
            model.units
                |> ListUtil.find (\candidate -> candidate.id == id)
                |> Maybe.andThen Unit.mapPosition
                |> Maybe.map (\position -> selectBattlefieldTile position model)
                |> Maybe.withDefault model

        else
            model

    else if planningLocked model then
        if List.any (\unit -> unit.id == id) model.units then
            toggleUnitInspection id model

        else
            model

    else
        model
            |> mapCheckedPlanning
                (OrderPlanning.selectUnit
                    model.map
                    model.units
                    (ownPlayerNumber model)
                    model.movementRules
                    (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                    model.buildings
                    id
                )
            |> resetMobileTab (selectedUnitId model)
            |> centerDismountOrder (selectedUnitId model)


toggleUnitInspection : UnitId -> Model -> Model
toggleUnitInspection id model =
    if selectedUnitId model == Just id then
        clearSelection model

    else
        setSelection (Just (Inspecting (UnitInspection id))) model


selectTile : Coordinate -> Model -> Model
selectTile position model =
    if factoryDeploymentSquares model /= Nothing then
        selectBattlefieldTile position model

    else if orderingFactoryDeployment model && pathPreview model == Nothing then
        model

    else if canOpenFactory position model then
        openFactory position model

    else
        selectBattlefieldTile position model


selectBattlefieldTile : Coordinate -> Model -> Model
selectBattlefieldTile position model =
    if planningLocked model then
        setSelection (Just (Inspecting (TileInspection position))) model

    else
        model
            |> mapCheckedPlanning
                (OrderPlanning.selectTile
                    model.map
                    model.units
                    (ownPlayerNumber model)
                    model.movementRules
                    (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                    model.buildings
                    position
                )
            |> resetMobileTab (selectedUnitId model)
            |> centerDismountOrder (selectedUnitId model)


selectDepotStock : Coordinate -> Model -> Model
selectDepotStock position model =
    let
        choosingTargetTile : Bool
        choosingTargetTile =
            (pathPreview model /= Nothing)
                || isChoosingUnload model
                || orderingFactoryDeployment model
                || choosingIndirectFire model
    in
    if choosingTargetTile then
        selectTile position model

    else
        setSelection (Just (Inspecting (TileInspection position))) model


canOpenFactory : Coordinate -> Model -> Bool
canOpenFactory position model =
    let
        canChangeSelection : Bool
        canChangeSelection =
            case currentSelection model of
                Just (UnitSelection selection) ->
                    case selection.interaction of
                        OrderMenu _ ->
                            True

                        _ ->
                            False

                _ ->
                    True
    in
    gameInProgress model
        && canOpenDialog model
        && not (orderingFactoryDeployment model)
        && canChangeSelection
        && not (isChoosingUnload model)
        && (dismountOrderProgress model == Nothing)
        && Factory.owns (ownPlayerNumber model) model.buildings position


openFactory : Coordinate -> Model -> Model
openFactory position model =
    model
        |> setMenu (FactoryOpen position Nothing)
        |> clearSelection


factoryDraft : Model -> Maybe OrderPlanning.FactoryDraft
factoryDraft model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.factoryDraft


factoryOrderUnit : Model -> Maybe Unit
factoryOrderUnit model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.factoryOrderUnit


factoryDeploymentSquares : Model -> Maybe (List Coordinate)
factoryDeploymentSquares model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.factoryDeploymentSquares


orderingFactoryDeployment : Model -> Bool
orderingFactoryDeployment model =
    factoryDraft model /= Nothing


factoryExitContext : Model -> Factory.ExitContext
factoryExitContext model =
    { map = model.map
    , rules = model.movementRules
    , ownPlayer = ownPlayerNumber model
    , units = model.units
    , orders = plannedOrders model
    , deployments = Plan.deployments (shownFactoryPlan model)
    }


reopenFactoryDialog : Coordinate -> FactoryDialog.Focus -> Model -> Model
reopenFactoryDialog position focus model =
    model
        |> clearSelection
        |> setMenu (FactoryOpen position (Just focus))


cancelFactoryDeployment : Model -> Model
cancelFactoryDeployment model =
    case factoryDraft model of
        Just draft ->
            model
                |> reopenFactoryDialog draft.factory (FactoryDialog.DeployButton draft.unit.id)

        Nothing ->
            model


closeFactoryMenu : Menu -> Menu
closeFactoryMenu menu =
    case menu of
        FactoryOpen _ _ ->
            MenuClosed

        _ ->
            menu


closeFactoryDialog : Coordinate -> Model -> ( Model, Eff Msg )
closeFactoryDialog position model =
    ( setMenu MenuClosed model
    , E.focus { htmlId = Battlefield.buildingHtmlId position } FocusCompleted
    )


focusFactoryDialogBalance : Eff Msg
focusFactoryDialogBalance =
    E.focus
        { htmlId = FactoryDialog.balanceHtmlId }
        FocusCompleted


shownFactoryPlan : Model -> Plan
shownFactoryPlan model =
    case model.currentTurn.phase of
        TurnLifecycle.WaitingForOpponent waiting ->
            waiting.acceptedPlan.factoryPlan

        _ ->
            TurnLifecycle.draftFactoryPlan model.currentTurn.phase


mapFactoryPlan : (Plan -> Plan) -> Model -> Model
mapFactoryPlan edit =
    mapCurrentTurn (CurrentTurn.mapPhase (TurnLifecycle.mapFactoryPlan edit))


revokeFactoryDeployment : UnitId -> Model -> Model
revokeFactoryDeployment id =
    mapFactoryPlan (Plan.revokeDeployment id)


factoryAvailableCash : Model -> Dollars
factoryAvailableCash model =
    Factory.availableCash
        model.finances.balance
        model.factory.catalog
        (shownFactoryPlan model)


centerFactory : Coordinate -> Model -> Model
centerFactory position model =
    case model.battlefieldViewport of
        Just viewport ->
            let
                camera : Camera.Camera
                camera =
                    Camera.centerOn Battlefield.projection
                        viewport.camera
                        model.map
                        position
                        (BattlefieldNavigation.camera model.navigation)
            in
            model.navigation
                |> BattlefieldNavigation.setOffset camera.offset
                |> BattlefieldNavigation.finishReturn
                |> (\navigation -> setNavigation navigation model)

        Nothing ->
            model


previewUnit : UnitId -> Model -> Model
previewUnit id model =
    if planningLocked model then
        model

    else
        battlefieldUnit id model
            |> Maybe.andThen Unit.mapPosition
            |> Maybe.map (\position -> previewTile position model)
            |> Maybe.withDefault model


previewTile : Coordinate -> Model -> Model
previewTile position model =
    if BattlefieldNavigation.active model.navigation && pathPreview model == Nothing then
        model

    else
        model
            |> mapPlanning
                (OrderPlanning.previewTile
                    model.map
                    model.units
                    (ownPlayerNumber model)
                    model.movementRules
                    position
                )


extendPath : Direction -> Model -> Model
extendPath direction model =
    if BattlefieldNavigation.active model.navigation then
        model

    else
        model
            |> mapPlanning
                (OrderPlanning.extendPath
                    model.map
                    model.units
                    (ownPlayerNumber model)
                    model.movementRules
                    direction
                )


confirmPath : Model -> Model
confirmPath model =
    model
        |> mapCheckedPlanning
            (OrderPlanning.confirmPath
                model.map
                model.units
                (ownPlayerNumber model)
                model.movementRules
                (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                model.buildings
            )
        |> resetMobileTab (selectedUnitId model)
        |> centerDismountOrder (selectedUnitId model)


focusAdjacentOrder :
    (List UnitOrder.MenuOption -> List UnitOrder.MenuOption)
    -> Maybe UnitOrder.MenuOption
    -> Model
    -> Eff Msg
focusAdjacentOrder arrangeOptions current model =
    let
        afterCurrent : List UnitOrder.MenuOption -> List UnitOrder.MenuOption
        afterCurrent remaining =
            case remaining of
                [] ->
                    []

                order :: rest ->
                    if Just order == current then
                        rest

                    else
                        afterCurrent rest
    in
    case orderMenuUnit model of
        Just unit ->
            let
                orders : List UnitOrder.MenuOption
                orders =
                    (orderMenuChoices model unit).orders
                        |> List.filter (UnitOrder.canUse model.map model.buildings unit)
                        |> List.map UnitOrder.OrderOption
                        |> (\available -> arrangeOptions (available ++ [ UnitOrder.CancelOption ]))

                adjacent : Maybe UnitOrder.MenuOption
                adjacent =
                    case afterCurrent orders |> List.head of
                        Just order ->
                            Just order

                        Nothing ->
                            List.head orders
            in
            case adjacent of
                Just order ->
                    E.focus
                        { htmlId = OrderMenu.optionHtmlId order }
                        OrderFocusCompleted

                Nothing ->
                    E.none

        Nothing ->
            E.none


navigateBattlefield :
    (BattlefieldNavigation.Model -> BattlefieldNavigation.Model)
    -> Model
    -> Model
navigateBattlefield change model =
    model
        |> mapNavigation (change >> BattlefieldNavigation.finishReturn)
        |> updatePlaybackCamera 0


groundPickupDialogHtmlId : String
groundPickupDialogHtmlId =
    "ground-freight-pickup-dialog"


loadCratesDialogHtmlId : String
loadCratesDialogHtmlId =
    "load-supply-crates-dialog"


suppressesBattlefieldClick : { detail : Int } -> Model -> Bool
suppressesBattlefieldClick click model =
    (click.detail /= 0)
        && BattlefieldNavigation.suppressesClick model.navigation


choosingIndirectFire : Model -> Bool
choosingIndirectFire model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.map OrderPlanning.choosingIndirectFire
        |> Maybe.withDefault False


canRevokeOrder : Model -> Unit -> Bool
canRevokeOrder model unit =
    case revocableInspectedDeployment model of
        Just queued ->
            queued.id == unit.id

        Nothing ->
            TurnLifecycle.planning model.currentTurn.phase
                |> Maybe.map
                    (OrderPlanning.canRevokeOrder
                        model.map
                        model.units
                        (ownPlayerNumber model)
                        unit.id
                    )
                |> Maybe.withDefault False


revocableInspectedDeployment : Model -> Maybe QueuedUnit
revocableInspectedDeployment model =
    if planningLocked model || hasDialog model then
        Nothing

    else
        case currentSelection model of
            Just (Inspecting (UnitInspection id)) ->
                let
                    readyAtOwnedFactory : QueuedUnit -> Bool
                    readyAtOwnedFactory unit =
                        (unit.id == id)
                            && QueuedUnit.isReady unit
                            && Factory.owns
                                (ownPlayerNumber model)
                                model.buildings
                                unit.factory
                in
                Plan.deploymentFor id (shownFactoryPlan model)
                    |> Maybe.andThen (\_ -> ListUtil.find readyAtOwnedFactory model.factory.units)

            _ ->
                Nothing


mobileOrdersAvailable : Model -> Bool
mobileOrdersAvailable model =
    case selectedUnit model of
        Just unit ->
            isOwnUnit model unit
                && not (planningLocked model)
                && (Plan.deploymentFor unit.id (shownFactoryPlan model) == Nothing)

        Nothing ->
            False


choosingAmbush : Model -> Bool
choosingAmbush model =
    case currentSelection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                ChoosingDirection (DirectionPlanning.Stationary DirectionPlanning.AmbushPurpose _) ->
                    True

                _ ->
                    False

        _ ->
            False


choosingStandGround : Model -> Bool
choosingStandGround model =
    case currentSelection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                ChoosingDirection (DirectionPlanning.Stationary DirectionPlanning.StandGroundPurpose _) ->
                    True

                _ ->
                    False

        _ ->
            False


canResign : Model -> Bool
canResign model =
    gameInProgress model && (pendingResignation model == Nothing)


canSurrender : Model -> Bool
canSurrender model =
    canOpenDialog model && canResign model


requestResignation : ResignationDestination -> Model -> ( Model, Eff Msg )
requestResignation destination model =
    let
        canRequestResignation : Bool
        canRequestResignation =
            case destination of
                RemainInGame ->
                    canSurrender model

                GoHome ->
                    (model.menu == MainMenu) && canResign model
    in
    if canRequestResignation then
        ( model
            |> setMenu (ConfirmingResignation destination)
        , E.focus
            { htmlId = GameMenu.resignationCancelButtonHtmlId }
            (GameMenu.FocusReturned >> GameMenuMsg)
        )

    else
        model
            |> E.withOut


resignGame : LobbyId -> ResignationDestination -> Model -> ( Model, Eff Msg )
resignGame lobbyId destination model =
    let
        canConfirmResignation : Bool
        canConfirmResignation =
            (model.menu == ConfirmingResignation destination)
                && canResign model
    in
    if canConfirmResignation then
        ( model
            |> setResigning (Just destination)
            |> setMenu MenuClosed
        , Api.Mutation.resignGame { id = LobbyId.toString lobbyId } snapshotSelection
            |> ApiRequest.mutationRequest
            |> E.request ResignResponseReceived
        )

    else
        model
            |> E.withOut


recordFocusResult : Result Browser.Dom.Error () -> Model -> Model
recordFocusResult result model =
    case result of
        Ok () ->
            model

        Err error ->
            model
                |> mapShared
                    (Shared.addError
                        (Error.ElementFocusFailed error)
                    )


{-| Retain playback framing across subject changes. Only projected positions
can request a pan, and the saved planning navigation remains independent.
-}
updatePlaybackCamera : Float -> Model -> Model
updatePlaybackCamera deltaMs model =
    case ( model.currentTurn.phase, model.battlefieldViewport ) of
        ( TurnLifecycle.Playing playing, Just viewport ) ->
            let
                held : PlaybackPresentation.PlaybackCamera
                held =
                    PlaybackPresentation.frameCamera
                        { viewport = viewport.camera
                        , map = model.map
                        , projection = Battlefield.projection
                        , saved = BattlefieldNavigation.camera model.navigation
                        , deltaMs = deltaMs
                        }
                        playing.animation
                        playing.camera

                phase : Phase
                phase =
                    playing
                        |> TurnLifecycle.setPlaybackCamera (Just held)
                        |> TurnLifecycle.Playing
            in
            model
                |> mapCurrentTurn (CurrentTurn.setPhase phase)

        _ ->
            model


playbackCamera : Model -> Maybe TurnLifecycle.PlaybackCamera
playbackCamera model =
    phasePlaybackCamera model.currentTurn.phase


phasePlaybackCamera : Phase -> Maybe TurnLifecycle.PlaybackCamera
phasePlaybackCamera phase =
    case phase of
        TurnLifecycle.Playing playing ->
            playing.camera

        _ ->
            Nothing


measureWorkspace : Eff Msg
measureWorkspace =
    E.measure Battlefield.htmlId BattlefieldSizeReceived


remeasureWorkspace : Model -> ( Model, Eff Msg )
remeasureWorkspace model =
    ( model
        |> setBattlefieldViewport Nothing
    , measureWorkspace
    )


setMeasuredBattlefield :
    Browser.Dom.Element
    -> { camera : Camera.Viewport, mobileRailInset : Float }
    -> Model
    -> Model
setMeasuredBattlefield battlefield measured model =
    model
        |> setBattlefieldViewport
            (Just
                { origin =
                    { x = battlefield.element.x
                    , y = battlefield.element.y
                    }
                , camera = measured.camera
                , mobileRailInset = measured.mobileRailInset
                }
            )
        |> updatePlaybackCamera 0


setMobileBattlefieldSize :
    Browser.Dom.Element
    -> Maybe Browser.Dom.Element
    -> Model
    -> Model
setMobileBattlefieldSize ({ element } as battlefield) inspector model =
    let
        railInset : Float
        railInset =
            case inspector of
                Just rail ->
                    let
                        coversMap : Bool
                        coversMap =
                            (rail.element.width > 0)
                                && (rail.element.height > 0)
                                && (rail.element.x + rail.element.width > element.x)
                                && (rail.element.y < element.y + element.height)
                                && (rail.element.y + rail.element.height > element.y)
                    in
                    if coversMap then
                        clamp 0 element.width (element.x + element.width - rail.element.x)

                    else
                        0

                Nothing ->
                    0
    in
    model
        |> setMeasuredBattlefield battlefield
            { camera =
                { size = { x = element.width, y = element.height }
                , bottomInset = 0
                , rightInset = 0
                }
            , mobileRailInset = railInset
            }


resetMobileTab : Maybe UnitId -> Model -> Model
resetMobileTab previousUnitId model =
    let
        selectionChanged : Bool
        selectionChanged =
            previousUnitId /= selectedUnitId model
    in
    if selectionChanged then
        let
            tab : MobileBattlefield.Tab
            tab =
                if mobileOrdersAvailable model then
                    MobileBattlefield.Orders

                else
                    MobileBattlefield.Details
        in
        { model | mobileTab = tab }

    else
        model


workspaceLayout : Model -> WorkspaceLayout
workspaceLayout model =
    { inspectorOpen = currentSelection model /= Nothing
    , activity = turnActivity model
    , outcome = model.currentTurn.outcome
    , playing = playback model /= Nothing
    }


{-| Selection changes the inspector inset; turn controls can change
the height available to the battlefield. Playback start requests its own fresh
measurement, so this check does not request a second one for that transition.
-}
withLayoutMeasurement : WorkspaceLayout -> Model -> ( Model, Eff Msg )
withLayoutMeasurement previousLayout model =
    let
        layout : WorkspaceLayout
        layout =
            workspaceLayout model

        playbackStarted : Bool
        playbackStarted =
            not previousLayout.playing && layout.playing

        layoutChanged : Bool
        layoutChanged =
            (previousLayout.inspectorOpen /= layout.inspectorOpen)
                || (previousLayout.activity /= layout.activity)
                || (previousLayout.outcome /= layout.outcome)
    in
    if layoutChanged && not playbackStarted then
        remeasureWorkspace model

    else
        model
            |> E.withOut


closeMenuForTurnIntroduction : Model -> Model
closeMenuForTurnIntroduction model =
    if showTurnIntroduction model then
        { model | inspectionHelp = Nothing }
            |> setMenu MenuClosed

    else
        model


startPlayback : Model -> ( Model, Eff Msg )
startPlayback model =
    remeasureWorkspace
        ({ model | inspectionHelp = Nothing }
            |> setMenu MenuClosed
            |> mapChat Chat.hide
        )


finishPlayback : Maybe TurnLifecycle.PlaybackCamera -> Model -> ( Model, Eff Msg )
finishPlayback previousCamera next =
    let
        ( returned, cameraEffect ) =
            if previousCamera /= Nothing then
                ( next
                    |> mapNavigation BattlefieldNavigation.startReturn
                , E.after PlaybackPresentation.cameraPanDurationMs CameraReturnFinished
                )

            else
                next
                    |> E.withOut
    in
    returned
        |> closeMenuForTurnIntroduction
        |> E.with cameraEffect


presentPlaybackTransition : Float -> Phase -> Model -> ( Model, Eff Msg )
presentPlaybackTransition deltaMs previous next =
    case ( TurnLifecycle.playback previous, playback next ) of
        ( Just _, Nothing ) ->
            finishPlayback (phasePlaybackCamera previous) next

        _ ->
            next
                |> updatePlaybackCamera deltaMs
                |> E.withOut


advancePlayback : Float -> Model -> ( Model, Eff Msg )
advancePlayback delta model =
    let
        advance : Float -> Phase -> Maybe { phase : Phase, frame : TurnPlayback.Frame }
        advance =
            if model.skipUnitLossDialogs then
                TurnLifecycle.tick

            else
                TurnLifecycle.tickUntilLoss
    in
    case advance delta model.currentTurn.phase of
        Just next ->
            let
                result : ( Model, Eff Msg )
                result =
                    applyPlaybackFrame next model
                        |> automaticallyContinueCombat
                        |> presentPlaybackTransition delta model.currentTurn.phase

                inputs : PlaybackAudioInputs
                inputs =
                    playbackAudioInputs (Tuple.first result)
            in
            if playbackAudioInputs model == inputs then
                -- A held playback frame still retries voices after audio recovers.
                let
                    audio : PlaybackAudio
                    audio =
                        playbackAudio inputs
                in
                result |> E.and (syncPlaybackAudio { before = audio, after = audio })

            else
                result

        Nothing ->
            model
                |> E.withOut


automaticallyContinueCombat : Model -> Model
automaticallyContinueCombat model =
    let
        ready : Bool
        ready =
            playback model
                |> Maybe.map (PlaybackPresentation.readyToAutomaticallyClose model.automaticallyCloseCombatTheater)
                |> Maybe.withDefault False
    in
    if ready then
        continueCombat model

    else
        model


continueCombat : Model -> Model
continueCombat model =
    case TurnLifecycle.continueCombat model.currentTurn.phase of
        Just next ->
            applyPlaybackFrame next model

        Nothing ->
            model


setCombatMapView : TurnPlayback.MapView -> Model -> Model
setCombatMapView mapView model =
    model
        |> mapCurrentTurn
            (CurrentTurn.mapPhase
                (TurnLifecycle.setCombatMapView mapView)
            )
        |> updatePlaybackCamera 0


applyPlaybackFrame :
    { phase : Phase
    , frame : TurnPlayback.Frame
    }
    -> Model
    -> Model
applyPlaybackFrame next model =
    model
        |> mapCurrentTurn (CurrentTurn.setPhase next.phase)
        |> setBuildings next.frame.depots
        |> setSupplyCrates next.frame.supplyCrates
        |> setUnits next.frame.units
        |> setVisibleTiles next.frame.visibleTiles


turnActivity : Model -> TurnControls.Activity
turnActivity model =
    let
        submitLocked : Bool
        submitLocked =
            planningLocked model || isChoosingUnload model || choosingDirection model || orderingFactoryDeployment model
    in
    case ( model.session, model.currentTurn.phase ) of
        ( SessionUnavailable, _ ) ->
            TurnControls.Locked

        ( SessionAvailable _, TurnLifecycle.Submitting _ ) ->
            TurnControls.Submitting

        ( SessionAvailable _, TurnLifecycle.WaitingForOpponent _ ) ->
            TurnControls.Waiting

        ( SessionAvailable _, TurnLifecycle.Playing _ ) ->
            TurnControls.Playing

        ( SessionAvailable _, TurnLifecycle.Planning _ ) ->
            if submitLocked then
                TurnControls.Locked

            else if readyToSubmit model then
                TurnControls.Ready

            else
                TurnControls.Planning


applyChatUpdate : Chat.Model -> Model -> ( Model, Eff Msg )
applyChatUpdate chat model =
    let
        next : Model
        next =
            setChat chat model

        effects : Eff Msg
        effects =
            if chat.overlayVersion /= model.chat.overlayVersion then
                E.batch
                    [ chatExpiration next
                    , scrollChatHistory
                        { fullHistory = fullChatHistory model
                        , devPanelOpen = model.shared.devPanelOpen
                        }
                        chat
                    ]

            else
                E.none
    in
    ( next, effects )


chatHistoryVisible : Bool -> Chat.Model -> Bool
chatHistoryVisible fullHistory chat =
    if fullHistory then
        Chat.isOpen chat

    else
        Chat.historyVisible chat


fullChatHistory : Model -> Bool
fullChatHistory model =
    isMobileView model || not (sessionIsAvailable model)


scrollChatHistory :
    { fullHistory : Bool, devPanelOpen : Bool }
    -> Chat.Model
    -> Eff Msg
scrollChatHistory { fullHistory, devPanelOpen } chat =
    let
        canFollow : Bool
        canFollow =
            chatHistoryVisible fullHistory chat
                && Chat.followsHistory chat
                && not devPanelOpen
    in
    if canFollow then
        E.scrollToBottom
            { htmlId = ChatView.messagesHtmlId }
            (GameChat.ScrollCompleted >> ChatMsg)

    else
        E.none


chatExpiration : Model -> Eff Msg
chatExpiration model =
    if chatOverlayPaused model || List.isEmpty model.chat.recent then
        E.none

    else
        E.after 8000
            (ChatMsg (GameChat.OverlayExpired model.chat.overlayVersion))


chatOverlayPaused : Model -> Bool
chatOverlayPaused model =
    model.welcomeBriefingPending || showTurnIntroduction model


resumeChatOverlay : Bool -> Model -> ( Model, Eff Msg )
resumeChatOverlay wasPaused model =
    if wasPaused then
        ( model, chatExpiration model )

    else
        E.withOut model


openChat : Model -> ( Model, Eff Msg )
openChat model =
    if canOpenDialog model then
        let
            focus : Eff Msg
            focus =
                if sessionIsAvailable model then
                    E.focus
                        { htmlId = ChatView.inputHtmlId }
                        FocusCompleted

                else
                    E.none
        in
        ( model
            |> setCombatEnterHeld False
            |> mapChat Chat.open
        , focus
        )

    else
        model
            |> E.withOut


sendChat : LobbyId -> Model -> ( Model, Eff Msg )
sendChat lobbyId model =
    if not (sessionIsAvailable model) then
        E.withOut model

    else
        case Chat.prepareSend model.shared.seed model.chat of
            Just ( chat, seed, submission ) ->
                ( model
                    |> setChat (Chat.close chat)
                    |> mapShared (Shared.setSeed seed)
                , E.batch
                    [ E.request
                        (GameChat.SendReceived submission >> ChatMsg)
                        (Chat.sendRequest lobbyId submission)
                    , E.audio Audio.chatSent
                    , E.focus { htmlId = Battlefield.htmlId } FocusCompleted
                    ]
                )

            Nothing ->
                model
                    |> E.withOut


pollChat : LobbyId -> Model -> ( Model, Eff Msg )
pollChat lobbyId model =
    if not (sessionIsAvailable model) then
        E.withOut model

    else
        case Chat.beginPoll model.chat of
            Nothing ->
                model
                    |> E.withOut

            Just chat ->
                ( model
                    |> setChat chat
                , Chat.query lobbyId chat.cursor
                    |> ApiRequest.queryRequest
                    |> E.request (GameChat.PollReceived >> ChatMsg)
                )


inactivityTimerNeeded : Model -> Bool
inactivityTimerNeeded model =
    case ( model.currentTurn.outcome, model.currentTurn.phase ) of
        ( Just _, _ ) ->
            False

        ( Nothing, TurnLifecycle.WaitingForOpponent _ ) ->
            False

        _ ->
            True


inactivityPresentation : Model -> Maybe InactivityRenewalReason
inactivityPresentation model =
    if playback model /= Nothing then
        Just RenewalReason.PlaybackAllowance

    else if model.welcomeBriefingPending && (model.currentTurn.number == 1) then
        Just RenewalReason.BriefingAllowance

    else
        Nothing


inactivitySession : Model -> Maybe AvailableSession
inactivitySession model =
    if inactivityTimerNeeded model then
        availableSession model

    else
        Nothing


scheduleInactivity : Time.Posix -> Int -> Model -> ( Model, Eff Msg )
scheduleInactivity now minimumDelay model =
    case inactivitySession model of
        Just session ->
            if session.inactivityWakeAt /= Nothing then
                E.withOut model

            else
                case Inactivity.reportDelay now (inactivityPresentation model) session.inactivity of
                    Just reportDelay ->
                        let
                            delay : Int
                            delay =
                                max minimumDelay reportDelay

                            wakeAt : Time.Posix
                            wakeAt =
                                Time.millisToPosix (Time.posixToMillis now + delay)
                        in
                        ( setAvailableSession { session | inactivityWakeAt = Just wakeAt } model
                        , E.after (toFloat delay) (InactivityWakeElapsed wakeAt)
                        )

                    Nothing ->
                        E.withOut model

        Nothing ->
            E.withOut model


renewInactivityTimer :
    LobbyId
    -> Time.Posix
    -> Model
    -> ( Model, Eff Msg )
renewInactivityTimer lobbyId now model =
    case inactivitySession model of
        Just session ->
            let
                ( activity, report ) =
                    Inactivity.beginReport now
                        { turnNumber = model.currentTurn.number
                        , presentation = inactivityPresentation model
                        }
                        session.inactivity

                next : AvailableSession
                next =
                    { session | inactivity = activity }
            in
            case report of
                Just request ->
                    ( setAvailableSession { next | inactivityWakeAt = Nothing } model
                    , Api.Mutation.renewInactivityTimer
                        { id = LobbyId.toString lobbyId
                        , turnNumber = request.turnNumber
                        , reason = request.reason
                        }
                        pollStatusSelection
                        |> ApiRequest.mutationRequest
                        |> E.request (InactivityRenewalResponseReceived request)
                    )

                Nothing ->
                    model
                        |> setAvailableSession next
                        |> scheduleInactivity now 0

        Nothing ->
            E.withOut model



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


{-| Record player activity, synchronize playback audio, play UI cues, and
remeasure the workspace when the rendered layout changes.

Get the repository owner's approval before changing `superUpdate`.

do not add anything to the super update without first clearing the idea with Chadtech

-}
superUpdate : LobbyId -> Msg -> Model -> ( Model, Eff Msg )
superUpdate lobbyId msg model =
    model
        |> update lobbyId msg
        |> E.andThen (recordUserInteraction lobbyId msg)
        |> E.andThen (withLayoutMeasurement (workspaceLayout model))
        |> E.and (E.audio (playAudio msg model))
        |> E.andThen (withPlaybackAudio model)


handleSessionResponse :
    Model
    -> ApiRequest.Response value
    -> (AvailableSession -> ApiRequest.Response value -> ( Model, Eff Msg ))
    -> ( Model, Eff Msg )
handleSessionResponse model result receive =
    case model.session of
        SessionUnavailable ->
            E.withOut model

        SessionAvailable session ->
            case result of
                Err error ->
                    if ApiRequest.isSessionGone error then
                        keepBattlefield session model

                    else
                        receive session result

                Ok _ ->
                    receive session result


keepBattlefield : AvailableSession -> Model -> ( Model, Eff Msg )
keepBattlefield session model =
    let
        menu : Menu
        menu =
            case model.menu of
                ConfirmingResignation _ ->
                    MenuClosed

                other ->
                    closeFactoryMenu other

        availableBoard : Model
        availableBoard =
            { model
                | session = SessionUnavailable
                , menu = menu
                , welcomeBriefingPending = False
            }
                |> mapCurrentTurn
                    (CurrentTurn.setRefreshing False
                        >> CurrentTurn.setError Nothing
                        >> CurrentTurn.mapPhase TurnLifecycle.discardFactoryDraft
                    )
                |> mapChat Chat.dismissErrors

        retainedBoard : Model
        retainedBoard =
            if orderingFactoryDeployment model then
                clearSelection availableBoard

            else if gameInProgress model then
                case currentSelection model of
                    Just (UnitSelection selection) ->
                        setSelection
                            (Just (Inspecting (UnitInspection selection.id)))
                            availableBoard

                    selection ->
                        setSelection selection availableBoard

            else
                availableBoard
    in
    ( retainedBoard
    , resignationNavigation session.resigning model.shared.deployment
    )


resignationNavigation : Maybe ResignationDestination -> Deployment.Model -> Eff msg
resignationNavigation destination deployment =
    if destination == Just GoHome then
        Route.navigate deployment Route.Home

    else
        E.none


receiveInactivityRenewal :
    LobbyId
    -> Inactivity.Report
    -> Model
    -> AvailableSession
    -> ApiRequest.Response PollStatus
    -> ( Model, Eff Msg )
receiveInactivityRenewal lobbyId report model session result =
    case result of
        Ok status ->
            if report.turnNumber == model.currentTurn.number then
                let
                    activity : Inactivity.Model
                    activity =
                        Inactivity.succeeded
                            model.shared.now
                            report
                            status.inactivity
                            session.inactivity
                in
                model
                    |> setAvailableSession { session | inactivity = activity }
                    |> renewInactivityTimer lobbyId model.shared.now

            else
                E.withOut model

        Err error ->
            let
                activity : Inactivity.Model
                activity =
                    Inactivity.failed
                        report
                        (ApiRequest.errorMessage error)
                        session.inactivity
            in
            model
                |> setAvailableSession { session | inactivity = activity }
                |> scheduleInactivity model.shared.now 1000


receiveChatPoll :
    Model
    -> ApiRequest.Response (List Chat.Message)
    -> ( Model, Eff Msg )
receiveChatPoll model result =
    case result of
        Ok messages ->
            let
                notification : Eff Msg
                notification =
                    if
                        Chat.hasNewIncoming
                            { known = model.chat.messages
                            , received = messages
                            , ownNames = [ model.matchup.you.name ]
                            }
                    then
                        E.audio Audio.chatReceived

                    else
                        E.none
            in
            model
                |> applyChatUpdate (Chat.receive messages model.chat)
                |> E.and notification

        Err error ->
            model
                |> mapChat
                    (Chat.pollFailed (ApiRequest.errorMessage error))
                |> E.withOut


receiveChatSend :
    Chat.Submission
    -> Model
    -> ApiRequest.Response Chat.Message
    -> ( Model, Eff Msg )
receiveChatSend submission model result =
    let
        chat : Chat.Model
        chat =
            Chat.sent
                submission
                (Result.mapError ApiRequest.errorMessage result)
                model.chat

        visibleSubmission : Bool
        visibleSubmission =
            case model.chat.panel of
                Chat.Composing composer ->
                    composer.delivery == Chat.Sending submission

                _ ->
                    False

        focus : Eff Msg
        focus =
            if Chat.isOpen model.chat && not (Chat.isOpen chat) then
                E.focus { htmlId = Battlefield.htmlId } FocusCompleted

            else if visibleSubmission && Chat.isOpen chat then
                E.focus { htmlId = ChatView.inputHtmlId } FocusCompleted

            else
                E.none
    in
    model
        |> applyChatUpdate chat
        |> E.and focus


receiveResignation :
    LobbyId
    -> Model
    -> AvailableSession
    -> ApiRequest.Response Snapshot
    -> ( Model, Eff Msg )
receiveResignation lobbyId model session result =
    case result of
        Ok snapshot ->
            model
                |> setResigning Nothing
                |> applyTurnSnapshot lobbyId
                    snapshot
                    (CurrentTurn.pollSucceeded (turnObservation snapshot) model.currentTurn)
                |> E.and
                    (resignationNavigation session.resigning model.shared.deployment)

        Err error ->
            let
                requestError : CurrentTurn.RequestError
                requestError =
                    CurrentTurn.ResignationError
                        (ApiRequest.errorMessage error)
            in
            model
                |> setResigning Nothing
                |> setMenu MenuClosed
                |> mapCurrentTurn
                    (CurrentTurn.setError (Just requestError))
                |> E.withOut


receiveSubmission :
    LobbyId
    -> Int
    -> Model
    -> ApiRequest.Response Snapshot
    -> ( Model, Eff Msg )
receiveSubmission lobbyId originatingTurn model result =
    case result of
        Ok snapshot ->
            if originatingTurn /= model.currentTurn.number then
                E.withOut model

            else
                model
                    |> applyTurnSnapshot
                        lobbyId
                        snapshot
                        (CurrentTurn.submissionSucceeded
                            originatingTurn
                            (turnObservation snapshot)
                            model.currentTurn
                        )

        Err error ->
            model
                |> mapCurrentTurn
                    (CurrentTurn.submissionFailed
                        originatingTurn
                        (ApiRequest.errorMessage error)
                    )
                |> E.withOut


receivePollStatus :
    LobbyId
    -> Int
    -> Model
    -> AvailableSession
    -> ApiRequest.Response PollStatus
    -> ( Model, Eff Msg )
receivePollStatus lobbyId activitySequence model session result =
    case result of
        Ok status ->
            let
                currentTurn : CurrentTurn.Model
                currentTurn =
                    model.currentTurn

                activity : Inactivity.Model
                activity =
                    if status.number == currentTurn.number then
                        Inactivity.observe
                            model.shared.now
                            activitySequence
                            status.inactivity
                            session.inactivity

                    else
                        session.inactivity

                observed : Model
                observed =
                    model
                        |> setAvailableSession { session | inactivity = activity }

                submissionConfirmed : Bool
                submissionConfirmed =
                    if status.submitted && (status.number == currentTurn.number) then
                        case currentTurn.phase of
                            TurnLifecycle.Planning _ ->
                                True

                            TurnLifecycle.Submitting _ ->
                                True

                            _ ->
                                False

                    else
                        False

                needsSnapshot : Bool
                needsSnapshot =
                    (currentTurn.outcome == Nothing)
                        && (submissionConfirmed
                                || (status.outcome /= Nothing)
                                || ((status.number > currentTurn.number)
                                        && (playback model == Nothing)
                                   )
                           )

                observation : CurrentTurn.Observation
                observation =
                    { turn =
                        { number = status.number
                        , outcome = status.outcome
                        , submitted = status.submitted
                        , opponentSubmitted = status.opponentSubmitted
                        , resolution = currentTurn.resolution
                        }
                    , playbackFrames = []
                    , acceptedPlan = Nothing
                    }
            in
            if needsSnapshot then
                ( observed
                , E.request PollResponseReceived (loadSnapshot lobbyId)
                )

            else
                let
                    next : Model
                    next =
                        observed
                            |> mapCurrentTurn (CurrentTurn.pollSucceeded observation)
                            |> resetMobileTab (selectedUnitId model)

                    reportingChanged : Bool
                    reportingChanged =
                        (inactivityTimerNeeded model /= inactivityTimerNeeded next)
                            || (Inactivity.reportingContext session.inactivity
                                    /= Inactivity.reportingContext activity
                               )
                in
                (if reportingChanged then
                    renewInactivityTimer lobbyId model.shared.now next

                 else
                    E.withOut next
                )
                    |> E.andThen (resumeChatOverlay (showTurnIntroduction model))

        Err error ->
            model
                |> mapCurrentTurn
                    (CurrentTurn.pollFailed (ApiRequest.errorMessage error))
                |> E.withOut


receiveSnapshot :
    LobbyId
    -> Model
    -> ApiRequest.Response Snapshot
    -> ( Model, Eff Msg )
receiveSnapshot lobbyId model result =
    case result of
        Ok snapshot ->
            model
                |> applyTurnSnapshot
                    lobbyId
                    snapshot
                    (CurrentTurn.pollSucceeded
                        (turnObservation snapshot)
                        model.currentTurn
                    )

        Err error ->
            model
                |> mapCurrentTurn
                    (CurrentTurn.pollFailed (ApiRequest.errorMessage error))
                |> E.withOut


handleFactoryDialogMsg :
    Coordinate
    -> Maybe FactoryDialog.Focus
    -> FactoryDialog.Msg
    -> Model
    -> ( Model, Eff Msg )
handleFactoryDialogMsg position focus msg model =
    let
        factoryPlanning : Maybe OrderPlanning.Model
        factoryPlanning =
            if
                gameInProgress model
                    && Factory.owns
                        (ownPlayerNumber model)
                        model.buildings
                        position
            then
                TurnLifecycle.planning model.currentTurn.phase

            else
                Nothing

        editPlan : (Plan -> Plan) -> Eff Msg -> ( Model, Eff Msg )
        editPlan edit effect =
            if factoryPlanning /= Nothing then
                ( mapFactoryPlan edit model, effect )

            else
                E.withOut model
    in
    case msg of
        FactoryDialog.Closed ->
            closeFactoryDialog position model

        FactoryDialog.Opened ->
            let
                effect : Eff Msg
                effect =
                    case focus of
                        Just target ->
                            E.focus
                                { htmlId = FactoryDialog.focusHtmlId target }
                                FocusCompleted

                        Nothing ->
                            E.none
            in
            ( setMenu (FactoryOpen position Nothing) model
            , effect
            )

        FactoryDialog.BuyClicked kind ->
            case Price.costOf kind model.factory.catalog of
                Just price ->
                    let
                        balance : Int
                        balance =
                            Dollars.toInt (factoryAvailableCash model)

                        cost : Int
                        cost =
                            Dollars.toInt price

                        purchaseEffect : Eff Msg
                        purchaseEffect =
                            if balance - cost < cost then
                                focusFactoryDialogBalance

                            else
                                E.none
                    in
                    if cost <= balance then
                        editPlan
                            (Plan.addPurchase { factory = position, kind = kind })
                            purchaseEffect

                    else
                        E.withOut model

                Nothing ->
                    E.withOut model

        FactoryDialog.RevokePurchaseClicked index ->
            editPlan (Plan.revokePurchase position index) focusFactoryDialogBalance

        FactoryDialog.DeployClicked id ->
            case QueuedUnit.findReady position id model.factory.units of
                Just unit ->
                    let
                        context : Factory.ExitContext
                        context =
                            factoryExitContext model

                        choosingSquare : Maybe OrderPlanning.Model
                        choosingSquare =
                            Maybe.map2
                                (OrderPlanning.startFactoryDeployment context unit)
                                (Factory.previewUnit (ownPlayerNumber model) model.unitStats unit)
                                factoryPlanning
                                |> Maybe.withDefault Nothing

                        firstSquare : Maybe Coordinate
                        firstSquare =
                            choosingSquare
                                |> Maybe.andThen OrderPlanning.factoryDeploymentSquares
                                |> Maybe.andThen List.head
                    in
                    case ( choosingSquare, firstSquare ) of
                        ( Just planning, Just square ) ->
                            ( model
                                |> setMenu MenuClosed
                                |> mapPlanning (always planning)
                                |> centerFactory position
                                |> resetMobileTab (selectedUnitId model)
                            , E.focus
                                { htmlId = Battlefield.tileHtmlId square }
                                FocusCompleted
                            )

                        _ ->
                            E.withOut model

                Nothing ->
                    E.withOut model

        FactoryDialog.RevokeDeploymentClicked id ->
            case QueuedUnit.findReady position id model.factory.units of
                Just _ ->
                    editPlan (Plan.revokeDeployment id) focusFactoryDialogBalance

                Nothing ->
                    E.withOut model


update : LobbyId -> Msg -> Model -> ( Model, Eff Msg )
update lobbyId msg model =
    case msg of
        InspectedFactoryClicked position ->
            if canOpenFactory position model then
                E.withOut (openFactory position model)

            else
                E.withOut model

        FactoryMsg factoryMsg ->
            case model.menu of
                FactoryOpen position focus ->
                    handleFactoryDialogMsg position focus factoryMsg model

                _ ->
                    E.withOut model

        CombatEnterPressed ->
            model
                |> setCombatEnterHeld (not (hasDialog model))
                |> E.withOut

        StillHereClicked ->
            model
                |> E.withOut

        InactivityWakeElapsed wakeAt ->
            if inactivityWakeAt model == Just wakeAt then
                ( model, E.now (InactivityWakeTimeReceived wakeAt) )

            else
                model
                    |> E.withOut

        InactivityWakeTimeReceived wakeAt now ->
            if inactivityWakeAt model == Just wakeAt then
                model
                    |> mapAvailableSession
                        (\session -> { session | inactivityWakeAt = Nothing })
                    |> renewInactivityTimer lobbyId now

            else
                model
                    |> E.withOut

        InactivityRenewalResponseReceived report result ->
            handleSessionResponse model
                result
                (receiveInactivityRenewal lobbyId report model)

        ChatMsg chatMsg ->
            handleChatMsg lobbyId chatMsg model

        FeedbackMsg feedbackMsg ->
            handleFeedbackMsg feedbackMsg model

        FeedbackResponseReceived id response ->
            model
                |> mapFeedback (Feedback.receive id response)
                |> E.withOut

        PlanningErrorReportTick now ->
            reportPlanningViolations lobbyId now model

        PlanningErrorReportReceived result ->
            case result of
                Ok _ ->
                    model |> E.withOut

                Err error ->
                    model
                        |> mapShared
                            (Shared.addError
                                (Error.PlanningErrorReportFailed
                                    (ApiRequest.errorMessage error)
                                )
                            )
                        |> E.withOut

        GameMenuMsg menuMsg ->
            handleGameMenuMsg lobbyId menuMsg model

        SettingsMsg settingsMsg ->
            case model.menu of
                SettingsMenu _ ->
                    handleSettingsMsg settingsMsg model

                _ ->
                    model
                        |> E.withOut

        RequestRetryClicked ->
            case model.currentTurn.error of
                Just (CurrentTurn.SubmissionError _) ->
                    requestSubmission lobbyId model

                Just (CurrentTurn.PollError _) ->
                    refreshTurn lobbyId model

                Just (CurrentTurn.ResignationError _) ->
                    requestResignation RemainInGame model

                _ ->
                    model
                        |> E.withOut

        RequestErrorDismissed ->
            ( model
                |> mapCurrentTurn CurrentTurn.dismissError
            , E.focus { htmlId = Battlefield.htmlId } FocusCompleted
            )

        RotationNoticeCanceled ->
            E.withOut model

        FocusCompleted result ->
            recordFocusResult result model
                |> E.withOut

        ResignResponseReceived result ->
            handleSessionResponse model
                result
                (receiveResignation lobbyId model)

        BattlefieldMsg boardMsg ->
            let
                next : Model
                next =
                    handleBattlefieldMsg boardMsg model

                choseDeploymentSquare : Bool
                choseDeploymentSquare =
                    (factoryDeploymentSquares model /= Nothing)
                        && (factoryOrderUnit next /= Nothing)
            in
            if choseDeploymentSquare then
                ( next
                , E.focus
                    { htmlId = OrderMenu.optionHtmlId (UnitOrder.OrderOption UnitOrder.Move) }
                    FocusCompleted
                )

            else
                E.withOut next

        CameraReturnFinished ->
            model
                |> mapNavigation BattlefieldNavigation.finishReturn
                |> updatePlaybackCamera 0
                |> E.withOut

        WindowResized screenSize ->
            handleScreenSize screenSize model

        GotWindowSizeMeasurement screenSize ->
            handleScreenSize screenSize model

        BattlefieldSizeReceived result ->
            case result of
                Ok battlefield ->
                    let
                        mobile : Bool
                        mobile =
                            isMobileView model
                    in
                    if (battlefield.element.width <= 0) || (battlefield.element.height <= 0) then
                        E.withOut model

                    else if mobile && (currentSelection model == Nothing) then
                        model
                            |> setMobileBattlefieldSize battlefield Nothing
                            |> E.withOut

                    else
                        ( model
                        , E.measure
                            BattlefieldWorkspace.inspectorHtmlId
                            (InspectorSizeReceived { battlefield = battlefield, mobile = mobile })
                        )

                Err error ->
                    model
                        |> mapShared
                            (Shared.addError
                                (Error.BattlefieldMeasurementFailed error)
                            )
                        |> E.withOut

        InspectorSizeReceived { battlefield, mobile } result ->
            if mobile /= isMobileView model then
                E.withOut model

            else if mobile && (currentSelection model == Nothing) then
                model
                    |> setMobileBattlefieldSize battlefield Nothing
                    |> E.withOut

            else
                case result of
                    Ok inspector ->
                        if mobile then
                            if battlefield.viewport == inspector.viewport then
                                model
                                    |> setMobileBattlefieldSize battlefield (Just inspector)
                                    |> E.withOut

                            else
                                E.withOut model

                        else
                            ( model
                            , E.measure BattlefieldWorkspace.controlsHtmlId
                                (ControlsSizeReceived { battlefield = battlefield, inspector = inspector })
                            )

                    Err error ->
                        model
                            |> mapShared
                                (Shared.addError
                                    (Error.BattlefieldMeasurementFailed error)
                                )
                            |> E.withOut

        ControlsSizeReceived measured result ->
            if isMobileView model then
                E.withOut model

            else
                case result of
                    Ok measuredControls ->
                        let
                            viewport : Camera.Viewport
                            viewport =
                                BattlefieldWorkspace.viewport
                                    { battlefield = measured.battlefield
                                    , inspector = measured.inspector
                                    , controls = measuredControls
                                    }
                        in
                        model
                            |> setMeasuredBattlefield measured.battlefield
                                { camera = viewport, mobileRailInset = 0 }
                            |> E.withOut

                    Err error ->
                        model
                            |> mapShared
                                (Shared.addError
                                    (Error.BattlefieldMeasurementFailed error)
                                )
                            |> E.withOut

        PanLeftKeyPressed ->
            model
                |> navigateBattlefield BattlefieldNavigation.panLeft
                |> E.withOut

        PanRightKeyPressed ->
            model
                |> navigateBattlefield BattlefieldNavigation.panRight
                |> E.withOut

        PanUpKeyPressed ->
            model
                |> navigateBattlefield BattlefieldNavigation.panUp
                |> E.withOut

        PanDownKeyPressed ->
            model
                |> navigateBattlefield BattlefieldNavigation.panDown
                |> E.withOut

        ZoomInKeyPressed ->
            model
                |> navigateBattlefield BattlefieldNavigation.zoomIn
                |> E.withOut

        ZoomOutKeyPressed ->
            model
                |> navigateBattlefield BattlefieldNavigation.zoomOut
                |> E.withOut

        BattlefieldNavigationMsg navigationMsg ->
            let
                dragMode : BattlefieldNavigation.DragMode
                dragMode =
                    if pathPreview model /= Nothing then
                        BattlefieldNavigation.TraceRoute

                    else
                        BattlefieldNavigation.PanCamera

                traced : Model
                traced =
                    model
                        |> navigateBattlefield
                            (BattlefieldNavigation.update dragMode navigationMsg)
            in
            case navigationMsg of
                BattlefieldNavigation.MouseReleased _ ->
                    let
                        confirmsRoute : Bool
                        confirmsRoute =
                            (pathPreview model /= Nothing)
                                && BattlefieldNavigation.suppressesClick traced.navigation

                        next : Model
                        next =
                            if confirmsRoute then
                                confirmPath traced

                            else
                                traced
                    in
                    E.withOut next

                BattlefieldNavigation.MouseMoved _ _ ->
                    E.withOut traced

                BattlefieldNavigation.WindowVisibilityChanged _ ->
                    E.withOut traced

        RouteEdgeFrameElapsed elapsedMs ->
            model
                |> panTouchRoute elapsedMs
                |> E.withOut

        UnloadUnitToggled id checked ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.toggleAvailableUnloadCargo
                        model.map
                        model.units
                        (ownPlayerNumber model)
                        model.movementRules
                        (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                        (UnloadCargo.Passenger id)
                        checked
                    )
                |> E.withOut

        UnloadChoicesConfirmed ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.confirmPassengers
                        model.map
                        model.units
                        (ownPlayerNumber model)
                        model.movementRules
                        (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                        model.buildings
                    )
                |> resetMobileTab (selectedUnitId model)
                |> E.withOut

        UnloadSkipped ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.skipUnloading
                        model.map
                        model.units
                        (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                        model.buildings
                    )
                |> resetMobileTab (selectedUnitId model)
                |> E.withOut

        DismountedInfantryClicked id ->
            let
                next : Model
                next =
                    model
                        |> mapCheckedPlanning
                            (OrderPlanning.selectDismountedInfantry model.units id)
                        |> resetMobileTab (selectedUnitId model)
                        |> centerDismountOrder (selectedUnitId model)
            in
            ( next, focusAdjacentOrder identity Nothing next )

        HoldRemainingInfantryClicked ->
            holdRemainingInfantry model
                |> E.withOut

        CancelTruckOrderClicked ->
            cancelPlanningInteraction model
                |> E.withOut

        GroundFreightPickupClicked ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.confirmGroundPickup
                        >> IC.andThen
                            (OrderPlanning.promptDismountedOrders model.map model.units)
                    )
                |> resetMobileTab (selectedUnitId model)
                |> centerDismountOrder (selectedUnitId model)
                |> E.withOut

        LoadCratesClicked id count ->
            case
                ListUtil.find
                    (\unit -> unit.id == id && isOwnUnit model unit)
                    model.units
            of
                Just _ ->
                    model
                        |> mapCheckedPlanning
                            (OrderPlanning.confirmDepotLoading id count
                                >> IC.andThen (OrderPlanning.promptDismountedOrders model.map model.units)
                            )
                        |> resetMobileTab (selectedUnitId model)
                        |> centerDismountOrder (selectedUnitId model)
                        |> E.withOut

                Nothing ->
                    model
                        |> E.withOut

        UnloadCrateToggled index checked ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.toggleAvailableUnloadCargo
                        model.map
                        model.units
                        (ownPlayerNumber model)
                        model.movementRules
                        (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                        (UnloadCargo.Crate index)
                        checked
                    )
                |> E.withOut

        CargoUnitClicked id ->
            model
                |> clearSelection
                |> selectUnit id
                |> E.withOut

        NextUnorderedUnitKeyPressed ->
            model
                |> mapPlanning
                    (OrderPlanning.selectNextUnorderedUnit
                        model.map
                        model.units
                        (ownPlayerNumber model)
                    )
                |> resetMobileTab (selectedUnitId model)
                |> centerDismountOrder (selectedUnitId model)
                |> E.withOut

        OrderMenuMsg orderMsg ->
            model
                |> handleOrderMsg lobbyId orderMsg

        PreviousOrderPressed ->
            ( model, focusAdjacentOrder List.reverse (focusedOrder model) model )

        NextOrderPressed ->
            ( model, focusAdjacentOrder identity (focusedOrder model) model )

        OrderFocusCompleted result ->
            recordFocusResult result model
                |> E.withOut

        DirectionKeyPressed direction ->
            model
                |> saveDirection direction
                |> E.withOut

        PathDirectionKeyPressed direction ->
            model
                |> extendPath direction
                |> E.withOut

        PathEnterPressed ->
            model
                |> confirmPath
                |> E.withOut

        CancelOrderClicked ->
            if orderingFactoryDeployment model then
                model
                    |> cancelFactoryDeployment
                    |> E.withOut

            else
                cancelPlanningInteraction model
                    |> E.withOut

        ClearMoveClicked ->
            model
                |> revokeSelectedOrder
                |> E.withOut

        InspectClicked ->
            model
                |> clearSelection
                |> E.withOut

        InspectorCloseClicked ->
            if orderingFactoryDeployment model then
                model
                    |> cancelFactoryDeployment
                    |> E.withOut

            else
                model
                    |> clearSelection
                    |> E.withOut

        MobileTabClicked tab ->
            { model | mobileTab = tab }
                |> E.withOut

        MobileTabNavigationPressed tab ->
            ( { model | mobileTab = tab }
            , E.focus
                { htmlId = MobileBattlefield.tabHtmlId tab }
                FocusCompleted
            )

        InspectionHelpClicked help ->
            if hasDialog model then
                model
                    |> E.withOut

            else
                { model | inspectionHelp = Just help }
                    |> E.withOut

        InspectionHelpFocusReturned result ->
            recordFocusResult result model
                |> E.withOut

        EscapePressed ->
            if model.inspectionHelp /= Nothing then
                dismissInspectionHelp model

            else if (model.menu /= MenuClosed) || showTurnIntroduction model || orderGuideOpen model then
                model
                    |> dismissDialog

            else if orderingFactoryDeployment model then
                model
                    |> cancelFactoryDeployment
                    |> E.withOut

            else if planningLocked model then
                model
                    |> clearSelection
                    |> E.withOut

            else
                case ( isMobileView model, orderMenuUnit model ) of
                    ( False, Just unit ) ->
                        closeOrderMenu unit.id model

                    _ ->
                        cancelPlanningInteraction model
                            |> E.withOut

        TurnControlsMsg turnControlsMsg ->
            handleTurnControlsMsg lobbyId turnControlsMsg model

        WelcomeBriefingDismissed ->
            { model | welcomeBriefingPending = False }
                |> resumeChatOverlay model.welcomeBriefingPending
                |> E.and
                    (E.setLocalStorage
                        { key = welcomeBriefingPreferenceKey
                        , value = Encode.bool True
                        }
                    )

        DialogDismissed ->
            if model.inspectionHelp /= Nothing then
                dismissInspectionHelp model

            else
                model
                    |> dismissDialog

        SubmissionCancelled ->
            case TurnLifecycle.planning model.currentTurn.phase of
                Just (OrderPlanning.ConfirmingSubmission _) ->
                    dismissDialog model

                _ ->
                    model
                        |> E.withOut

        SubmitKeyPressed ->
            if canSubmitWithKeyboard model then
                requestSubmission lobbyId model

            else
                model
                    |> E.withOut

        SubmissionConfirmed ->
            confirmSubmission lobbyId model

        SkipUnplannedUnitsWarningChanged skip ->
            ( { model | skipUnplannedUnitsWarning = skip }
            , E.setLocalStorage
                { key = unplannedUnitsWarningPreferenceKey
                , value = Encode.bool skip
                }
            )

        SubmitResponseReceived turnNumber result ->
            handleSessionResponse model
                result
                (always (receiveSubmission lobbyId turnNumber model))

        CurrentTurnMsg turnMsg ->
            handleCurrentTurnMsg lobbyId turnMsg model

        PollStatusResponseReceived activitySequence result ->
            handleSessionResponse model
                result
                (receivePollStatus lobbyId activitySequence model)

        PollResponseReceived result ->
            handleSessionResponse model
                result
                (always (receiveSnapshot lobbyId model))

        AnimationTimerElapsed _ ->
            let
                collisionHeld : Bool
                collisionHeld =
                    playback model
                        |> Maybe.map TurnPlayback.collisionInProgress
                        |> Maybe.withDefault False
            in
            if deathInFocus model || combatEncounter model /= Nothing || collisionHeld then
                model
                    |> E.withOut

            else
                { model | frame = AnimationFrame.next model.frame }
                    |> E.withOut

        TurnIntroductionMsg introMsg ->
            handleTurnIntroductionMsg introMsg model

        UnitDeathMsg lossMsg ->
            handleUnitDeathMsg lossMsg model

        CombatTheaterMsg panelMsg ->
            handleCombatTheaterMsg panelMsg model

        LossDialogOpened htmlId ->
            case unitLoss model of
                Just loss ->
                    if UnitDeath.dialogHtmlId loss == htmlId then
                        model
                            |> mapShared
                                (Shared.maybeAddError
                                    (PlaybackPresentation.lossError (Matchup.players model.matchup) (Just loss))
                                )
                            |> E.withOut

                    else
                        E.withOut model

                Nothing ->
                    E.withOut model


handleBattlefieldMsg : Battlefield.Msg -> Model -> Model
handleBattlefieldMsg msg model =
    case msg of
        Battlefield.PanLeftClicked ->
            model
                |> navigateBattlefield BattlefieldNavigation.panLeft

        Battlefield.PanRightClicked ->
            model
                |> navigateBattlefield BattlefieldNavigation.panRight

        Battlefield.PanUpClicked ->
            model
                |> navigateBattlefield BattlefieldNavigation.panUp

        Battlefield.PanDownClicked ->
            model
                |> navigateBattlefield BattlefieldNavigation.panDown

        Battlefield.ZoomInClicked ->
            model
                |> navigateBattlefield BattlefieldNavigation.zoomIn

        Battlefield.ZoomOutClicked ->
            model
                |> navigateBattlefield BattlefieldNavigation.zoomOut

        Battlefield.ResetViewClicked ->
            model
                |> navigateBattlefield BattlefieldNavigation.resetViewport

        Battlefield.RotationChoicesMsg rotationMsg ->
            case rotationMsg of
                RotationChoices.MouseMovedOverDirection direction ->
                    previewDirection direction model

                RotationChoices.FocusedDirection direction ->
                    previewDirection direction model

                RotationChoices.DirectionActivationKeyPressed direction ->
                    saveDirection direction model

                RotationChoices.ClickedDirection direction ->
                    if BattlefieldNavigation.suppressesClick model.navigation then
                        model

                    else
                        saveDirection direction model

        Battlefield.ClickedUnit id click ->
            if suppressesBattlefieldClick click model then
                model

            else
                selectUnit id model

        Battlefield.PressedEnterOnUnit id ->
            let
                confirmsSelectedUnitPreview : Bool
                confirmsSelectedUnitPreview =
                    (pathPreview model /= Nothing)
                        && (Maybe.map .id (selectedUnit model) == Just id)
            in
            if confirmsSelectedUnitPreview then
                confirmPath model

            else
                selectUnit id model

        Battlefield.PressedSpaceOnUnit id ->
            model
                |> selectUnit id

        Battlefield.MouseOverUnit id ->
            previewUnit id model

        Battlefield.ClickedDepot position click ->
            if suppressesBattlefieldClick click model then
                model

            else
                selectTile position model

        Battlefield.PressedEnterOnDepot position ->
            model
                |> selectTile position

        Battlefield.PressedSpaceOnDepot position ->
            model
                |> selectTile position

        Battlefield.MouseOverDepot position ->
            if planningLocked model then
                model

            else
                previewTile position model

        Battlefield.ClickedDepotStock position click ->
            if suppressesBattlefieldClick click model then
                model

            else
                selectDepotStock position model

        Battlefield.PressedEnterOnDepotStock position ->
            selectDepotStock position model

        Battlefield.PressedSpaceOnDepotStock position ->
            selectDepotStock position model

        Battlefield.ClickedTile position click ->
            if suppressesBattlefieldClick click model then
                model

            else
                selectTile position model

        Battlefield.PressedEnterOnTile position ->
            model
                |> selectTile position

        Battlefield.PressedSpaceOnTile position ->
            model
                |> selectTile position

        Battlefield.FocusedBoardUnit id ->
            if choosingIndirectFire model then
                previewUnit id model

            else
                model

        Battlefield.FocusedBoardTile position ->
            if choosingIndirectFire model then
                previewTile position model

            else
                model

        Battlefield.TargetPreviewLeft ->
            mapPlanning OrderPlanning.clearTargetPreview model

        Battlefield.MouseOverTile position ->
            if planningLocked model then
                model

            else
                previewTile position model

        Battlefield.TouchInputReceived input ->
            handleBattlefieldTouch input model

        Battlefield.PointerPressed point ->
            model
                |> navigateBattlefield (BattlefieldNavigation.press point)

        Battlefield.WheelScrolled anchor delta ->
            model
                |> navigateBattlefield
                    (BattlefieldNavigation.scroll anchor delta)

        Battlefield.HomePressed ->
            model
                |> navigateBattlefield BattlefieldNavigation.resetViewport


handleBattlefieldTouch : BattlefieldNavigation.TouchInput -> Model -> Model
handleBattlefieldTouch input model =
    let
        mode : BattlefieldNavigation.DragMode
        mode =
            if pathPreview model /= Nothing then
                BattlefieldNavigation.TraceRoute

            else
                BattlefieldNavigation.PanCamera

        touched : BattlefieldNavigation.TouchUpdate
        touched =
            BattlefieldNavigation.touchWithRoute mode input model.navigation

        next : Model
        next =
            navigateBattlefield (always touched.navigation) model

        traceContact : BattlefieldNavigation.TouchRoute -> Model -> Model
        traceContact contact =
            case contact of
                BattlefieldNavigation.TraceAt point ->
                    applyTouchRoute previewTile point

                BattlefieldNavigation.ReleaseAt point ->
                    applyTouchRoute selectTile point
    in
    List.foldl traceContact next touched.route


relativeTouchPoint : BattlefieldViewport -> Point -> Point
relativeTouchPoint viewport point =
    { x = point.x - viewport.origin.x
    , y = point.y - viewport.origin.y
    }


touchRouteCoordinate :
    Model
    -> BattlefieldViewport
    -> Point
    -> Maybe Coordinate
touchRouteCoordinate model viewport contact =
    let
        point : Point
        point =
            relativeTouchPoint viewport contact

        visibleRight : Float
        visibleRight =
            viewport.camera.size.x / 2 - viewport.mobileRailInset
    in
    if point.x < visibleRight then
        Camera.coordinateAt
            Battlefield.projection
            viewport.camera.size
            model.map
            (BattlefieldNavigation.camera model.navigation)
            point

    else
        Nothing


applyTouchRoute :
    (Coordinate -> Model -> Model)
    -> Point
    -> Model
    -> Model
applyTouchRoute action point model =
    case ( pathPreview model, model.battlefieldViewport ) of
        ( Just _, Just viewport ) ->
            touchRouteCoordinate model viewport point
                |> Maybe.map (\position -> action position model)
                |> Maybe.withDefault model

        _ ->
            model


routeEdgePan :
    Model
    ->
        Maybe
            { contact : Point
            , viewport : BattlefieldViewport
            , pan : Camera.EdgePan
            }
routeEdgePan model =
    case ( BattlefieldNavigation.tracingTouch model.navigation, model.battlefieldViewport ) of
        ( Just contact, Just viewport ) ->
            let
                canPan : Bool
                canPan =
                    isMobileView model
                        && (pathPreview model /= Nothing)
                        && not (hasDialog model)

                fullSurface : Camera.Viewport
                fullSurface =
                    viewport.camera
            in
            if canPan then
                Camera.edgePan
                    Battlefield.projection
                    { fullSurface | rightInset = viewport.mobileRailInset }
                    model.map
                    (BattlefieldNavigation.camera model.navigation)
                    (relativeTouchPoint viewport contact)
                    |> Maybe.map (\pan -> { contact = contact, viewport = viewport, pan = pan })

            else
                Nothing

        _ ->
            Nothing


panTouchRoute : Float -> Model -> Model
panTouchRoute elapsedMs model =
    case routeEdgePan model of
        Just { contact, viewport, pan } ->
            let
                offset : Point
                offset =
                    Camera.advanceEdgePan elapsedMs
                        pan
                        (BattlefieldNavigation.camera model.navigation)

                next : Model
                next =
                    navigateBattlefield (BattlefieldNavigation.setOffset offset) model

                previousTile : Maybe Coordinate
                previousTile =
                    touchRouteCoordinate model viewport contact
            in
            case touchRouteCoordinate next viewport contact of
                Just tile ->
                    if previousTile == Just tile then
                        next

                    else
                        previewTile tile next

                Nothing ->
                    next

        Nothing ->
            model


handleScreenSize : ScreenSize -> Model -> ( Model, Eff Msg )
handleScreenSize screenSize model =
    if screenSize == model.shared.screenSize then
        E.withOut model

    else
        let
            usesMobileLayout : ScreenSize -> Bool
            usesMobileLayout =
                ScreenSize.usesMobileLayout model.shared.operatingSystem

            mobile : Bool
            mobile =
                usesMobileLayout screenSize

            layoutChanged : Bool
            layoutChanged =
                usesMobileLayout model.shared.screenSize /= mobile
        in
        if layoutChanged then
            let
                maxZoom : Float
                maxZoom =
                    maxBattlefieldZoom mobile model.map
            in
            ( model
                |> mapCurrentTurn
                    (CurrentTurn.mapPhase (limitPlaybackZoom maxZoom))
                |> mapNavigation (BattlefieldNavigation.setMaxZoom maxZoom)
                |> mapShared (Shared.setScreenSize screenSize)
            , E.batch
                [ measureWorkspace
                , scrollChatHistory
                    { fullHistory = mobile || not (sessionIsAvailable model)
                    , devPanelOpen = model.shared.devPanelOpen
                    }
                    model.chat
                ]
            )

        else
            ( mapShared (Shared.setScreenSize screenSize) model
            , measureWorkspace
            )


handleTurnIntroductionMsg : TurnIntroduction.Msg -> Model -> ( Model, Eff Msg )
handleTurnIntroductionMsg introMsg model =
    case introMsg of
        TurnIntroduction.BeginClicked ->
            acknowledgeTurnIntroduction model

        TurnIntroduction.ReplayClicked ->
            if showTurnIntroduction model then
                case CurrentTurn.replay model.currentTurn of
                    Just replay ->
                        model
                            |> setCurrentTurn replay.currentTurn
                            |> resetMobileTab (selectedUnitId model)
                            |> applyPlaybackFrame
                                { phase = replay.currentTurn.phase, frame = replay.frame }
                            |> startPlayback
                            |> E.andThen (resumeChatOverlay True)

                    Nothing ->
                        model
                            |> E.withOut

            else
                model
                    |> E.withOut

        TurnIntroduction.BattlefieldViewClicked ->
            acknowledgeTurnIntroduction model

        TurnIntroduction.MatchMakingClicked ->
            let
                canReturnToMatchMaking : Bool
                canReturnToMatchMaking =
                    (model.origin == GameOrigin.MatchMaking)
                        && (model.currentTurn.outcome /= Nothing)
            in
            if canReturnToMatchMaking then
                ( model
                , Route.navigate model.shared.deployment Route.MatchMaking
                )

            else
                E.withOut model

        TurnIntroduction.FeedbackClicked ->
            let
                canGiveFeedback : Bool
                canGiveFeedback =
                    (model.currentTurn.outcome /= Nothing)
                        && showTurnIntroduction model
                        && (model.menu == MenuClosed)
            in
            if canGiveFeedback then
                ( model |> setMenu FeedbackMenu
                , E.focus { htmlId = FeedbackView.inputHtmlId } FocusCompleted
                )

            else
                model
                    |> E.withOut

        TurnIntroduction.SkipDialogsChanged skip ->
            model
                |> acknowledgeTurnIntroduction
                |> Tuple.mapFirst (setSkipTurnIntroduction skip)
                |> E.and (rememberTurnIntroductionPreference skip)


handleUnitDeathMsg : UnitDeath.Msg -> Model -> ( Model, Eff Msg )
handleUnitDeathMsg lossMsg model =
    case lossMsg of
        UnitDeath.ContinueClicked unitId ->
            model
                |> mapCurrentTurn
                    (CurrentTurn.mapPhase
                        (TurnLifecycle.acknowledgeLoss unitId)
                    )
                |> presentPlaybackTransition 0 model.currentTurn.phase

        UnitDeath.SkipDialogsChanged skip ->
            ( { model | skipUnitLossDialogs = skip }
            , rememberPlaybackPreference PlaybackPresentation.SkipLossDialogs skip
            )


handleCombatTheaterMsg : CombatTheater.Msg -> Model -> ( Model, Eff Msg )
handleCombatTheaterMsg panelMsg model =
    case panelMsg of
        CombatTheater.AutomaticallyCloseChanged automaticallyClose ->
            ( { model | automaticallyCloseCombatTheater = automaticallyClose }
            , rememberPlaybackPreference PlaybackPresentation.AutomaticallyCloseCombat automaticallyClose
            )

        CombatTheater.ContinueClicked ->
            continueCombat model
                |> presentPlaybackTransition 0 model.currentTurn.phase

        CombatTheater.SeeMapPressed ->
            setCombatMapView TurnPlayback.SeeingMap model
                |> E.withOut

        CombatTheater.SeeMapReleased ->
            setCombatMapView TurnPlayback.CardVisible model
                |> E.withOut


handleChatMsg :
    LobbyId
    -> GameChat.Msg
    -> Model
    -> ( Model, Eff Msg )
handleChatMsg lobbyId msg model =
    case msg of
        GameChat.ViewEvent chatMsg ->
            handleChatViewMsg lobbyId chatMsg model

        GameChat.OpenShortcutPressed ->
            openChat model

        GameChat.PollElapsed _ ->
            pollChat lobbyId model

        GameChat.PollReceived result ->
            handleSessionResponse model
                result
                (always (receiveChatPoll model))

        GameChat.SendReceived submission result ->
            handleSessionResponse model
                result
                (always (receiveChatSend submission model))

        GameChat.ScrollCompleted result ->
            case result of
                Err error ->
                    let
                        shouldReportError : Bool
                        shouldReportError =
                            chatHistoryVisible (fullChatHistory model) model.chat
                                && not model.shared.devPanelOpen
                    in
                    if shouldReportError then
                        model
                            |> mapShared
                                (Shared.addError
                                    (Error.ElementScrollFailed error)
                                )
                            |> E.withOut

                    else
                        model
                            |> E.withOut

                Ok () ->
                    model
                        |> E.withOut

        GameChat.OverlayExpired version ->
            if showTurnIntroduction model then
                model
                    |> E.withOut

            else
                model
                    |> mapChat (Chat.expire version)
                    |> E.withOut


handleChatViewMsg :
    LobbyId
    -> ChatView.Msg
    -> Model
    -> ( Model, Eff Msg )
handleChatViewMsg lobbyId msg model =
    case msg of
        ChatView.CloseClicked ->
            ( model
                |> mapChat Chat.close
            , E.focus { htmlId = Battlefield.htmlId } FocusCompleted
            )

        ChatView.TextChanged text ->
            model
                |> mapChat (Chat.edit text)
                |> E.withOut

        ChatView.HistoryScrolled position ->
            model
                |> mapChat (Chat.scrollHistory position)
                |> E.withOut

        ChatView.DialogOpened ->
            let
                newChat : Chat.Model
                newChat =
                    Chat.historyOpened model.chat
            in
            ( model
                |> setChat newChat
            , scrollChatHistory
                { fullHistory = fullChatHistory model
                , devPanelOpen = model.shared.devPanelOpen
                }
                newChat
            )

        ChatView.HistoryClicked ->
            let
                newChat : Chat.Model
                newChat =
                    Chat.toggleHistory model.chat
            in
            ( model
                |> setChat newChat
            , scrollChatHistory
                { fullHistory = fullChatHistory model
                , devPanelOpen = model.shared.devPanelOpen
                }
                newChat
            )

        ChatView.SendPressed ->
            sendChat lobbyId model

        ChatView.RetrySendPressed ->
            model
                |> mapChat Chat.open
                |> sendChat lobbyId

        ChatView.RetryUpdatesPressed ->
            pollChat lobbyId model

        ChatView.DismissErrorClicked ->
            let
                focusHtmlId : String
                focusHtmlId =
                    if Chat.isOpen model.chat then
                        ChatView.inputHtmlId

                    else
                        Battlefield.htmlId
            in
            ( model
                |> mapChat Chat.dismissErrors
            , E.focus { htmlId = focusHtmlId } FocusCompleted
            )


handleFeedbackMsg :
    FeedbackView.Msg
    -> Model
    -> ( Model, Eff Msg )
handleFeedbackMsg feedbackMsg model =
    case feedbackMsg of
        FeedbackView.TextChanged text ->
            model
                |> mapFeedback (Feedback.edit text)
                |> E.withOut

        FeedbackView.CloseClicked ->
            let
                focusHtmlId : String
                focusHtmlId =
                    if showTurnIntroduction model then
                        TurnIntroduction.feedbackButtonHtmlId

                    else
                        GameMenu.buttonHtmlId
            in
            ( model |> setMenu MenuClosed
            , E.focus { htmlId = focusHtmlId } FocusCompleted
            )

        FeedbackView.SubmitClicked ->
            let
                ( id, seed ) =
                    Random.step
                        Feedback.requestId
                        model.shared.seed
            in
            case Feedback.beginSubmission id model.feedback of
                Just pending ->
                    ( model
                        |> mapShared (Shared.setSeed seed)
                        |> setFeedback pending
                    , E.request
                        (FeedbackResponseReceived id)
                        (Feedback.request pending)
                    )

                Nothing ->
                    ( model, E.none )


canNavigateFromMainMenu : Model -> Bool
canNavigateFromMainMenu model =
    (model.menu == MainMenu) && (pendingResignation model == Nothing)


handleGameMenuMsg : LobbyId -> GameMenu.Msg -> Model -> ( Model, Eff Msg )
handleGameMenuMsg lobbyId msg model =
    case msg of
        GameMenu.ChatClicked ->
            openChat model

        GameMenu.OpenClicked ->
            if canOpenDialog model then
                ( model
                    |> setMenu MainMenu
                , E.none
                )

            else
                model
                    |> E.withOut

        GameMenu.FeedbackClicked ->
            if canNavigateFromMainMenu model then
                ( model |> setMenu FeedbackMenu
                , E.focus { htmlId = FeedbackView.inputHtmlId } FocusCompleted
                )

            else
                ( model, E.none )

        GameMenu.AboutClicked ->
            if canNavigateFromMainMenu model then
                ( model
                    |> setMenu AboutMenu
                , E.focus
                    { htmlId = About.htmlId ++ "-title" }
                    (GameMenu.FocusReturned >> GameMenuMsg)
                )

            else
                model
                    |> E.withOut

        GameMenu.SettingsClicked ->
            if canNavigateFromMainMenu model then
                ( model
                    |> setMenu (SettingsMenu Settings.Dialogs)
                , E.focus { htmlId = Settings.dialogHtmlId ++ "-title" } FocusCompleted
                )

            else
                model
                    |> E.withOut

        GameMenu.DevPanelClicked ->
            if model.menu == MainMenu then
                model
                    |> mapShared (Shared.setDevPanelOpen True)
                    |> E.withOut

            else
                E.withOut model

        GameMenu.CloseClicked ->
            let
                returnHtmlId : String
                returnHtmlId =
                    if model.menu == MobileOrdersHelp then
                        MobileBattlefield.ordersHelpButtonHtmlId

                    else
                        GameMenu.buttonHtmlId
            in
            ( model
                |> setMenu MenuClosed
            , E.focus
                { htmlId = returnHtmlId }
                (GameMenu.FocusReturned >> GameMenuMsg)
            )

        GameMenu.ResignationConfirmed ->
            case model.menu of
                ConfirmingResignation destination ->
                    resignGame lobbyId destination model

                _ ->
                    model
                        |> E.withOut

        GameMenu.ResignationCanceled ->
            case model.menu of
                ConfirmingResignation destination ->
                    case destination of
                        RemainInGame ->
                            ( model
                                |> setMenu MenuClosed
                            , E.focus { htmlId = TurnControls.surrenderButtonHtmlId } FocusCompleted
                            )

                        GoHome ->
                            ( model
                                |> setMenu MainMenu
                            , E.focus
                                { htmlId = GameMenu.closeButtonHtmlId }
                                (GameMenu.FocusReturned >> GameMenuMsg)
                            )

                _ ->
                    model
                        |> E.withOut

        GameMenu.HomeClicked ->
            if not (canNavigateFromMainMenu model) then
                model
                    |> E.withOut

            else if not (gameInProgress model) then
                ( model, Route.navigate model.shared.deployment Route.Home )

            else
                requestResignation GoHome model

        GameMenu.FocusReturned result ->
            recordFocusResult result model
                |> E.withOut


handleSettingsMsg : Settings.Msg -> Model -> ( Model, Eff Msg )
handleSettingsMsg msg model =
    case msg of
        Settings.CloseClicked ->
            ( model
                |> setMenu MenuClosed
            , E.focus { htmlId = GameMenu.buttonHtmlId } FocusCompleted
            )

        Settings.TabClicked tab ->
            ( model
                |> setMenu (SettingsMenu tab)
            , E.none
            )

        Settings.TabNavigationPressed tab ->
            ( model
                |> setMenu (SettingsMenu tab)
            , E.focus { htmlId = Settings.tabHtmlId tab } FocusCompleted
            )

        Settings.SkipIntroductionChanged skip ->
            model
                |> setSkipTurnIntroduction skip
                |> resumeChatOverlay (showTurnIntroduction model)
                |> E.and (rememberTurnIntroductionPreference skip)

        Settings.SkipLossesChanged skip ->
            ( { model | skipUnitLossDialogs = skip }
            , rememberPlaybackPreference PlaybackPresentation.SkipLossDialogs skip
            )

        Settings.SkipOrdersWarningChanged skip ->
            ( { model | skipUnplannedUnitsWarning = skip }
            , E.setLocalStorage
                { key = unplannedUnitsWarningPreferenceKey
                , value = Encode.bool skip
                }
            )

        Settings.MuteChanged muted ->
            let
                mute : Audio.MuteState
                mute =
                    if muted then
                        Audio.Muted

                    else
                        Audio.Unmuted
            in
            ( mapShared (Shared.setAudioMute mute) model
            , E.batch
                [ E.audio (Audio.SetMute mute)
                , E.setLocalStorage (Audio.encodeMutePreference mute)
                ]
            )

        Settings.VolumeChanged channel volume ->
            let
                volumes : Audio.Volumes
                volumes =
                    Audio.setChannelVolume channel volume model.shared.audioVolumes
            in
            ( mapShared (Shared.setAudioVolumes volumes) model
            , E.batch
                [ E.audio (Audio.SetVolumes volumes)
                , E.setLocalStorage (Audio.encodeVolumesPreference volumes)
                ]
            )


handleTurnControlsMsg : LobbyId -> TurnControls.Msg -> Model -> ( Model, Eff Msg )
handleTurnControlsMsg lobbyId msg model =
    case msg of
        TurnControls.SubmitClicked ->
            requestSubmission lobbyId model

        TurnControls.SurrenderClicked ->
            requestResignation RemainInGame model


handleCurrentTurnMsg : LobbyId -> CurrentTurn.Msg -> Model -> ( Model, Eff Msg )
handleCurrentTurnMsg lobbyId msg model =
    let
        currentTurn : CurrentTurn.Model
        currentTurn =
            model.currentTurn
    in
    case msg of
        CurrentTurn.PollTimerElapsed ->
            refreshTurn lobbyId model

        CurrentTurn.GotPlaybackPresentationMsg playbackMsg ->
            case playbackMsg of
                PlaybackPresentation.FrameElapsed delta ->
                    advancePlayback delta model

                PlaybackPresentation.CombatEnterReleased ->
                    if canContinueCombatWithEnter model then
                        model
                            |> setCombatEnterHeld False
                            |> continueCombat
                            |> presentPlaybackTransition 0 currentTurn.phase

                    else
                        model
                            |> setCombatEnterHeld False
                            |> E.withOut

                PlaybackPresentation.CombatSeeMapReleased ->
                    setCombatMapView TurnPlayback.CardVisible model
                        |> E.withOut


handleOrderMsg :
    LobbyId
    -> OrderMenu.Msg
    -> Model
    -> ( Model, Eff Msg )
handleOrderMsg lobbyId orderMsg model =
    case orderMsg of
        OrderMenu.InfoClicked ->
            if hasDialog model then
                model
                    |> E.withOut

            else if isMobileView model then
                model
                    |> setMenu MobileOrdersHelp
                    |> E.withOut

            else
                model
                    |> mapPlanning
                        (OrderPlanning.openOrderGuide
                            model.map
                            model.units
                            (ownPlayerNumber model)
                        )
                    |> E.withOut

        OrderMenu.CancelClicked ->
            case orderMenuUnit model of
                Just unit ->
                    closeOrderMenu unit.id model

                Nothing ->
                    model
                        |> E.withOut

        OrderMenu.OrderFocused order ->
            model
                |> focusOrder order
                |> E.withOut

        OrderMenu.OrderPicked unitId order ->
            let
                activeMenu : Maybe UnitId
                activeMenu =
                    TurnLifecycle.planning model.currentTurn.phase
                        |> Maybe.andThen OrderPlanning.orderMenuUnitId

                canPickOrder : Bool
                canPickOrder =
                    (activeMenu == Just unitId)
                        && not (planningLocked model)
                        && not (hasDialog model)
            in
            if canPickOrder then
                model
                    |> applyOrder order
                    |> recordPlayerActivity lobbyId
                    |> E.and (E.audio (orderPickAudio order))

            else
                E.withOut model

        OrderMenu.ArrowedUpOrderMenu current ->
            ( model
            , focusAdjacentOrder List.reverse (Just current) model
            )

        OrderMenu.ArrowedDownOrderMenu current ->
            ( model
            , focusAdjacentOrder identity (Just current) model
            )


orderPickAudio : UnitOrder.Order -> Audio.Event
orderPickAudio order =
    case order of
        UnitOrder.StandGround ->
            Audio.affirm

        UnitOrder.HoldPosition ->
            Audio.confirm

        UnitOrder.Move ->
            Audio.affirm

        UnitOrder.AttackMove ->
            Audio.affirm

        UnitOrder.IndirectFire ->
            Audio.affirm

        UnitOrder.Sabotage ->
            Audio.confirm

        UnitOrder.DigIn ->
            Audio.confirm

        UnitOrder.Ambush ->
            Audio.affirm


recordUserInteraction : LobbyId -> Msg -> Model -> ( Model, Eff Msg )
recordUserInteraction lobbyId msg model =
    if isUserInteraction msg then
        recordPlayerActivity lobbyId model

    else
        E.withOut model


recordPlayerActivity : LobbyId -> Model -> ( Model, Eff Msg )
recordPlayerActivity lobbyId model =
    if gameInProgress model then
        model
            |> mapAvailableSession
                (\session -> { session | inactivity = Inactivity.recordInteraction session.inactivity })
            |> renewInactivityTimer lobbyId model.shared.now

    else
        E.withOut model


{-| Classify the player input that renews the inactivity clock.
-}
isUserInteraction : Msg -> Bool
isUserInteraction msg =
    case msg of
        InspectedFactoryClicked _ ->
            True

        FactoryMsg FactoryDialog.Opened ->
            False

        FactoryMsg _ ->
            True

        StillHereClicked ->
            True

        FeedbackMsg _ ->
            True

        ChatMsg chatMsg ->
            GameChat.isUserInteraction chatMsg

        BattlefieldMsg battlefieldMsg ->
            battlefieldMsgCountsAsInteraction battlefieldMsg

        BattlefieldNavigationMsg (BattlefieldNavigation.MouseReleased _) ->
            True

        OrderMenuMsg OrderMenu.InfoClicked ->
            True

        OrderMenuMsg OrderMenu.CancelClicked ->
            True

        OrderMenuMsg (OrderMenu.OrderPicked _ _) ->
            False

        OrderMenuMsg (OrderMenu.ArrowedUpOrderMenu _) ->
            True

        OrderMenuMsg (OrderMenu.ArrowedDownOrderMenu _) ->
            True

        GameMenuMsg GameMenu.ChatClicked ->
            True

        GameMenuMsg GameMenu.OpenClicked ->
            True

        GameMenuMsg GameMenu.FeedbackClicked ->
            True

        GameMenuMsg GameMenu.AboutClicked ->
            True

        GameMenuMsg GameMenu.SettingsClicked ->
            True

        GameMenuMsg GameMenu.DevPanelClicked ->
            True

        GameMenuMsg GameMenu.CloseClicked ->
            True

        GameMenuMsg GameMenu.ResignationConfirmed ->
            True

        GameMenuMsg GameMenu.ResignationCanceled ->
            True

        GameMenuMsg GameMenu.HomeClicked ->
            True

        SettingsMsg _ ->
            True

        PreviousOrderPressed ->
            True

        NextOrderPressed ->
            True

        PanLeftKeyPressed ->
            True

        PanRightKeyPressed ->
            True

        PanUpKeyPressed ->
            True

        PanDownKeyPressed ->
            True

        ZoomInKeyPressed ->
            True

        ZoomOutKeyPressed ->
            True

        TurnIntroductionMsg _ ->
            True

        UnitDeathMsg _ ->
            True

        CombatTheaterMsg _ ->
            True

        DirectionKeyPressed _ ->
            True

        PathDirectionKeyPressed _ ->
            True

        PathEnterPressed ->
            True

        NextUnorderedUnitKeyPressed ->
            True

        ClearMoveClicked ->
            True

        CancelOrderClicked ->
            True

        CargoUnitClicked _ ->
            True

        LoadCratesClicked _ _ ->
            True

        GroundFreightPickupClicked ->
            True

        UnloadCrateToggled _ _ ->
            True

        UnloadUnitToggled _ _ ->
            True

        UnloadChoicesConfirmed ->
            True

        UnloadSkipped ->
            True

        DismountedInfantryClicked _ ->
            True

        HoldRemainingInfantryClicked ->
            True

        CancelTruckOrderClicked ->
            True

        InspectClicked ->
            True

        InspectorCloseClicked ->
            True

        MobileTabClicked _ ->
            True

        MobileTabNavigationPressed _ ->
            True

        InspectionHelpClicked _ ->
            True

        EscapePressed ->
            True

        WelcomeBriefingDismissed ->
            True

        DialogDismissed ->
            True

        SubmissionCancelled ->
            True

        SubmissionConfirmed ->
            True

        SubmitKeyPressed ->
            True

        SkipUnplannedUnitsWarningChanged _ ->
            True

        TurnControlsMsg _ ->
            True

        RequestRetryClicked ->
            True

        RequestErrorDismissed ->
            True

        CurrentTurnMsg (CurrentTurn.GotPlaybackPresentationMsg PlaybackPresentation.CombatEnterReleased) ->
            True

        _ ->
            False


battlefieldMsgCountsAsInteraction : Battlefield.Msg -> Bool
battlefieldMsgCountsAsInteraction msg =
    case msg of
        Battlefield.PanLeftClicked ->
            True

        Battlefield.PanRightClicked ->
            True

        Battlefield.PanUpClicked ->
            True

        Battlefield.PanDownClicked ->
            True

        Battlefield.ZoomInClicked ->
            True

        Battlefield.ZoomOutClicked ->
            True

        Battlefield.ResetViewClicked ->
            True

        Battlefield.RotationChoicesMsg rotationMsg ->
            case rotationMsg of
                RotationChoices.MouseMovedOverDirection _ ->
                    False

                RotationChoices.FocusedDirection _ ->
                    False

                RotationChoices.ClickedDirection _ ->
                    True

                RotationChoices.DirectionActivationKeyPressed _ ->
                    True

        Battlefield.ClickedUnit _ _ ->
            True

        Battlefield.PressedEnterOnUnit _ ->
            True

        Battlefield.PressedSpaceOnUnit _ ->
            True

        Battlefield.MouseOverUnit _ ->
            False

        Battlefield.ClickedDepot _ _ ->
            True

        Battlefield.PressedEnterOnDepot _ ->
            True

        Battlefield.PressedSpaceOnDepot _ ->
            True

        Battlefield.MouseOverDepot _ ->
            False

        Battlefield.ClickedDepotStock _ _ ->
            True

        Battlefield.PressedEnterOnDepotStock _ ->
            True

        Battlefield.PressedSpaceOnDepotStock _ ->
            True

        Battlefield.ClickedTile _ _ ->
            True

        Battlefield.PressedEnterOnTile _ ->
            True

        Battlefield.PressedSpaceOnTile _ ->
            True

        Battlefield.FocusedBoardUnit _ ->
            False

        Battlefield.FocusedBoardTile _ ->
            False

        Battlefield.TargetPreviewLeft ->
            False

        Battlefield.MouseOverTile _ ->
            False

        Battlefield.PointerPressed _ ->
            True

        Battlefield.TouchInputReceived _ ->
            True

        Battlefield.WheelScrolled _ _ ->
            True

        Battlefield.HomePressed ->
            True



----------------------------------------------------------------
-- AUDIO --
----------------------------------------------------------------


{-| Classify message intent for UI feedback. Continuous input and background
work stay silent; focus and release notifications do not duplicate an action cue.
Clicks ignored after panning also stay silent.
-}
playAudio : Msg -> Model -> Audio.Event
playAudio msg model =
    case msg of
        InspectedFactoryClicked _ ->
            Audio.affirm

        FactoryMsg factoryMsg ->
            case factoryMsg of
                FactoryDialog.Opened ->
                    Audio.none

                FactoryDialog.Closed ->
                    Audio.cancel

                _ ->
                    Audio.affirm

        CombatEnterPressed ->
            Audio.none

        StillHereClicked ->
            Audio.confirm

        InactivityWakeElapsed _ ->
            Audio.none

        InactivityWakeTimeReceived _ _ ->
            Audio.none

        InactivityRenewalResponseReceived _ _ ->
            Audio.none

        WindowResized _ ->
            Audio.none

        GotWindowSizeMeasurement _ ->
            Audio.none

        ChatMsg _ ->
            Audio.none

        BattlefieldSizeReceived _ ->
            Audio.none

        ControlsSizeReceived _ _ ->
            Audio.none

        InspectorSizeReceived _ _ ->
            Audio.none

        CameraReturnFinished ->
            Audio.none

        RouteEdgeFrameElapsed _ ->
            Audio.none

        BattlefieldMsg battlefieldMsg ->
            case battlefieldMsg of
                Battlefield.PanLeftClicked ->
                    Audio.affirm

                Battlefield.PanRightClicked ->
                    Audio.affirm

                Battlefield.PanUpClicked ->
                    Audio.affirm

                Battlefield.PanDownClicked ->
                    Audio.affirm

                Battlefield.ZoomInClicked ->
                    Audio.affirm

                Battlefield.ZoomOutClicked ->
                    Audio.affirm

                Battlefield.ResetViewClicked ->
                    Audio.affirm

                Battlefield.RotationChoicesMsg rotationMsg ->
                    case rotationMsg of
                        RotationChoices.MouseMovedOverDirection _ ->
                            Audio.none

                        RotationChoices.FocusedDirection _ ->
                            Audio.none

                        RotationChoices.ClickedDirection _ ->
                            if BattlefieldNavigation.suppressesClick model.navigation then
                                Audio.none

                            else
                                Audio.confirm

                        RotationChoices.DirectionActivationKeyPressed _ ->
                            Audio.confirm

                Battlefield.ClickedUnit _ click ->
                    battlefieldClickAudio click model

                Battlefield.PressedEnterOnUnit _ ->
                    Audio.affirm

                Battlefield.PressedSpaceOnUnit _ ->
                    Audio.affirm

                Battlefield.MouseOverUnit _ ->
                    Audio.none

                Battlefield.ClickedDepot _ click ->
                    battlefieldClickAudio click model

                Battlefield.PressedEnterOnDepot _ ->
                    Audio.affirm

                Battlefield.PressedSpaceOnDepot _ ->
                    Audio.affirm

                Battlefield.MouseOverDepot _ ->
                    Audio.none

                Battlefield.ClickedDepotStock _ click ->
                    battlefieldClickAudio click model

                Battlefield.PressedEnterOnDepotStock _ ->
                    Audio.affirm

                Battlefield.PressedSpaceOnDepotStock _ ->
                    Audio.affirm

                Battlefield.ClickedTile _ click ->
                    battlefieldClickAudio click model

                Battlefield.PressedEnterOnTile _ ->
                    Audio.affirm

                Battlefield.PressedSpaceOnTile _ ->
                    Audio.affirm

                Battlefield.FocusedBoardUnit _ ->
                    Audio.none

                Battlefield.FocusedBoardTile _ ->
                    Audio.none

                Battlefield.TargetPreviewLeft ->
                    Audio.none

                Battlefield.MouseOverTile _ ->
                    Audio.none

                Battlefield.TouchInputReceived _ ->
                    Audio.none

                Battlefield.PointerPressed _ ->
                    Audio.none

                Battlefield.WheelScrolled _ _ ->
                    Audio.none

                Battlefield.HomePressed ->
                    Audio.affirm

        BattlefieldNavigationMsg navigationMsg ->
            case navigationMsg of
                BattlefieldNavigation.MouseMoved _ _ ->
                    Audio.none

                BattlefieldNavigation.MouseReleased _ ->
                    Audio.none

                BattlefieldNavigation.WindowVisibilityChanged _ ->
                    Audio.none

        OrderMenuMsg orderMsg ->
            case orderMsg of
                OrderMenu.InfoClicked ->
                    Audio.affirm

                OrderMenu.CancelClicked ->
                    Audio.cancel

                OrderMenu.OrderFocused _ ->
                    Audio.none

                OrderMenu.OrderPicked _ _ ->
                    Audio.none

                OrderMenu.ArrowedUpOrderMenu _ ->
                    Audio.affirm

                OrderMenu.ArrowedDownOrderMenu _ ->
                    Audio.affirm

        SettingsMsg settingsMsg ->
            case settingsMsg of
                Settings.VolumeChanged _ _ ->
                    Audio.none

                Settings.CloseClicked ->
                    Audio.confirm

                _ ->
                    Audio.affirm

        RotationNoticeCanceled ->
            Audio.none

        FocusCompleted _ ->
            Audio.none

        FeedbackMsg feedbackMsg ->
            case feedbackMsg of
                FeedbackView.TextChanged _ ->
                    Audio.none

                FeedbackView.SubmitClicked ->
                    Audio.confirm

                FeedbackView.CloseClicked ->
                    Audio.cancel

        FeedbackResponseReceived _ _ ->
            Audio.none

        PlanningErrorReportTick _ ->
            Audio.none

        PlanningErrorReportReceived _ ->
            Audio.none

        GameMenuMsg menuMsg ->
            case menuMsg of
                GameMenu.OpenClicked ->
                    Audio.affirm

                GameMenu.ChatClicked ->
                    Audio.affirm

                GameMenu.SettingsClicked ->
                    Audio.affirm

                GameMenu.DevPanelClicked ->
                    Audio.affirm

                GameMenu.FeedbackClicked ->
                    Audio.affirm

                GameMenu.AboutClicked ->
                    Audio.affirm

                GameMenu.CloseClicked ->
                    Audio.cancel

                GameMenu.FocusReturned _ ->
                    Audio.none

                GameMenu.ResignationCanceled ->
                    Audio.cancel

                GameMenu.ResignationConfirmed ->
                    Audio.confirm

                GameMenu.HomeClicked ->
                    Audio.confirm

        PreviousOrderPressed ->
            Audio.affirm

        NextOrderPressed ->
            Audio.affirm

        OrderFocusCompleted _ ->
            Audio.none

        PanLeftKeyPressed ->
            Audio.affirm

        PanRightKeyPressed ->
            Audio.affirm

        PanUpKeyPressed ->
            Audio.affirm

        PanDownKeyPressed ->
            Audio.affirm

        ZoomInKeyPressed ->
            Audio.affirm

        ZoomOutKeyPressed ->
            Audio.affirm

        AnimationTimerElapsed _ ->
            Audio.none

        TurnIntroductionMsg introMsg ->
            case introMsg of
                TurnIntroduction.BeginClicked ->
                    Audio.confirm

                TurnIntroduction.ReplayClicked ->
                    Audio.affirm

                TurnIntroduction.BattlefieldViewClicked ->
                    Audio.confirm

                TurnIntroduction.MatchMakingClicked ->
                    Audio.confirm

                TurnIntroduction.FeedbackClicked ->
                    Audio.affirm

                TurnIntroduction.SkipDialogsChanged _ ->
                    Audio.affirm

        LossDialogOpened _ ->
            Audio.none

        UnitDeathMsg lossMsg ->
            case lossMsg of
                UnitDeath.ContinueClicked _ ->
                    Audio.confirm

                UnitDeath.SkipDialogsChanged _ ->
                    Audio.affirm

        CombatTheaterMsg theaterMsg ->
            case theaterMsg of
                CombatTheater.ContinueClicked ->
                    Audio.confirm

                CombatTheater.SeeMapPressed ->
                    Audio.affirm

                CombatTheater.SeeMapReleased ->
                    Audio.none

                CombatTheater.AutomaticallyCloseChanged _ ->
                    Audio.affirm

        DirectionKeyPressed _ ->
            Audio.confirm

        PathDirectionKeyPressed _ ->
            Audio.affirm

        PathEnterPressed ->
            Audio.confirm

        NextUnorderedUnitKeyPressed ->
            Audio.affirm

        ClearMoveClicked ->
            Audio.affirm

        CancelOrderClicked ->
            Audio.cancel

        CargoUnitClicked _ ->
            Audio.affirm

        LoadCratesClicked _ count ->
            if count == 0 then
                Audio.cancel

            else
                Audio.confirm

        GroundFreightPickupClicked ->
            Audio.confirm

        UnloadCrateToggled _ checked ->
            if checked then
                Audio.affirm

            else
                Audio.cancel

        UnloadUnitToggled _ checked ->
            if checked then
                Audio.affirm

            else
                Audio.cancel

        UnloadChoicesConfirmed ->
            Audio.confirm

        UnloadSkipped ->
            Audio.cancel

        DismountedInfantryClicked _ ->
            Audio.affirm

        HoldRemainingInfantryClicked ->
            Audio.confirm

        CancelTruckOrderClicked ->
            Audio.cancel

        InspectClicked ->
            Audio.cancel

        InspectorCloseClicked ->
            Audio.cancel

        MobileTabClicked _ ->
            Audio.affirm

        MobileTabNavigationPressed _ ->
            Audio.affirm

        InspectionHelpClicked _ ->
            Audio.affirm

        InspectionHelpFocusReturned _ ->
            Audio.none

        EscapePressed ->
            Audio.cancel

        WelcomeBriefingDismissed ->
            Audio.confirm

        DialogDismissed ->
            Audio.cancel

        SubmissionCancelled ->
            Audio.cancel

        SubmissionConfirmed ->
            Audio.confirm

        SubmitKeyPressed ->
            Audio.confirm

        SkipUnplannedUnitsWarningChanged _ ->
            Audio.affirm

        TurnControlsMsg turnControlsMsg ->
            case turnControlsMsg of
                TurnControls.SubmitClicked ->
                    Audio.confirm

                TurnControls.SurrenderClicked ->
                    Audio.affirm

        RequestRetryClicked ->
            Audio.confirm

        RequestErrorDismissed ->
            Audio.cancel

        SubmitResponseReceived _ _ ->
            Audio.none

        CurrentTurnMsg turnMsg ->
            case turnMsg of
                CurrentTurn.PollTimerElapsed ->
                    Audio.none

                CurrentTurn.GotPlaybackPresentationMsg playbackMsg ->
                    case playbackMsg of
                        PlaybackPresentation.FrameElapsed _ ->
                            Audio.none

                        PlaybackPresentation.CombatEnterReleased ->
                            if canContinueCombatWithEnter model then
                                Audio.confirm

                            else
                                Audio.none

                        PlaybackPresentation.CombatSeeMapReleased ->
                            Audio.none

        ResignResponseReceived _ ->
            Audio.none

        PollStatusResponseReceived _ _ ->
            Audio.none

        PollResponseReceived _ ->
            Audio.none


battlefieldClickAudio : { detail : Int } -> Model -> Audio.Event
battlefieldClickAudio click model =
    if suppressesBattlefieldClick click model then
        Audio.none

    else
        Audio.affirm


playbackAudioInputs : Model -> PlaybackAudioInputs
playbackAudioInputs model =
    { animation = playback model
    , map = model.map
    , movementPaused = model.battlefieldViewport == Nothing
    , skipLossDialogs = model.skipUnitLossDialogs
    }


playbackAudio : PlaybackAudioInputs -> PlaybackAudio
playbackAudio inputs =
    { movement =
        PlaybackPresentation.movingUnits
            { playback = inputs.animation
            , paused = inputs.movementPaused
            , skipLossDialogs = inputs.skipLossDialogs
            }
    , ambience =
        PlaybackPresentation.ambience
            { map = inputs.map
            , playback = inputs.animation
            , paused = False
            }
    , infantryFire =
        PlaybackPresentation.firingInfantry
            { playback = inputs.animation
            , paused = False
            }
    }


withPlaybackAudio : Model -> Model -> ( Model, Eff Msg )
withPlaybackAudio before model =
    let
        beforeInputs : PlaybackAudioInputs
        beforeInputs =
            playbackAudioInputs before

        afterInputs : PlaybackAudioInputs
        afterInputs =
            playbackAudioInputs model
    in
    if beforeInputs == afterInputs then
        E.withOut model

    else
        let
            cues : List (Eff Msg)
            cues =
                PlaybackPresentation.audioBetween
                    { before = beforeInputs.animation
                    , after = afterInputs.animation
                    }
                    |> List.map E.audio

            loops : Eff Msg
            loops =
                syncPlaybackAudio
                    { before = playbackAudio beforeInputs
                    , after = playbackAudio afterInputs
                    }
        in
        ( model
        , E.batch (loops :: cues)
        )


syncPlaybackAudio :
    { before : PlaybackAudio, after : PlaybackAudio }
    -> Eff msg
syncPlaybackAudio { before, after } =
    E.batch
        [ E.audio
            (Audio.syncMovement
                { before = before.movement, after = after.movement }
            )
        , E.audio
            (Audio.syncAmbience
                { before = before.ambience, after = after.ambience }
            )
        , E.audio
            (Audio.syncInfantryFire
                { before = before.infantryFire
                , after = after.infantryFire
                }
            )
        ]


{-| Clear the active voices when the player app leaves this game page.
-}
stopPlaybackAudio : Model -> Eff msg
stopPlaybackAudio model =
    syncPlaybackAudio
        { before = playbackAudio (playbackAudioInputs model)
        , after =
            { movement = []
            , ambience = []
            , infantryFire = []
            }
        }



----------------------------------------------------------------
-- ANALYTICS --
----------------------------------------------------------------


track : Msg -> Analytics.Event
track msg =
    case msg of
        InspectedFactoryClicked _ ->
            Analytics.none

        FactoryMsg _ ->
            Analytics.none

        StillHereClicked ->
            Analytics.none

        InactivityWakeElapsed _ ->
            Analytics.none

        InactivityWakeTimeReceived _ _ ->
            Analytics.none

        InactivityRenewalResponseReceived _ _ ->
            Analytics.none

        WindowResized _ ->
            Analytics.none

        GotWindowSizeMeasurement _ ->
            Analytics.none

        BattlefieldSizeReceived _ ->
            Analytics.none

        FeedbackMsg _ ->
            Analytics.none

        FeedbackResponseReceived _ _ ->
            Analytics.none

        PlanningErrorReportTick _ ->
            Analytics.none

        PlanningErrorReportReceived _ ->
            Analytics.none

        ChatMsg _ ->
            Analytics.none

        CombatEnterPressed ->
            Analytics.none

        InspectorSizeReceived _ _ ->
            Analytics.none

        ControlsSizeReceived _ _ ->
            Analytics.none

        CameraReturnFinished ->
            Analytics.none

        BattlefieldMsg _ ->
            Analytics.none

        BattlefieldNavigationMsg _ ->
            Analytics.none

        RouteEdgeFrameElapsed _ ->
            Analytics.none

        OrderMenuMsg _ ->
            Analytics.none

        GameMenuMsg _ ->
            Analytics.none

        SettingsMsg _ ->
            Analytics.none

        RotationNoticeCanceled ->
            Analytics.none

        FocusCompleted _ ->
            Analytics.none

        PreviousOrderPressed ->
            Analytics.none

        NextOrderPressed ->
            Analytics.none

        OrderFocusCompleted _ ->
            Analytics.none

        PanLeftKeyPressed ->
            Analytics.none

        PanRightKeyPressed ->
            Analytics.none

        PanUpKeyPressed ->
            Analytics.none

        PanDownKeyPressed ->
            Analytics.none

        ZoomInKeyPressed ->
            Analytics.none

        ZoomOutKeyPressed ->
            Analytics.none

        AnimationTimerElapsed _ ->
            Analytics.none

        TurnIntroductionMsg introMsg ->
            case introMsg of
                TurnIntroduction.BeginClicked ->
                    Analytics.none

                TurnIntroduction.ReplayClicked ->
                    Analytics.noData "replay turn clicked"

                TurnIntroduction.BattlefieldViewClicked ->
                    Analytics.noData "game over dismissed"

                TurnIntroduction.MatchMakingClicked ->
                    Analytics.noData "game over match making clicked"

                TurnIntroduction.FeedbackClicked ->
                    Analytics.noData "game over feedback clicked"

                TurnIntroduction.SkipDialogsChanged _ ->
                    Analytics.none

        UnitDeathMsg _ ->
            Analytics.none

        LossDialogOpened _ ->
            Analytics.none

        CombatTheaterMsg _ ->
            Analytics.none

        DirectionKeyPressed _ ->
            Analytics.none

        PathDirectionKeyPressed _ ->
            Analytics.none

        PathEnterPressed ->
            Analytics.none

        NextUnorderedUnitKeyPressed ->
            Analytics.none

        ClearMoveClicked ->
            Analytics.none

        CancelOrderClicked ->
            Analytics.none

        CargoUnitClicked _ ->
            Analytics.none

        LoadCratesClicked _ _ ->
            Analytics.none

        GroundFreightPickupClicked ->
            Analytics.none

        UnloadCrateToggled _ _ ->
            Analytics.none

        UnloadUnitToggled _ _ ->
            Analytics.none

        UnloadChoicesConfirmed ->
            Analytics.none

        UnloadSkipped ->
            Analytics.none

        DismountedInfantryClicked _ ->
            Analytics.none

        HoldRemainingInfantryClicked ->
            Analytics.none

        CancelTruckOrderClicked ->
            Analytics.none

        InspectClicked ->
            Analytics.none

        InspectorCloseClicked ->
            Analytics.none

        MobileTabClicked _ ->
            Analytics.none

        MobileTabNavigationPressed _ ->
            Analytics.none

        InspectionHelpClicked _ ->
            Analytics.none

        InspectionHelpFocusReturned _ ->
            Analytics.none

        EscapePressed ->
            Analytics.none

        WelcomeBriefingDismissed ->
            Analytics.none

        DialogDismissed ->
            Analytics.none

        SubmissionCancelled ->
            Analytics.none

        SubmissionConfirmed ->
            Analytics.noData "submission confirmed"

        SubmitKeyPressed ->
            Analytics.none

        SkipUnplannedUnitsWarningChanged _ ->
            Analytics.none

        TurnControlsMsg controlsMsg ->
            case controlsMsg of
                TurnControls.SubmitClicked ->
                    Analytics.noData "submit clicked"

                TurnControls.SurrenderClicked ->
                    Analytics.noData "surrender clicked"

        RequestRetryClicked ->
            Analytics.none

        RequestErrorDismissed ->
            Analytics.none

        SubmitResponseReceived _ _ ->
            Analytics.none

        CurrentTurnMsg _ ->
            Analytics.none

        ResignResponseReceived _ ->
            Analytics.none

        PollStatusResponseReceived _ _ ->
            Analytics.none

        PollResponseReceived _ ->
            Analytics.none



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


view : Model -> List (Html Msg)
view model =
    let
        workspace : List (Html Msg)
        workspace =
            if isMobileView model then
                mobileView model

            else
                desktopView model
    in
    GameChat.overlay model.chat :: workspace


armyStyle : Model -> Maybe { style : ArmyStyle, player : PlayerNumber }
armyStyle model =
    Features.armyStyle model.shared.features
        |> Maybe.map
            (\style ->
                { style = style
                , player = ownPlayerNumber model
                }
            )


battlefieldView : Model -> Html Msg
battlefieldView model =
    let
        presentation : Battlefield.Presentation
        presentation =
            battlefieldPresentation model

        args : Battlefield.Args
        args =
            { map = model.map
            , units = unitsWithActiveDeployment model
            , buildings = model.buildings
            , supplyCrates = model.supplyCrates
            , visibleTiles = model.visibleTiles
            , frame = model.frame
            , armyStyle = armyStyle model
            , selected = selectedPosition model
            , selectedUnitId = selectedUnit model |> Maybe.map .id
            , facingUnits = List.filter (unitShowsFacing model) model.units |> List.map .id
            , combatFacingStyle = Features.combatFacingStyle model.shared.features
            , presentation = presentation
            }

        heldCamera : Maybe TurnLifecycle.PlaybackCamera
        heldCamera =
            playbackCamera model

        viewportAttributes : List (H.Attribute Msg)
        viewportAttributes =
            Battlefield.viewportAttributes
                { dragging = BattlefieldNavigation.active model.navigation
                , interaction = Battlefield.interaction presentation
                }
                |> List.map (A.map BattlefieldMsg)
    in
    H.div
        viewportAttributes
        [ Battlefield.camera
            { camera = Maybe.withDefault (BattlefieldNavigation.camera model.navigation) (Maybe.map .camera heldCamera)
            , map = model.map
            , reducedMotionCamera = Maybe.map .target heldCamera
            , transitioning = (heldCamera == Nothing) && BattlefieldNavigation.returning model.navigation
            }
            [ Battlefield.toSvg args
                |> H.fromUnstyled
            ]
            |> H.map BattlefieldMsg
        ]


battlefieldPresentation : Model -> Battlefield.Presentation
battlefieldPresentation model =
    case playback model of
        Just animation ->
            Battlefield.Playing
                { animation = animation
                , loss = unitLoss model
                }

        Nothing ->
            let
                orders : List PlannedOrder
                orders =
                    plannedOrders model
            in
            Battlefield.Viewing
                { saved =
                    { orders = orders
                    , unloadRoutes = plannedUnloadRoutes model
                    , freightUnloads = plannedFreightUnloads model.units orders
                    , factoryDeployments = plannedFactoryDeployments model
                    }
                , interaction = unitBattlefieldInteraction model
                }


plannedFactoryDeployments : Model -> List Battlefield.FactoryDeployment
plannedFactoryDeployments model =
    let
        marker : Plan.Deployment -> Maybe Battlefield.FactoryDeployment
        marker deployment =
            factoryDeploymentUnit model deployment
                |> Maybe.map
                    (\unit ->
                        { unit = unit
                        , path = deployment.path
                        , attackDirection = deployment.attackDirection
                        }
                    )
    in
    shownFactoryPlan model |> Plan.deployments |> List.filterMap marker


factoryDeploymentUnit : Model -> Plan.Deployment -> Maybe Unit
factoryDeploymentUnit model deployment =
    let
        preview : QueuedUnit -> Maybe Unit
        preview queued =
            Factory.previewUnit
                (ownPlayerNumber model)
                model.unitStats
                queued
                |> Maybe.map
                    (Factory.deployPreview queued.factory deployment.destination)
    in
    model.factory.units
        |> ListUtil.find (\unit -> unit.id == deployment.unitId)
        |> Maybe.andThen preview


unitBattlefieldInteraction : Model -> Battlefield.Interaction
unitBattlefieldInteraction model =
    case factoryDeploymentSquares model of
        Just squares ->
            Battlefield.ChoosingDestination
                { options = List.map Movement.start squares
                , purpose = Battlefield.FactoryDeploymentSquare
                , path = []
                }

        Nothing ->
            orderBattlefieldInteraction model


orderBattlefieldInteraction : Model -> Battlefield.Interaction
orderBattlefieldInteraction model =
    case unloadPlanning model.currentTurn.phase of
        Just unloading ->
            let
                purpose : Battlefield.DestinationPurpose
                purpose =
                    case unloading.cargo of
                        UnloadCargo.Passenger _ ->
                            Battlefield.UnloadExit

                        UnloadCargo.Crate index ->
                            unloadingStock model.units unloading.truck index
                                |> Maybe.map (.kind >> Battlefield.FreightExit)
                                |> Maybe.withDefault Battlefield.UnloadExit
            in
            Battlefield.ChoosingDestination
                { options = unloading.options
                , purpose = purpose
                , path = pathPreview model |> Maybe.map .path |> Maybe.withDefault []
                }

        Nothing ->
            case ( currentSelection model, selectedUnit model ) of
                ( Just (UnitSelection selection), Just unit ) ->
                    case selection.interaction of
                        ChoosingMove planning ->
                            let
                                purpose : Battlefield.DestinationPurpose
                                purpose =
                                    case planning.purpose of
                                        MovePlanning.NormalMove ->
                                            Battlefield.MoveDestination

                                        MovePlanning.AttackMove ->
                                            Battlefield.AttackMoveDestination
                            in
                            Battlefield.ChoosingDestination
                                { options = planning.options
                                , purpose = purpose
                                , path = planning.preview.path
                                }

                        ChoosingIndirectFire planning ->
                            case Unit.mapPosition unit of
                                Just origin ->
                                    Battlefield.ChoosingIndirectTarget
                                        { origin = origin
                                        , range = unit.combatRules.indirectRange
                                        , preview = IndirectFirePlanning.targetPreview planning
                                        }

                                Nothing ->
                                    Battlefield.Inspecting

                        ChoosingDirection planning ->
                            battlefieldDirection unit planning

                        OrderMenu _ ->
                            Battlefield.Inspecting

                _ ->
                    Battlefield.Inspecting


battlefieldDirection : Unit -> DirectionPlanning.DirectionPlanning -> Battlefield.Interaction
battlefieldDirection unit planning =
    case planning of
        DirectionPlanning.AttackMove move direction ->
            Battlefield.ChoosingDirection
                { unitId = unit.id
                , position = move.destination
                , direction = direction
                , purpose = Battlefield.AttackMoveFacing move.path
                }

        DirectionPlanning.Stationary stationaryPurpose direction ->
            case Unit.mapPosition unit of
                Just position ->
                    let
                        purpose : Battlefield.DirectionPurpose
                        purpose =
                            case stationaryPurpose of
                                DirectionPlanning.AmbushPurpose ->
                                    Battlefield.AmbushFacing unit.combatRules

                                DirectionPlanning.StandGroundPurpose ->
                                    Battlefield.StandGroundFacing
                    in
                    Battlefield.ChoosingDirection
                        { unitId = unit.id
                        , position = position
                        , direction = direction
                        , purpose = purpose
                        }

                Nothing ->
                    Battlefield.Inspecting


viewControls : Int -> Html Msg
viewControls zoom =
    Battlefield.navigationControls zoom
        |> H.map BattlefieldMsg


visibleFinances : Model -> Maybe Finances.Status
visibleFinances model =
    let
        balance : Maybe Purse
        balance =
            if playback model == Nothing then
                Just model.finances.balance

            else
                Nothing
    in
    Finances.estimatedCityIncome
        (ownPlayerNumber model)
        model.buildings
        model.finances
        |> Maybe.map (Finances.Status balance)


desktopView : Model -> List (Html Msg)
desktopView model =
    BattlefieldWorkspace.toHtml
        { loss = unitLoss model /= Nothing
        , combat = combatEncounter model /= Nothing
        , dying = deathInFocus model
        , battlefield = battlefieldView model
        , orders = orderMenu model
        , header =
            GameMenu.panel
                { enabled = canOpenDialog model
                , turnNumber = displayedTurnNumber model
                , matchup = model.matchup
                , finances = visibleFinances model
                , mobile = False
                }
                |> H.map GameMenuMsg
                |> Just
        , controls = turnPanel model
        , notification = battlefieldNotification model
        , inspection = selectionView Layout.Desktop model
        , hasSelection = currentSelection model /= Nothing
        , onCloseInspection = InspectorCloseClicked
        , combatOverlay =
            PlaybackPresentation.combatOverlay
                { calibrations = CombatTheaterCalibrations.catalog
                , automaticallyClose = model.automaticallyCloseCombatTheater
                , armyStyle = armyStyle model
                , players = Matchup.players model.matchup
                , mobile = False
                }
                model.map
                (playback model)
                |> H.map CombatTheaterMsg
        }


mobileView : Model -> List (Html Msg)
mobileView model =
    let
        finances : Maybe Finances.Status
        finances =
            visibleFinances model

        close : Button Msg
        close =
            if not (canOpenDialog model) then
                Button.disabled "close"

            else if dismountOrderProgress model /= Nothing then
                Button.secondary "cancel order" CancelOrderClicked

            else
                Button.secondary "close" InspectorCloseClicked

        activity : TurnControls.Activity
        activity =
            if canOpenDialog model then
                turnActivity model

            else
                TurnControls.Locked
    in
    MobileBattlefield.toHtml
        { header =
            MobileBattlefield.topBar
                { surrender =
                    TurnControls.headerSurrender (surrenderState model)
                        |> H.map TurnControlsMsg
                , center =
                    GameMenu.panel
                        { enabled = canOpenDialog model
                        , turnNumber = displayedTurnNumber model
                        , matchup = model.matchup
                        , finances = finances
                        , mobile = True
                        }
                        |> H.map GameMenuMsg
                , submit =
                    TurnControls.headerSubmit activity (turnSubmitLabel model)
                        |> H.map TurnControlsMsg
                , financesVisible = finances /= Nothing
                }
        , battlefield = battlefieldView model
        , hasSelection = currentSelection model /= Nothing
        , tab = mobilePanelTab model
        , panelHeader = mobilePanelHeader model
        , panel = mobileTaskPanel model
        , close =
            close
                |> Button.fullWidth
                |> Button.toHtml
        , notification = battlefieldNotification model
        , focus =
            { loss = unitLoss model /= Nothing
            , combat = combatEncounter model /= Nothing
            , dying = deathInFocus model
            }
        , combatOverlay =
            PlaybackPresentation.combatOverlay
                { calibrations = CombatTheaterCalibrations.catalog
                , automaticallyClose = model.automaticallyCloseCombatTheater
                , armyStyle = armyStyle model
                , players = Matchup.players model.matchup
                , mobile = True
                }
                model.map
                (playback model)
                |> H.map CombatTheaterMsg
        }


mobilePanelTab : Model -> MobileBattlefield.Tab
mobilePanelTab model =
    if mobileOrdersAvailable model then
        model.mobileTab

    else
        MobileBattlefield.Details


mobilePanelHeader : Model -> Html Msg
mobilePanelHeader model =
    if currentSelection model == Nothing then
        H.text ""

    else
        MobileBattlefield.panelHeader
            { tab = mobilePanelTab model
            , ordersAvailable = mobileOrdersAvailable model
            , onTabClick = MobileTabClicked
            , onTabNavigate = MobileTabNavigationPressed
            , onOrdersHelp = OrderMenuMsg OrderMenu.InfoClicked
            }


mobileTaskPanel : Model -> Html Msg
mobileTaskPanel model =
    let
        selectedTab : MobileBattlefield.Tab
        selectedTab =
            mobilePanelTab model

        tabs : List MobileBattlefield.Tab
        tabs =
            if mobileOrdersAvailable model then
                [ MobileBattlefield.Orders
                , MobileBattlefield.Details
                ]

            else
                [ MobileBattlefield.Details ]

        panel : MobileBattlefield.Tab -> Html Msg
        panel tab =
            let
                active : Bool
                active =
                    tab == selectedTab

                content : List (Html Msg)
                content =
                    if active then
                        case tab of
                            MobileBattlefield.Orders ->
                                [ mobileOrdersPanel model ]

                            MobileBattlefield.Details ->
                                [ selectionView
                                    Layout.Mobile
                                    model
                                ]

                    else
                        []
            in
            H.section
                [ A.id (MobileBattlefield.tabHtmlId tab ++ "-panel")
                , A.attribute "role" "tabpanel"
                , Aria.labelledBy (MobileBattlefield.tabHtmlId tab)
                , A.hidden (not active)
                ]
                content
    in
    if currentSelection model == Nothing then
        H.text ""

    else
        H.div
            []
            (List.map panel tabs)


mobileOrdersPanel : Model -> Html Msg
mobileOrdersPanel model =
    let
        title : Html Msg
        title =
            case dismountOrderTitle model of
                Just caption ->
                    H.p
                        [ Aria.role Aria.Status
                        , A.css [ S.textYellow5 ]
                        ]
                        [ H.text caption ]

                Nothing ->
                    H.text ""
    in
    case orderMenuUnit model of
        Just unit ->
            H.div
                [ A.css [ S.col, S.g2 ] ]
                [ title
                , OrderMenu.embedded model.buildings model.map (orderMenuChoices model unit)
                    |> H.map OrderMenuMsg
                ]

        Nothing ->
            case selectedUnit model of
                Just unit ->
                    let
                        canCancelOrder : Bool
                        canCancelOrder =
                            not (planningLocked model)
                                && isOwnUnit model unit
                                && (dismountOrderProgress model == Nothing)

                        action : Html Msg
                        action =
                            if canRevokeOrder model unit then
                                Button.primary
                                    "revoke order"
                                    ClearMoveClicked
                                    |> Button.fullWidth
                                    |> Button.toHtml

                            else if canCancelOrder then
                                Button.secondary
                                    "cancel order"
                                    CancelOrderClicked
                                    |> Button.fullWidth
                                    |> Button.toHtml

                            else
                                H.text ""

                        choosingFacing : Bool
                        choosingFacing =
                            choosingDirection model
                                || choosingAmbush model
                                || choosingStandGround model

                        instruction : String
                        instruction =
                            if choosingFacing then
                                "choose a direction on the map"

                            else if choosingIndirectFire model then
                                "tap a target on the map"

                            else if pathPreview model /= Nothing then
                                "drag to trace a route, or tap a destination."

                            else
                                ""

                        context : Html Msg
                        context =
                            case unloadPlanning model.currentTurn.phase of
                                Just planning ->
                                    mobileUnloadPreview model.units planning

                                Nothing ->
                                    if String.isEmpty instruction then
                                        H.text ""

                                    else
                                        H.p
                                            []
                                            [ H.text instruction ]
                    in
                    H.div
                        [ A.css
                            [ S.col
                            , S.g2
                            ]
                        ]
                        [ title
                        , context
                        , action
                        ]

                Nothing ->
                    H.p
                        []
                        [ H.text "tap a unit to plan its orders" ]


dismountOrderTitle : Model -> Maybe String
dismountOrderTitle model =
    let
        title : OrderPlanning.DismountOrderProgress -> String
        title progress =
            if progress.total == 1 then
                "unloaded infantry"

            else
                "unloaded infantry · "
                    ++ String.fromInt progress.current
                    ++ " of "
                    ++ String.fromInt progress.total
    in
    dismountOrderProgress model |> Maybe.map title


mobileUnloadPreview : List Unit -> UnloadPlanning -> Html Msg
mobileUnloadPreview units planning =
    let
        portrait : Maybe { image : Html Msg, name : String }
        portrait =
            case planning.cargo of
                UnloadCargo.Passenger id ->
                    units
                        |> ListUtil.find (\unit -> unit.id == id)
                        |> Maybe.map passengerPortrait

                UnloadCargo.Crate index ->
                    unloadingStock units planning.truck index
                        |> Maybe.map freightPortrait

        passengerPortrait : Unit -> { image : Html Msg, name : String }
        passengerPortrait unit =
            { image =
                unitThumbnail UnloadPortrait unit
            , name = Unit.name unit
            }

        freightPortrait : Supply.CargoStock -> { image : Html Msg, name : String }
        freightPortrait stock =
            { image =
                H.img
                    [ A.src (Supply.cargoImage stock.kind)
                    , A.alt ""
                    , A.css [ S.w12, S.hAuto, S.shrink0 ]
                    ]
                    []
            , name = Supply.cargoLabel stock.kind
            }

        order : PlannedOrder
        order =
            UnloadingTruck.toOrder planning.truck

        passengerCount : Int
        passengerCount =
            List.length (PlannedOrder.unloads order)

        freightCount : Int
        freightCount =
            List.length (PlannedOrder.crateUnloads order)

        current : Int
        current =
            1 + passengerCount + freightCount

        progress : String
        progress =
            "unloading "
                ++ String.fromInt current
                ++ " of "
                ++ String.fromInt (current + List.length planning.remaining)
    in
    case portrait of
        Just cargo ->
            H.div
                [ Aria.role Aria.Status
                , A.css
                    [ S.col
                    , S.g1
                    , S.p2
                    , S.bgNightwood3
                    , S.indentStrong
                    ]
                ]
                [ H.span
                    [ A.css [ S.textYellow5 ] ]
                    [ H.text progress ]
                , H.div
                    [ A.css
                        [ S.row
                        , S.itemsCenter
                        , S.g2
                        , S.textGray5
                        ]
                    ]
                    [ cargo.image
                    , H.text cargo.name
                    ]
                ]

        Nothing ->
            H.text ""


unitThumbnail : ThumbnailUse -> Unit -> Html msg
unitThumbnail use unit =
    let
        size : Style
        size =
            case use of
                UnloadPortrait ->
                    S.square12

                SubmissionPortrait ->
                    S.square8
    in
    Svg.svg
        [ SA.viewBox "0 0 16 16"
        , Aria.hidden True
        , SA.css
            [ size
            , S.shrink0
            ]
        ]
        [ UnitSprite.toSvg 0 (UnitSprite.appearance unit) ]


orderMenu : Model -> Html Msg
orderMenu model =
    let
        menuUnit : Maybe Unit
        menuUnit =
            if orderGuideOpen model then
                selectedUnit model

            else
                orderMenuUnit model
    in
    case menuUnit of
        Just unit ->
            case Unit.physicalPosition model.units unit of
                Just position ->
                    OrderMenu.toHtml
                        Battlefield.projection
                        model.buildings
                        model.map
                        (BattlefieldNavigation.camera model.navigation)
                        position
                        (orderMenuChoices model unit)
                        |> H.map OrderMenuMsg

                Nothing ->
                    H.text ""

        Nothing ->
            H.text ""


selectionView : Layout -> Model -> Html Msg
selectionView layout model =
    case unloadPlanning model.currentTurn.phase of
        Just planning ->
            case planning.cargo of
                UnloadCargo.Crate index ->
                    unloadingStock model.units planning.truck index
                        |> Maybe.map (BattlefieldInspection.unloadingFreight index)
                        |> Maybe.withDefault (battlefieldSelectionView layout model)

                UnloadCargo.Passenger _ ->
                    battlefieldSelectionView layout model

        Nothing ->
            battlefieldSelectionView layout model


unloadingStock : List Unit -> UnloadingTruck -> Int -> Maybe Supply.CargoStock
unloadingStock units truck index =
    freightStock units (UnloadingTruck.unitId truck) index


freightStock : List Unit -> UnitId -> Int -> Maybe Supply.CargoStock
freightStock units truckId index =
    freightCargo units truckId
        |> List.drop index
        |> List.head


freightCargo : List Unit -> UnitId -> List Supply.CargoStock
freightCargo units truckId =
    units
        |> ListUtil.find (\unit -> unit.id == truckId)
        |> Maybe.andThen .resources
        |> Maybe.map .supplyCargo
        |> Maybe.withDefault []


battlefieldSelectionView : Layout -> Model -> Html Msg
battlefieldSelectionView layout model =
    let
        inspectedUnit : Maybe Unit
        inspectedUnit =
            case selectedUnit model of
                Just unit ->
                    Just unit

                Nothing ->
                    inspectionPosition model
                        |> Maybe.andThen (\coordinate -> ListUtil.find (\unit -> Unit.mapPosition unit == Just coordinate) model.units)

        unitContent : Unit -> { unit : Unit, content : List (Html Msg) }
        unitContent unit =
            let
                factoryAction : List (Html Msg)
                factoryAction =
                    case Unit.mapPosition unit of
                        Just factoryPosition ->
                            if canOpenFactory factoryPosition model then
                                [ Button.secondary
                                    "open factory"
                                    (InspectedFactoryClicked factoryPosition)
                                    |> Button.toHtml
                                ]

                            else
                                []

                        Nothing ->
                            []

                actions : List (Html Msg)
                actions =
                    if Maybe.map .id (selectedUnit model) == Just unit.id then
                        [ movementView model ]

                    else
                        []

                authoritativeUnit : Unit
                authoritativeUnit =
                    model.units
                        |> ListUtil.find (\original -> original.id == unit.id)
                        |> Maybe.withDefault unit

                canCancelOrder : Bool
                canCancelOrder =
                    let
                        orderingDismount : Bool
                        orderingDismount =
                            dismountOrderProgress model /= Nothing

                        cancelInFooter : Bool
                        cancelInFooter =
                            (layout == Layout.Mobile) && orderingDismount

                        choosingFacing : Bool
                        choosingFacing =
                            choosingDirection model && (orderingDismount || not (choosingAmbush model))
                    in
                    (Maybe.map .id (selectedUnit model) == Just unit.id)
                        && not cancelInFooter
                        && ((pathPreview model /= Nothing) || choosingFacing)

                portraitAction : Maybe (UnitStatus.Action Msg)
                portraitAction =
                    if canRevokeOrder model unit then
                        Just (UnitStatus.RevokeOrder ClearMoveClicked)

                    else if canCancelOrder then
                        Just (UnitStatus.CancelOrder CancelOrderClicked)

                    else
                        Nothing

                content : List (Html Msg)
                content =
                    [ UnitStatus.toHtml
                        layout
                        InspectionHelpClicked
                        (ownerName model unit |> Maybe.withDefault "")
                        authoritativeUnit
                        portraitAction
                    , BattlefieldInspection.cargo
                        { units = model.units
                        , ownPlayer = ownPlayerNumber model
                        , onSelectPassenger = CargoUnitClicked
                        , onHelp = InspectionHelpClicked
                        }
                        unit
                    ]
                        ++ actions
                        ++ factoryAction
            in
            { unit = unit, content = content }

        position : Maybe Coordinate
        position =
            case inspectedUnit of
                Just unit ->
                    Unit.physicalPosition model.units unit

                Nothing ->
                    inspectionPosition model
    in
    BattlefieldInspection.toHtml
        layout
        { onHelp = InspectionHelpClicked
        , map = model.map
        , buildings = model.buildings
        , supplyCrates = model.supplyCrates
        , visibleTiles = model.visibleTiles
        , position = position
        , unit = Maybe.map unitContent inspectedUnit
        }


ownerName : Model -> Unit -> Maybe String
ownerName model =
    PlaybackPresentation.ownerName (Matchup.players model.matchup)


movementView : Model -> Html Msg
movementView model =
    let
        details : List (Html Msg)
        details =
            case selectedUnit model of
                Just unit ->
                    if not (isOwnUnit model unit) then
                        []

                    else if model.currentTurn.outcome /= Nothing then
                        [ H.p
                            []
                            [ H.text "the game is over. the battlefield is available to inspect."
                            ]
                        ]

                    else if planningLocked model then
                        case model.currentTurn.phase of
                            TurnLifecycle.WaitingForOpponent _ ->
                                unitOrderView model unit

                            _ ->
                                []

                    else if isChoosingUnload model then
                        []

                    else if Unit.carrierId unit /= Nothing then
                        transportDetails unit

                    else if choosingIndirectFire model then
                        indirectFireDetails unit

                    else if choosingAmbush model then
                        ambushDetails unit

                    else if choosingStandGround model then
                        [ H.p [] [ H.text "choose a stand ground direction on the map, or press an arrow key / wasd" ]
                        , H.p [] [ H.text "combat ready when attacked; does not fire" ]
                        , H.p [] [ H.text ("supplies: normal upkeep + " ++ String.fromInt unit.combatRules.readinessCost ++ " readiness") ]
                        ]

                    else if choosingDirection model then
                        [ H.p [] [ H.text "choose final attack direction around the destination. click to save, or press an arrow key or wasd." ]
                        ]

                    else
                        unitOrderView model unit

                Nothing ->
                    []

        feedback : List (Html Msg)
        feedback =
            if destinationFeedback model == DestinationUnavailable then
                [ H.p
                    [ Aria.role Aria.Status ]
                    [ H.text "that square is unavailable as a destination." ]
                ]

            else
                []

        content : List (Html Msg)
        content =
            details ++ feedback
    in
    H.div
        [ A.css
            [ S.col
            , S.g2
            ]
        ]
        content


unitOrderView : Model -> Unit -> List (Html Msg)
unitOrderView model unit =
    let
        maybePlan : Maybe PlannedOrder
        maybePlan =
            ListUtil.find
                (\plan -> plan.unitId == unit.id)
                (plannedOrders model)
    in
    case ( pathPreview model, maybePlan ) of
        ( Just preview, _ ) ->
            let
                attackPlanning : Bool
                attackPlanning =
                    TurnLifecycle.planning model.currentTurn.phase
                        |> Maybe.andThen OrderPlanning.movementPlanning
                        |> Maybe.map (\planning -> planning.purpose == MovePlanning.AttackMove)
                        |> Maybe.withDefault False

                loadingDetails : List (Html Msg)
                loadingDetails =
                    if attackPlanning then
                        []

                    else
                        loadingNotice model unit preview.destination
            in
            loadingDetails

        ( Nothing, Just plan ) ->
            let
                unloadSummary : UnloadOrder -> Html Msg
                unloadSummary unload =
                    let
                        passengerName : String
                        passengerName =
                            ListUtil.find (\passenger -> passenger.id == unload.unitId) model.units
                                |> Maybe.map Unit.label
                                |> Maybe.withDefault "unit"
                    in
                    H.p []
                        [ H.text
                            ("unload "
                                ++ passengerName
                                ++ " "
                                ++ " at ("
                                ++ String.fromInt unload.destination.x
                                ++ ", "
                                ++ String.fromInt unload.destination.y
                                ++ ")"
                            )
                        ]

                unloadDetails : List (Html Msg)
                unloadDetails =
                    List.map unloadSummary (PlannedOrder.unloads plan)

                orderDetails : List (Html Msg)
                orderDetails =
                    let
                        showSummary : Bool
                        showSummary =
                            case plan.action of
                                PlannedOrder.Move _ ->
                                    List.isEmpty loadingDetails

                                PlannedOrder.Hold _ ->
                                    List.isEmpty loadingDetails

                                PlannedOrder.Unload _ ->
                                    List.isEmpty loadingDetails

                                _ ->
                                    True

                        chosenOrderText : String
                        chosenOrderText =
                            case plan.action of
                                PlannedOrder.SupplyTransfer supply ->
                                    "cargo run to ("
                                        ++ String.fromInt supply.destination.x
                                        ++ ", "
                                        ++ String.fromInt supply.destination.y
                                        ++ "): "
                                        ++ freightHandlingSummary supply.handling

                                PlannedOrder.IndirectFire fire ->
                                    "indirect fire: (" ++ String.fromInt fire.target.x ++ ", " ++ String.fromInt fire.target.y ++ ")"

                                PlannedOrder.StandGround facing ->
                                    "stand ground: " ++ Direction.label facing.direction

                                PlannedOrder.Sabotage _ ->
                                    "sabotage"

                                PlannedOrder.DigIn _ ->
                                    "dig in"

                                PlannedOrder.Hold _ ->
                                    "hold position"

                                PlannedOrder.Unload _ ->
                                    "hold position"

                                PlannedOrder.Ambush ambush ->
                                    "ambush: " ++ Direction.label ambush.direction

                                PlannedOrder.AttackMove attack ->
                                    "attack move: ("
                                        ++ String.fromInt attack.move.destination.x
                                        ++ ", "
                                        ++ String.fromInt attack.move.destination.y
                                        ++ ") · facing: "
                                        ++ Direction.label attack.direction
                                        ++ " · movement: "
                                        ++ Movement.pointsLabel attack.move.cost

                                PlannedOrder.Move movePlan ->
                                    if List.length movePlan.move.path <= 1 then
                                        "hold position"

                                    else
                                        [ plannedAction model unit movePlan.move
                                        , ": ("
                                        , String.fromInt movePlan.move.destination.x
                                        , ", "
                                        , String.fromInt movePlan.move.destination.y
                                        , ") · movement: "
                                        , Movement.pointsLabel movePlan.move.cost
                                        ]
                                            |> String.concat
                    in
                    if showSummary then
                        [ H.h3
                            []
                            [ H.text chosenOrderText ]
                        ]

                    else
                        []

                loadingDetails : List (Html Msg)
                loadingDetails =
                    case plan.action of
                        PlannedOrder.Move movePlan ->
                            loadingNotice model unit movePlan.move.destination

                        _ ->
                            if receivingLoad unit model then
                                loadingNotice model unit (PlannedOrder.destination plan)

                            else
                                []
            in
            orderDetails ++ loadingDetails ++ unloadDetails ++ ambushCosts unit plan

        ( Nothing, Nothing ) ->
            []


plannedAction : Model -> Unit -> Movement.Option -> String
plannedAction model unit move =
    if Unit.carrierId unit /= Nothing && List.length move.path > 1 then
        "unload at"

    else if
        PlannedTransport.loadingTarget
            model.units
            unit
            move.destination
            (plannedOrders model)
            /= Nothing
    then
        "load at"

    else
        "move to"


receivingLoad : Unit -> Model -> Bool
receivingLoad unit model =
    PlannedTransport.receivingLoad
        model.units
        unit
        (plannedOrders model)


unitShowsFacing : Model -> Unit -> Bool
unitShowsFacing model unit =
    let
        previewingFacing : Bool
        previewingFacing =
            (choosingAmbush model || choosingStandGround model)
                && (Maybe.map .unitId (rotationSelection model) == Just unit.id)

        stationaryFacingOrder : PlannedOrder -> Bool
        stationaryFacingOrder order =
            case order.action of
                PlannedOrder.Ambush _ ->
                    order.unitId == unit.id

                PlannedOrder.StandGround _ ->
                    order.unitId == unit.id

                _ ->
                    False

        stationaryFacingEvent : Turn.Event -> Bool
        stationaryFacingEvent event =
            (event.unitId == unit.id)
                && List.member event.kind [ TurnEventKind.Ambush, TurnEventKind.StandGround ]
    in
    case model.currentTurn.phase of
        TurnLifecycle.Playing _ ->
            model.currentTurn.resolution
                |> Maybe.map (\resolution -> List.any stationaryFacingEvent resolution.events)
                |> Maybe.withDefault False

        _ ->
            previewingFacing || List.any stationaryFacingOrder (plannedOrders model)


ambushCosts : Unit -> PlannedOrder -> List (Html Msg)
ambushCosts unit order =
    case order.action of
        PlannedOrder.IndirectFire _ ->
            indirectFireDetails unit

        PlannedOrder.Sabotage _ ->
            [ H.p
                []
                [ H.text "destroys the building after combat if this infantry survives; no movement or firing"
                ]
            , H.p
                []
                [ H.text "supplies: normal upkeep"
                ]
            ]

        PlannedOrder.DigIn _ ->
            [ H.p [] [ H.text "entrenched after this turn; no movement or firing while digging" ]
            , H.p [] [ H.text ("supplies: normal upkeep + " ++ String.fromInt unit.combatRules.digInCost ++ " digging") ]
            ]

        PlannedOrder.StandGround _ ->
            [ H.p [] [ H.text "combat ready when attacked; does not fire" ]
            , H.p [] [ H.text ("supplies: normal upkeep + " ++ String.fromInt unit.combatRules.readinessCost ++ " readiness") ]
            ]

        PlannedOrder.Ambush _ ->
            List.drop 1 (ambushDetails unit)

        _ ->
            []


ambushDetails : Unit -> List (Html Msg)
ambushDetails unit =
    let
        rules : CombatRules.CombatRules
        rules =
            unit.combatRules
    in
    [ H.p
        []
        [ H.text "choose an ambush direction on the map, or press an arrow key / wasd"
        ]
    , H.p
        []
        [ H.text ("range: " ++ String.fromInt rules.range ++ " · base damage: " ++ String.fromInt rules.damage)
        ]
    , H.p
        []
        [ H.text ("supplies: normal upkeep + " ++ String.fromInt rules.readinessCost ++ " readiness + " ++ String.fromInt rules.shotCost ++ " per shot")
        ]
    ]


indirectFireDetails : Unit -> List (Html Msg)
indirectFireDetails unit =
    let
        costs : String
        costs =
            "range: "
                ++ String.fromInt unit.combatRules.indirectRange
                ++ " tiles · supplies: upkeep + "
                ++ String.fromInt unit.combatRules.readinessCost
                ++ " readiness + "
                ++ String.fromInt unit.combatRules.shotCost
                ++ " per shot"
    in
    [ H.p
        []
        [ H.text "choose any tile in range, including fog. fires after movement and unloading at whoever remains there; friendly units can be hit. empty tiles waste the shot. unseen hits stay unconfirmed."
        ]
    , H.p
        []
        [ H.text costs
        ]
    ]


loadingNotice : Model -> Unit -> Coordinate -> List (Html Msg)
loadingNotice model unit destination =
    case PlannedTransport.loadingTarget model.units unit destination (plannedOrders model) of
        Just target ->
            let
                loading : { passenger : Unit, truck : Unit }
                loading =
                    if unit.kind == UnitKind.Truck then
                        { passenger = target, truck = unit }

                    else
                        { passenger = unit, truck = target }
            in
            [ LoadingNotice.toHtml loading ]

        Nothing ->
            []


transportDetails : Unit -> List (Html Msg)
transportDetails unit =
    let
        description : String
        description =
            if Unit.carrierId unit /= Nothing then
                "aboard a truck. select the truck and choose its move destination to unload passengers."

            else if unit.kind == UnitKind.Truck then
                "move onto allied infantry or a field gun to load it. the unit will hold. trucks carry two units."

            else if unit.kind == UnitKind.Tank then
                "tanks cannot board trucks."

            else
                "move onto an allied truck or its planned destination to board. trucks have two berths shared with supply crates and fuel drums."
    in
    [ H.p
        []
        [ H.text description
        ]
    ]


unloadChecklist : Model -> UnloadChoice -> Dialog Msg
unloadChecklist model choice =
    let
        mobile : Bool
        mobile =
            isMobileView model

        proceedButton : Html Msg
        proceedButton =
            if List.isEmpty choice.checked then
                Button.secondary "proceed without unloading" UnloadSkipped
                    |> Button.toHtml

            else
                Button.primary "choose unload squares" UnloadChoicesConfirmed
                    |> Button.toHtml
    in
    Dialog.make unloadDialogHtmlId
        "unload"
        EscapePressed
        [ H.div
            [ A.css
                [ S.col
                , S.when mobile
                    [ S.flex1
                    , S.minH0
                    , S.overflowAuto
                    ]
                ]
            ]
            [ Lazy.lazy7 unloadCargoChecklist
                model.map
                model.units
                (ownPlayerNumber model)
                model.movementRules
                model.supplyCrates
                model.visibleTiles
                choice
            ]
        , H.form
            [ A.attribute "method" "dialog"
            , A.css [ S.when mobile [ S.shrink0 ] ]
            ]
            [ proceedButton ]
        ]
        |> Dialog.reference


dismountedInfantryDialogHtmlId : String
dismountedInfantryDialogHtmlId =
    "order-unloaded-infantry"


dismountedInfantryDialog : List DismountedInfantry -> Dialog Msg
dismountedInfantryDialog passengers =
    let
        multiple : Bool
        multiple =
            List.length passengers > 1

        instruction : String
        instruction =
            if multiple then
                "these infantry can move or attack after unloading from this truck. choose one to order next."

            else
                "this infantry can move or attack after unloading from this truck. select it to give an order."

        infantryButton : Int -> DismountedInfantry -> Html Msg
        infantryButton index passenger =
            let
                label : String
                label =
                    if multiple then
                        Unit.name passenger.unit ++ " " ++ String.fromInt (index + 1)

                    else
                        Unit.name passenger.unit
            in
            Button.primary label (DismountedInfantryClicked passenger.unit.id)
                |> Button.withIcon (unitThumbnail UnloadPortrait passenger.unit)
                |> Button.fullWidth
                |> Button.toHtml
    in
    Dialog.make dismountedInfantryDialogHtmlId
        "order unloaded infantry"
        CancelTruckOrderClicked
        [ H.p
            []
            [ H.text instruction ]
        , H.div
            [ A.css
                [ S.row
                , S.g2
                ]
            ]
            (List.indexedMap infantryButton passengers)
        , H.div
            [ A.css
                [ S.row
                , S.flexWrap
                , S.g2
                ]
            ]
            [ Button.secondary "hold remaining infantry" HoldRemainingInfantryClicked
                |> Button.toHtml
            , Button.secondary "cancel truck order" CancelTruckOrderClicked
                |> Button.toHtml
            ]
        ]
        |> Dialog.reference


unloadCargoChecklist :
    Map
    -> List Unit
    -> PlayerNumber
    -> List Movement.Rule
    -> List Supply.GroundCrate
    -> List Coordinate
    -> UnloadChoice
    -> Html Msg
unloadCargoChecklist map units ownPlayer movementRules crates visibleTiles choice =
    let
        supplyCrates : List Supply.GroundCrate
        supplyCrates =
            visibleSupplyCrates visibleTiles crates

        unavailable : UnloadCargo -> Bool
        unavailable cargo =
            OrderPlanning.canSelectUnloadCargo
                map
                units
                ownPlayer
                movementRules
                supplyCrates
                cargo
                (OrderPlanning.ChoosingPassengers choice)
                |> IC.resolve unavailableResult

        unavailableResult : Maybe OrderPlanning.InvariantViolation -> Bool -> Bool
        unavailableResult violation available =
            (violation /= Nothing) || not available

        passengers : List Unit
        passengers =
            unloadingPassengers choice.truck units

        stock : List Supply.CargoStock
        stock =
            freightCargo units (UnloadingTruck.unitId choice.truck)

        unavailableCargo : List UnloadCargo
        unavailableCargo =
            List.filter unavailable
                (List.map (.id >> UnloadCargo.Passenger) passengers
                    ++ List.indexedMap (\index _ -> UnloadCargo.Crate index) stock
                )

        passengerCheckbox : Unit -> Html Msg
        passengerCheckbox unit =
            let
                cargo : UnloadCargo
                cargo =
                    UnloadCargo.Passenger unit.id
            in
            UnloadPassenger.toHtml
                { disabled = List.member cargo unavailableCargo
                , checked = List.member cargo choice.checked
                , onCheck = UnloadUnitToggled unit.id
                }
                unit

        choices : List (Html Msg)
        choices =
            passengerChoices ++ crateChoices

        passengerChoices : List (Html Msg)
        passengerChoices =
            List.map passengerCheckbox passengers

        crateChoices : List (Html Msg)
        crateChoices =
            List.indexedMap crateCheckbox stock

        crateCheckbox : Int -> Supply.CargoStock -> Html Msg
        crateCheckbox index crate =
            let
                label : String
                label =
                    Supply.cargoLabel crate.kind ++ " " ++ String.fromInt (index + 1)

                cargo : UnloadCargo
                cargo =
                    UnloadCargo.Crate index
            in
            Checkbox.new
                { label = label
                , checked = List.member cargo choice.checked
                , onCheck = UnloadCrateToggled index
                }
                |> Checkbox.disabled (List.member cargo unavailableCargo)
                |> Checkbox.card
                    [ H.img
                        [ A.src (Supply.cargoImage crate.kind)
                        , A.alt ""
                        , A.css
                            [ S.w20
                            , S.hAuto
                            , S.shrink0
                            ]
                        ]
                        []
                    , H.span
                        [ A.css
                            [ S.col
                            , S.g2
                            , S.minW0
                            ]
                        ]
                        [ H.span
                            [ A.css [ S.textGray5 ] ]
                            [ H.text label ]
                        , H.span
                            []
                            [ H.text (Supply.resourceLabel crate.kind ++ " " ++ String.fromInt crate.current ++ "/" ++ String.fromInt crate.maximum) ]
                        ]
                    ]

        unavailableContent : List (Html Msg)
        unavailableContent =
            if List.isEmpty unavailableCargo then
                []

            else
                [ H.p
                    [ A.css [ S.textGray4 ] ]
                    [ H.text "remaining cargo has no available unload space or insufficient supplies" ]
                ]

        cargoContent : List (Html Msg)
        cargoContent =
            cargoCards :: unavailableContent

        cargoCards : Html Msg
        cargoCards =
            H.div
                [ A.css
                    [ S.grid
                    , S.gridColumns "repeat(auto-fit, minmax(min(100%, 17rem), 1fr))"
                    , S.g3
                    ]
                ]
                choices
    in
    H.div
        [ A.css
            [ S.col
            , S.g3
            ]
        ]
        cargoContent


freightHandlingSummary : PlannedOrder.SupplyHandling -> String
freightHandlingSummary handling =
    case handling of
        PlannedOrder.PickingUpGroundFreight kind ->
            "pick up " ++ Supply.cargoLabel kind

        PlannedOrder.LoadingCrates count ->
            "load " ++ String.fromInt count

        PlannedOrder.LoadingCratesAfterFuelUnload count _ ->
            "unload fuel, load " ++ String.fromInt count

        PlannedOrder.UnloadingCrates exits ->
            "unload " ++ String.fromInt (List.length exits)


groundPickupDialog : Supply.GroundCrate -> Dialog Msg
groundPickupDialog freight =
    let
        label : String
        label =
            Supply.cargoLabel freight.stock.kind
    in
    Dialog.make groundPickupDialogHtmlId
        ("pick up " ++ label)
        EscapePressed
        [ H.p
            []
            [ H.text ("would you like this truck to pick up the " ++ label ++ " at its destination?")
            ]
        , Cargo.pickupPreview freight.stock
        , H.form
            [ A.attribute "method" "dialog"
            , A.css
                [ S.row
                , S.flexWrap
                , S.g3
                ]
            ]
            [ Button.primary "pick up" GroundFreightPickupClicked
                |> Button.toHtml
            , Button.secondary "leave on ground" DialogDismissed
                |> Button.toHtml
            ]
        ]


depotLoadingDialog : Model -> UnitId -> LoadingSource -> Dialog Msg
depotLoadingDialog model id source =
    let
        truck : Maybe Unit
        truck =
            ListUtil.find (\unit -> unit.id == id) model.units

        room : Int
        room =
            truck
                |> Maybe.map (depotLoadingRoom model)
                |> Maybe.withDefault 0

        cargoLabel : String
        cargoLabel =
            Supply.cargoPlural source.kind

        question : String
        question =
            case source.kind of
                ResourceKind.Supply ->
                    "how many crates would you like to load?"

                ResourceKind.Fuel ->
                    "how many drum loads should this truck take?"

        stock : Maybe Supply.Stock
        stock =
            source.stock

        resourceLabel : String
        resourceLabel =
            Supply.resourceLabel source.kind

        stockLabel : String
        stockLabel =
            case stock of
                Just known ->
                    String.fromInt known.current ++ " " ++ resourceLabel

                Nothing ->
                    "stock outside sight"

        capacity : Int
        capacity =
            Supply.cargoCapacity model.supplyRules source.kind

        loadAmount : Int -> Maybe Int
        loadAmount count =
            stock
                |> Maybe.map
                    (\known ->
                        min known.current (count * capacity)
                    )

        choice : Int -> Html Msg
        choice count =
            let
                buttonLabel : String
                buttonLabel =
                    if count == 0 then
                        "none"

                    else
                        String.fromInt count

                quantity : String
                quantity =
                    if count == 0 then
                        "—"

                    else
                        loadAmount count
                            |> Maybe.map String.fromInt
                            |> Maybe.withDefault "?"

                cargoName : String
                cargoName =
                    case source.kind of
                        ResourceKind.Supply ->
                            if count == 1 then
                                "supply crate"

                            else
                                "supply crates"

                        ResourceKind.Fuel ->
                            if count == 1 then
                                "fuel drum"

                            else
                                "fuel drums"

                quantityLabel : String
                quantityLabel =
                    case loadAmount count of
                        Just amount ->
                            String.fromInt amount ++ " " ++ resourceLabel

                        Nothing ->
                            "stock outside sight"

                accessibleLabel : String
                accessibleLabel =
                    if count == 0 then
                        "load none"

                    else
                        "load "
                            ++ String.fromInt count
                            ++ " "
                            ++ cargoName
                            ++ ", "
                            ++ quantityLabel

                berthFill : Int -> Html Msg
                berthFill index =
                    let
                        amount : Int
                        amount =
                            loadAmount count
                                |> Maybe.withDefault 0
                                |> (\total -> clamp 0 capacity (total - index * capacity))

                        percentage : Float
                        percentage =
                            100 * toFloat amount / toFloat capacity
                    in
                    H.div
                        [ A.css
                            [ S.flex1_1_0pct
                            , S.bgNightwood3
                            , S.h2
                            ]
                        ]
                        [ H.div
                            [ A.css
                                [ S.bgYellow4
                                , S.hFull
                                , S.widthPct percentage
                                ]
                            ]
                            []
                        ]

                berthFills : List (Html Msg)
                berthFills =
                    if (count > 0) && (stock /= Nothing) then
                        List.map berthFill [ 0, 1 ]

                    else
                        []
            in
            H.div
                [ A.css
                    [ S.col
                    , S.itemsCenter
                    , S.flex1_1_0pct
                    , S.minW0
                    , S.g3
                    ]
                ]
                [ Button.secondary buttonLabel (LoadCratesClicked id count)
                    |> Button.accessibleLabel accessibleLabel
                    |> Button.fullWidth
                    |> Button.toHtml
                , H.span
                    [ A.css
                        [ S.textGray5
                        , S.tabularNums
                        ]
                    ]
                    [ H.text quantity
                    ]
                , H.div
                    [ Aria.hidden True
                    , A.css
                        [ S.row
                        , S.g1
                        , S.wFull
                        , S.h2
                        ]
                    ]
                    berthFills
                ]

        stockDetails : List (Html Msg)
        stockDetails =
            if room == 0 then
                let
                    explanation : String
                    explanation =
                        case stock of
                            Just known ->
                                if known.current == 0 then
                                    "depot empty"

                                else
                                    "no cargo room"

                            Nothing ->
                                "no cargo room"
                in
                [ H.p
                    []
                    [ H.text explanation
                    ]
                ]

            else
                []

        actions : Html Msg
        actions =
            H.form
                [ A.attribute "method" "dialog"
                , A.css
                    [ S.row
                    , S.g3
                    ]
                ]
                (List.range 0 room
                    |> List.map choice
                )

        content : List (Html Msg)
        content =
            [ H.div
                [ A.css
                    [ S.row
                    , S.justifySpaceBetween
                    , S.flexWrap
                    , S.g2
                    ]
                ]
                [ H.span
                    []
                    [ H.text "depot"
                    ]
                , H.span
                    [ A.css
                        [ S.textGray5
                        , S.tabularNums
                        ]
                    ]
                    [ H.text stockLabel
                    ]
                ]
            , H.p
                []
                [ H.text question
                ]
            , actions
            ]
                ++ stockDetails
    in
    Dialog.make loadCratesDialogHtmlId
        ("load " ++ cargoLabel)
        EscapePressed
        content


chatDialog : Model -> () -> Maybe (Dialog Msg)
chatDialog model _ =
    GameChat.dialog
        { mobile = isMobileView model
        , sessionAvailable = sessionIsAvailable model
        }
        model.chat
        |> Maybe.map (Dialog.map ChatMsg)


{-| Dialogs derive from the rotation notice, inactivity warnings, the welcome briefing, chat, inspector help, the game menu, order guide, turn introduction, playback loss, or the active planning workflow.
-}
dialog : Model -> Maybe (Dialog Msg)
dialog model =
    MaybeUtil.lazyFirst
        [ rotationDialog model
        , inactivityDialog model
        , welcomeBriefingDialog model
        , chatDialog model
        , inspectionHelpDialog model
        , gameMenuDialog model
        , orderGuideDialog model
        , introductionDialog model
        , lossDialog model
        , planningDialog model
        ]


rotationDialog : Model -> () -> Maybe (Dialog Msg)
rotationDialog model _ =
    let
        isPortrait : Bool
        isPortrait =
            model.shared.screenSize.height
                > model.shared.screenSize.width
    in
    if isMobileView model && isPortrait then
        Just (MobileBattlefield.portraitDialog RotationNoticeCanceled)

    else
        Nothing


inactivityDialogHtmlId : String
inactivityDialogHtmlId =
    "game-inactivity-warning"


inactivityDialog : Model -> () -> Maybe (Dialog Msg)
inactivityDialog model _ =
    let
        warning : Inactivity.Model -> Int -> Dialog Msg
        warning activity seconds =
            let
                failure : List (Html Msg)
                failure =
                    case Inactivity.error activity of
                        Just message ->
                            [ H.p
                                []
                                [ H.text ("couldn’t confirm activity: " ++ message)
                                ]
                            ]

                        Nothing ->
                            []

                button : Html Msg
                button =
                    if Inactivity.pending activity then
                        Button.disabled "confirming…"
                            |> Button.toHtml

                    else
                        Button.primary "i’m still here" StillHereClicked
                            |> Button.toHtml

                content : List (Html Msg)
                content =
                    [ H.p
                        []
                        [ H.text "are you still playing?"
                        ]
                    , H.p
                        [ A.attribute "role" "timer" ]
                        [ H.text ("you will lose due to inactivity in " ++ String.fromInt seconds ++ "s")
                        ]
                    , button
                    ]

                body : List (Html Msg)
                body =
                    content ++ failure
            in
            Dialog.make inactivityDialogHtmlId "inactivity warning" StillHereClicked body
    in
    case inactivitySession model of
        Just session ->
            Inactivity.countdownSeconds model.shared.now session.inactivity
                |> Maybe.map (warning session.inactivity)

        Nothing ->
            Nothing


welcomeBriefingDialog : Model -> () -> Maybe (Dialog Msg)
welcomeBriefingDialog model _ =
    if model.welcomeBriefingPending then
        Just (WelcomeBriefing.dialog { onClose = WelcomeBriefingDismissed })

    else
        Nothing


inspectionHelpDialog : Model -> () -> Maybe (Dialog Msg)
inspectionHelpDialog model _ =
    Maybe.map
        (InspectionHelp.dialog
            { mobile = isMobileView model
            , stats = model.unitStats
            , onClose = DialogDismissed
            }
        )
        model.inspectionHelp


gameMenuDialog : Model -> () -> Maybe (Dialog Msg)
gameMenuDialog model _ =
    case model.menu of
        MainMenu ->
            GameMenu.dialog
                { resigning = pendingResignation model /= Nothing
                , mobile = isMobileView model
                }
                |> Dialog.map GameMenuMsg
                |> Just

        ConfirmingResignation destination ->
            Just
                (GameMenu.resignationDialog { goingHome = destination == GoHome }
                    |> Dialog.map GameMenuMsg
                )

        FeedbackMenu ->
            FeedbackView.dialog
                { mobile = isMobileView model }
                model.feedback
                |> Dialog.map FeedbackMsg
                |> Just

        AboutMenu ->
            Just (About.dialog { onClose = GameMenuMsg GameMenu.CloseClicked })

        SettingsMenu tab ->
            Just
                (Settings.dialog
                    { tab = tab
                    , mobile = isMobileView model
                    , skipIntroduction = model.skipTurnIntroduction
                    , skipLosses = model.skipUnitLossDialogs
                    , skipOrdersWarning = model.skipUnplannedUnitsWarning
                    , mute = model.shared.audioMute
                    , volumes = model.shared.audioVolumes
                    }
                    |> Dialog.map SettingsMsg
                )

        MobileOrdersHelp ->
            Just (OrderGuide.dialog (GameMenuMsg GameMenu.CloseClicked))

        FactoryOpen position _ ->
            if gameInProgress model && Factory.owns (ownPlayerNumber model) model.buildings position then
                FactoryDialog.dialog (factoryDetails position model)
                    |> Dialog.map FactoryMsg
                    |> Just

            else
                Nothing

        MenuClosed ->
            Nothing


orderGuideDialog : Model -> () -> Maybe (Dialog Msg)
orderGuideDialog model _ =
    if orderGuideOpen model then
        Just
            (OrderGuide.dialog DialogDismissed
                |> Dialog.onCancel EscapePressed
            )

    else
        Nothing


introductionDialog : Model -> () -> Maybe (Dialog Msg)
introductionDialog model _ =
    if showTurnIntroduction model then
        turnAnnouncement model
            |> Dialog.map TurnIntroductionMsg
            |> Just

    else
        Nothing


turnAnnouncement : Model -> Dialog TurnIntroduction.Msg
turnAnnouncement model =
    let
        showMatchMaking : Bool
        showMatchMaking =
            model.origin == GameOrigin.MatchMaking

        victory : String -> PlayerNumber -> Dialog TurnIntroduction.Msg
        victory caption winner =
            let
                winnerName : String
                winnerName =
                    Matchup.players model.matchup
                        |> ListUtil.find (\player -> player.playerNumber == winner)
                        |> Maybe.map .name
                        |> Maybe.withDefault (PlayerNumber.label winner)
            in
            TurnIntroduction.conclusion
                { headline = winnerName ++ " wins"
                , caption = caption
                , previousTurn = model.currentTurn.resolution
                , showMatchMaking = showMatchMaking
                }
    in
    case model.currentTurn.outcome of
        Just (GameOutcome.Victory winner) ->
            victory "the opposing army can no longer field combat units" winner

        Just (GameOutcome.Resignation winner) ->
            victory "the game ended by surrender" winner

        Just (GameOutcome.Inactivity (Just winner)) ->
            let
                caption : String
                caption =
                    if winner == ownPlayerNumber model then
                        "victory due to opponent inactivity"

                    else
                        "you lost due to inactivity"
            in
            victory caption winner

        Just (GameOutcome.Inactivity Nothing) ->
            TurnIntroduction.conclusion
                { headline = "draw"
                , caption = "both players were inactive"
                , previousTurn = model.currentTurn.resolution
                , showMatchMaking = showMatchMaking
                }

        Just GameOutcome.Draw ->
            TurnIntroduction.conclusion
                { headline = "draw"
                , caption = "neither army can field combat units"
                , previousTurn = model.currentTurn.resolution
                , showMatchMaking = showMatchMaking
                }

        Nothing ->
            TurnIntroduction.dialog
                { turnNumber = model.currentTurn.number
                , skipDialogs = model.skipTurnIntroduction
                , previousTurn = model.currentTurn.resolution
                , canReplay = CurrentTurn.canReplay model.currentTurn
                , matchup = model.matchup
                }


lossDialog : Model -> () -> Maybe (Dialog Msg)
lossDialog model _ =
    PlaybackPresentation.lossDialog
        { skipDialogs = model.skipUnitLossDialogs
        , players = Matchup.players model.matchup
        , ownPlayer = ownPlayerNumber model
        }
        (playback model)
        |> Maybe.map
            (\notice ->
                notice
                    |> Dialog.map UnitDeathMsg
                    |> Dialog.onOpened (LossDialogOpened (Dialog.htmlId notice))
            )


planningDialog : Model -> () -> Maybe (Dialog Msg)
planningDialog model _ =
    case TurnLifecycle.planning model.currentTurn.phase of
        Just (OrderPlanning.ConfirmingSubmission _) ->
            Just (submissionWarning model)

        Just (OrderPlanning.ChoosingPassengers choice) ->
            Just (unloadChecklist model choice)

        Just ((OrderPlanning.ChoosingDismountedInfantry _ _) as planning) ->
            Just
                (OrderPlanning.dismountedInfantryChoices model.units planning
                    |> dismountedInfantryDialog
                )

        Just (OrderPlanning.ChoosingCrates id source _) ->
            Just (depotLoadingDialog model id source)

        Just (OrderPlanning.ChoosingGroundFreight _ freight _) ->
            Just (groundPickupDialog freight)

        _ ->
            Nothing


factoryDetails : Coordinate -> Model -> FactoryDialog.Details
factoryDetails position model =
    let
        plan : Plan
        plan =
            shownFactoryPlan model

        units : List QueuedUnit
        units =
            List.filter (QueuedUnit.atFactory position) model.factory.units

        purchases : List ( Int, Plan.Purchase )
        purchases =
            Plan.purchases plan
                |> List.indexedMap Tuple.pair
                |> List.filter (\( _, purchase ) -> purchase.factory == position)

        deploymentRow : QueuedUnit -> FactoryDialog.DeploymentRow
        deploymentRow unit =
            let
                square : Maybe String
                square =
                    Plan.deploymentFor unit.id plan
                        |> Maybe.map describeSquare

                describeSquare : Plan.Deployment -> String
                describeSquare deployment =
                    case Direction.between position deployment.destination of
                        Just direction ->
                            Direction.label direction ++ " square"

                        Nothing ->
                            "factory square"
            in
            { unit = unit
            , square = square
            , canDeploy = not (List.isEmpty (Factory.deploymentSquares (factoryExitContext model) unit))
            }

        ( ready, building ) =
            List.partition QueuedUnit.isReady units
    in
    { player = ownPlayerNumber model
    , cash = factoryAvailableCash model
    , buildTurns = model.factory.buildTurns
    , catalog = model.factory.catalog
    , building = building
    , purchases = purchases
    , ready = List.map deploymentRow ready
    , editable = not (planningLocked model)
    }


submissionWarning : Model -> Dialog Msg
submissionWarning model =
    let
        missingUnits : List Unit
        missingUnits =
            unitsWithoutOrders model

        missingCount : Int
        missingCount =
            List.length missingUnits

        mobile : Bool
        mobile =
            isMobileView model

        mobileSizing : S.Style
        mobileSizing =
            if mobile then
                S.batch
                    [ S.flex1
                    , S.minH0
                    ]

            else
                S.none

        listSizing : S.Style
        listSizing =
            if mobile then
                mobileSizing

            else
                S.maxH35Viewport

        unitRow : Unit -> Html Msg
        unitRow unit =
            H.li
                [ A.css
                    [ S.row
                    , S.itemsCenter
                    , S.g2
                    ]
                ]
                [ unitThumbnail SubmissionPortrait unit
                , H.text (Unit.name unit)
                ]

        warning : String
        warning =
            if missingCount == 1 then
                "1 unit has no orders. it will hold position if you submit this turn."

            else
                String.fromInt missingCount
                    ++ " units have no orders. they will hold position if you submit this turn."
    in
    Dialog.make partialOrdersDialogHtmlId
        "units without orders"
        SubmissionCancelled
        [ H.form
            [ A.attribute "method" "dialog"
            , A.css
                [ S.col
                , S.g3
                , mobileSizing
                ]
            ]
            [ H.p
                [ A.css [ S.shrink0 ] ]
                [ H.text warning ]
            , H.ul
                [ A.tabindex 0
                , Aria.role Aria.List
                , Aria.label "units that will hold position"
                , A.css
                    [ S.listNone
                    , S.m0
                    , S.p2
                    , S.bgNightwood3
                    , S.indentStrong
                    , S.textGray5
                    , S.overflowAuto
                    , listSizing
                    ]
                ]
                (List.map unitRow missingUnits)
            , H.div
                [ A.css
                    [ S.row
                    , S.flexWrap
                    , S.itemsCenter
                    , S.g3
                    , S.shrink0
                    ]
                ]
                [ Button.secondary "keep planning" SubmissionCancelled
                    |> Button.toHtml
                , Button.primary "submit anyway" SubmissionConfirmed
                    |> Button.toHtml
                , Checkbox.new
                    { label = "skip this dialog"
                    , checked = model.skipUnplannedUnitsWarning
                    , onCheck = SkipUnplannedUnitsWarningChanged
                    }
                    |> Checkbox.toHtml
                        [ H.text "skip this dialog" ]
                ]
            ]
        ]


surrenderState : Model -> TurnControls.SurrenderState
surrenderState model =
    if pendingResignation model /= Nothing then
        TurnControls.SurrenderPending

    else if canSurrender model then
        TurnControls.SurrenderAvailable

    else
        TurnControls.SurrenderUnavailable


turnSubmitLabel : Model -> String
turnSubmitLabel model =
    if model.currentTurn.outcome /= Nothing then
        "game over"

    else if not (sessionIsAvailable model) then
        "game unavailable"

    else
        TurnLifecycle.toLabel model.currentTurn.phase


turnPanel : Model -> Html Msg
turnPanel model =
    let
        zoomPercent : Int
        zoomPercent =
            round ((BattlefieldNavigation.camera model.navigation).zoom * 100)
    in
    TurnControls.panel
        [ Lazy.lazy2 turnSubmit (turnActivity model) (turnSubmitLabel model)
        , Lazy.lazy viewControls zoomPercent
        , TurnControls.surrender (surrenderState model)
            |> H.map TurnControlsMsg
        ]


displayedTurnNumber : Model -> Int
displayedTurnNumber model =
    if
        (model.currentTurn.outcome /= Nothing)
            && not (GameOutcome.interruptsPlayback model.currentTurn.outcome)
    then
        model.currentTurn.number - 1

    else
        model.currentTurn.number


turnSubmit : TurnControls.Activity -> String -> Html Msg
turnSubmit activity submitLabel =
    TurnControls.submit activity submitLabel
        |> H.map TurnControlsMsg


battlefieldNotification : Model -> Maybe (Html Msg)
battlefieldNotification model =
    case factoryDeploymentSquares model of
        Just _ ->
            Just (factoryDeploymentPrompt (requestErrorCard model))

        Nothing ->
            requestErrorCard model


factoryDeploymentPrompt : Maybe (Html Msg) -> Html Msg
factoryDeploymentPrompt requestError =
    H.div
        [ A.css [ S.col, S.g2 ] ]
        [ Maybe.withDefault (H.text "") requestError
        , H.div
            [ A.css [ S.row, S.itemsCenter, S.g2, S.p2, S.bgGray1, S.outdent ]
            ]
            [ H.span
                [ Aria.role Aria.Status ]
                [ H.text "choose a deployment square" ]
            , Button.secondary "cancel" CancelOrderClicked
                |> Button.toHtml
            ]
        ]


requestErrorCard : Model -> Maybe (Html Msg)
requestErrorCard model =
    let
        details : Maybe RequestErrorDetails
        details =
            case model.currentTurn.error of
                Just (CurrentTurn.SubmissionError message) ->
                    Just
                        { title = "couldn’t submit turn"
                        , message = message
                        , guidance = "your orders are still here."
                        , retryEnabled = not (hasDialog model || planningLocked model)
                        }

                Just (CurrentTurn.PollError message) ->
                    Just
                        { title = "couldn’t update game"
                        , message = message
                        , guidance = "retrying automatically…"
                        , retryEnabled = not model.currentTurn.refreshing && gameInProgress model
                        }

                Just (CurrentTurn.ResignationError message) ->
                    Just
                        { title = "couldn’t surrender"
                        , message = message
                        , guidance = "your surrender has not been confirmed."
                        , retryEnabled = canSurrender model
                        }

                _ ->
                    Nothing

        card : RequestErrorDetails -> Html Msg
        card failure =
            RequestError.toHtml
                { title = failure.title
                , message = failure.message
                , guidance = failure.guidance
                , retryEnabled = failure.retryEnabled
                , onRetry = RequestRetryClicked
                , onDismiss = RequestErrorDismissed
                }
    in
    case Maybe.map card details of
        Just notification ->
            Just notification

        Nothing ->
            GameChat.notification model.chat
                |> Maybe.map (H.map ChatMsg)



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


keyCommands : Model -> KeyCmd Msg
keyCommands model =
    let
        orderShortcuts : KeyCmd Msg
        orderShortcuts =
            case orderMenuUnit model of
                Just unit ->
                    OrderMenu.keyCommands model.map model.buildings (orderMenuChoices model unit)
                        |> KeyCmd.map OrderMenuMsg

                Nothing ->
                    KeyCmd.none

        navigation : List (KeyCmd Msg)
        navigation =
            if hasDialog model then
                []

            else
                case currentSelection model of
                    Just (UnitSelection { interaction }) ->
                        case interaction of
                            ChoosingDirection _ ->
                                [ KeyCmd.leftGamerKeys (DirectionKeyPressed DirectionEnum.West)
                                , KeyCmd.rightGamerKeys (DirectionKeyPressed DirectionEnum.East)
                                , KeyCmd.upGamerKeys (DirectionKeyPressed DirectionEnum.North)
                                , KeyCmd.downGamerKeys (DirectionKeyPressed DirectionEnum.South)
                                ]

                            ChoosingMove _ ->
                                [ KeyCmd.leftGamerKeys (PathDirectionKeyPressed DirectionEnum.West)
                                , KeyCmd.rightGamerKeys (PathDirectionKeyPressed DirectionEnum.East)
                                , KeyCmd.upGamerKeys (PathDirectionKeyPressed DirectionEnum.North)
                                , KeyCmd.downGamerKeys (PathDirectionKeyPressed DirectionEnum.South)
                                , KeyCmd.enter PathEnterPressed
                                ]

                            ChoosingIndirectFire _ ->
                                []

                            OrderMenu _ ->
                                [ KeyCmd.upGamerKeys PreviousOrderPressed
                                , KeyCmd.downGamerKeys NextOrderPressed
                                ]

                    Just (Inspecting _) ->
                        panNavigation ()

                    Nothing ->
                        panNavigation ()

        camera : KeyCmd Msg
        camera =
            [ KeyCmd.plus ZoomInKeyPressed
            , KeyCmd.minus ZoomOutKeyPressed
            ]
                |> KeyCmd.batch

        submission : KeyCmd Msg
        submission =
            if canSubmitWithKeyboard model then
                KeyCmd.enter SubmitKeyPressed |> KeyCmd.cmd

            else
                KeyCmd.none

        unitSelection : KeyCmd Msg
        unitSelection =
            if hasDialog model || planningLocked model || orderingFactoryDeployment model then
                KeyCmd.none

            else
                KeyCmd.period NextUnorderedUnitKeyPressed

        chatShortcut : KeyCmd Msg
        chatShortcut =
            if canOpenDialog model then
                KeyCmd.c (ChatMsg GameChat.OpenShortcutPressed)
                    |> KeyCmd.firstPress
                    |> KeyCmd.outsideTextEntry

            else
                KeyCmd.none
    in
    if hasDialog model || combatEncounter model /= Nothing then
        KeyCmd.none

    else
        KeyCmd.batch
            [ KeyCmd.escape EscapePressed
            , orderShortcuts
            , camera
            , unitSelection
            , submission
            , chatShortcut
            , KeyCmd.batch navigation
            ]


panNavigation : () -> List (KeyCmd Msg)
panNavigation _ =
    [ KeyCmd.leftGamerKeys PanLeftKeyPressed
    , KeyCmd.rightGamerKeys PanRightKeyPressed
    , KeyCmd.upGamerKeys PanUpKeyPressed
    , KeyCmd.downGamerKeys PanDownKeyPressed
    ]


{-| Only a press begun outside a dialog may advance combat on release.
-}
combatEnterShortcut : Model -> Sub Msg
combatEnterShortcut model =
    if not (hasDialog model) && (combatEncounter model /= Nothing) then
        let
            firstPress : Bool -> Decode.Decoder Msg
            firstPress repeated =
                if repeated then
                    Decode.fail "held enter key"

                else
                    Decode.at [ "target", "tagName" ] Decode.string
                        |> Decode.andThen outsideControl

            outsideControl : String -> Decode.Decoder Msg
            outsideControl tag =
                if List.member tag [ "INPUT", "TEXTAREA", "SELECT", "BUTTON" ] then
                    Decode.fail "control handles its own enter key"

                else
                    HtmlEvent.enter CombatEnterPressed
        in
        Browser.Events.onKeyDown
            (Decode.field "repeat" Decode.bool
                |> Decode.andThen firstPress
            )

    else
        Sub.none


subscriptions : Model -> Sub Msg
subscriptions model =
    let
        reportTicks : Sub Msg
        reportTicks =
            if List.isEmpty model.planningReports.pending then
                Sub.none

            else
                Time.every 1000 PlanningErrorReportTick

        routeEdgeFrames : Sub Msg
        routeEdgeFrames =
            case routeEdgePan model of
                Just _ ->
                    Browser.Events.onAnimationFrameDelta RouteEdgeFrameElapsed

                Nothing ->
                    Sub.none
    in
    Sub.batch
        [ ScreenSize.subscription WindowResized
        , Sub.map ChatMsg GameChat.subscriptions
        , combatEnterShortcut model
        , reportTicks
        , Time.every AnimationFrame.intervalMs AnimationTimerElapsed
        , CurrentTurn.subscriptions
            (model.battlefieldViewport /= Nothing)
            model.currentTurn
            |> Sub.map CurrentTurnMsg
        , BattlefieldNavigation.subscriptions model.navigation
            |> Sub.map BattlefieldNavigationMsg
        , routeEdgeFrames
        ]
