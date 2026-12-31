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
import Api.Enum.ExitCrate as ExitCrate
import Api.Enum.InactivityRenewalReason as RenewalReason exposing (InactivityRenewalReason)
import Api.Enum.PlayerNumber as PlayerNumberEnum exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind
import Api.Enum.TurnEventKind as TurnEventKind
import Api.Enum.UnitKind as UnitKind
import Api.InputObject
import Api.Mutation
import Api.Object
import Api.Object.GameEntry as GameEntryApi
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
import Fightlines.Page.GamePage.CargoPickup as CargoPickup exposing (CargoSelection)
import Fightlines.Page.GamePage.Menu as Menu
    exposing
        ( Menu(..)
        , ResignationDestination(..)
        )
import Fightlines.Page.GamePage.PollStatus as PollStatus exposing (PollStatus)
import Fightlines.Page.GamePage.Snapshot as Snapshot exposing (Snapshot)
import Fightlines.PlanningReports as PlanningReports exposing (PlanningReports)
import Fightlines.Route as Route
import Fightlines.View.About as About
import Fightlines.View.CargoPicker as CargoPicker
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
import Game.AnimationFrame as AnimationFrame
import Game.ArmyStyle exposing (ArmyStyle)
import Game.Assets as Assets
import Game.BattlefieldNavigation as BattlefieldNavigation
import Game.BattlefieldSnapshot as BattlefieldSnapshot
import Game.Building as Building exposing (Building)
import Game.Camera as Camera
import Game.CargoChoice exposing (CargoChoice)
import Game.Chat as Chat
import Game.CombatTheaterCalibrations as CombatTheaterCalibrations
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.CurrentTurn as CurrentTurn
import Game.DestinationFeedback exposing (DestinationFeedback(..))
import Game.Direction as Direction
import Game.DirectionPlanning as DirectionPlanning
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory as Factory
import Game.Factory.DeploymentFuel as DeploymentFuel
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.QueuedUnit as QueuedUnit exposing (QueuedUnit)
import Game.Finances as Finances exposing (Finances)
import Game.Inactivity as Inactivity
import Game.IndirectFirePlanning as IndirectFirePlanning
import Game.Inspection as Inspection exposing (Inspection(..))
import Game.Map as Map exposing (Map)
import Game.MapId as MapId
import Game.Matchup as Matchup
    exposing
        ( Matchup
        )
import Game.MovePlanning as MovePlanning exposing (MovePlanning)
import Game.Movement as Movement
import Game.OrderDependencies as OrderDependencies
import Game.OrderPlanning as OrderPlanning
import Game.Outcome as GameOutcome exposing (GameOutcome)
import Game.PlannedOrder as PlannedOrder
    exposing
        ( PlannedOrder
        , UnloadOrder
        )
import Game.PlannedTransport as PlannedTransport exposing (DismountedInfantry)
import Game.PlaybackAudio as PlaybackAudio
import Game.PlaybackPresentation as PlaybackPresentation
import Game.PlayerNumber as PlayerNumber
import Game.Purse as Purse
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
import Game.Unit.Fuel exposing (Fuel)
import Game.Unit.Location as Location
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitOrder as UnitOrder
import Game.UnitStats exposing (UnitStats)
import Game.UnloadCargo as UnloadCargo exposing (UnloadCargo)
import Game.UnloadPlanning as UnloadPlanning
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
import Game.View.BattlefieldWorkspace as BattlefieldWorkspace exposing (BattlefieldViewport)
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


type alias Model =
    { session : GameSession
    , currentTurn : CurrentTurn.Model
    , feedback : Feedback.Draft
    , chat : Chat.Model
    , shared : Shared.Model
    , origin : GameOrigin
    , welcomeBriefing : Briefing
    , skipTurnIntroduction : Bool
    , skipUnplannedUnitsWarning : Bool
    , skipUnitLossDialogs : Bool
    , automaticallyCloseCombatTheater : Bool
    , name : String
    , mapType : MapId
    , matchup : Matchup
    , finances : Finances
    , factory : Factory.Snapshot
    , factoryDiscoveryDismissed : Bool
    , map : Map
    , units : List Unit
    , buildings : List Building
    , supplyCrates : List Supply.GroundCrate
    , supplyRules : Supply.Rules
    , visibleTiles : List Coordinate
    , movementRules : List Movement.Rule
    , navigation : BattlefieldNavigation.Model
    , battlefieldViewport : Maybe BattlefieldViewport
    , pendingUnitPan : Maybe UnitId
    , frame : AnimationFrame.Frame
    , menu : Menu
    , inspectionHelp : Maybe InspectionHelp.Help
    , unitStats : List UnitStats
    , mobileTab : MobileBattlefield.Tab
    , planningReports : PlanningReports
    }


type Briefing
    = BriefingClosed
    | BriefingOpen (Maybe WelcomeBriefing.Topic)


type alias WorkspaceLayout =
    { inspectorOpen : Bool
    , activity : TurnControls.Activity
    , outcome : Maybe GameOutcome
    , playing : Bool
    }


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


type FactoryTarget
    = OccupyingUnit
    | OccupiedFactory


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
    | UnorderedUnitHeaderSizeReceived UnitId (Result Browser.Dom.Error Browser.Dom.Element)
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
    | CargoChoiceToggled CargoChoice Bool
    | CargoPickupConfirmed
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
    | FactoryTargetClicked UnitId FactoryTarget
    | FactoryMsg FactoryDialog.Msg
    | EscapePressed
    | WelcomeBriefingMsg WelcomeBriefing.Msg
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


init :
    LobbyId
    -> Shared.Model
    -> GameOrigin
    -> Flags
    -> ( Model, Eff Msg )
init lobbyId shared origin flags =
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

        briefing : Briefing
        briefing =
            if welcomeBriefingDismissed || (flags.snapshot.turn.outcome /= Nothing) then
                BriefingClosed

            else
                BriefingOpen Nothing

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

        ( factoryDiscoveryDismissed, factoryDiscoveryError ) =
            Preference.load
                { key = factoryDiscoveryKey lobbyId
                , decoder = Decode.bool
                , defaultValue = False
                }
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
                    |> Shared.maybeAddError factoryDiscoveryError
            , origin = origin
            , welcomeBriefing = briefing
            , skipTurnIntroduction = skipTurnIntroduction
            , skipUnplannedUnitsWarning = skipUnplannedUnitsWarning
            , skipUnitLossDialogs = skipLossDialogs
            , automaticallyCloseCombatTheater = automaticallyCloseCombatTheater
            , name = flags.snapshot.battlefield.name
            , mapType = flags.snapshot.battlefield.mapType
            , matchup = flags.matchup
            , finances = flags.snapshot.finances
            , factory = flags.snapshot.factory.stock
            , factoryDiscoveryDismissed = factoryDiscoveryDismissed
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
            , pendingUnitPan = Nothing
            , frame = AnimationFrame.first
            , feedback = Feedback.init
            , menu = MenuClosed
            , inspectionHelp = Nothing
            , mobileTab = MobileBattlefield.Orders
            , planningReports = PlanningReports.init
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
                |> SS.with (GameEntryApi.snapshot Snapshot.selection)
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


factoryDiscoveryKey : LobbyId -> String
factoryDiscoveryKey lobbyId =
    "factoryDiscoveryDismissed:" ++ LobbyId.toString lobbyId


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


loadingAtFactory : Plan -> List PlannedOrder -> UnitId -> Bool
loadingAtFactory plan orders id =
    let
        passengers : List UnitId
        passengers =
            List.concatMap PlannedOrder.factoryPassengers orders
    in
    List.member id passengers || List.member id (Plan.preloadedPassengers plan)


factoryCrates : Coordinate -> Model -> Factory.Crates
factoryCrates position model =
    Factory.cratesAt
        position
        model.factory
        (shownFactoryPlan model)
        (plannedOrders model)


crateDeploymentSquares :
    Coordinate
    -> Factory.Crates
    -> Model
    -> List Coordinate
crateDeploymentSquares position crates model =
    if crates.available <= 0 then
        []

    else
        UnloadPlanning.crateSquares position
            { map = model.map
            , units = model.units
            , player = ownPlayerNumber model
            , freight = visibleSupplyCrates model.visibleTiles model.supplyCrates
            , orders = plannedOrders model
            , deployments =
                shownFactoryPlan model
                    |> Plan.crateDeployments
                    |> List.map .destination
            }
            |> List.filter
                (Factory.canDeployCrate
                    model.supplyRules
                    model.map
                    model.movementRules
                    (model.units ++ deploymentPassengers model)
                    (plannedOrders model)
                    (reinforcements model)
                )


activeCargoSelection : Model -> Maybe CargoSelection
activeCargoSelection model =
    case model.menu of
        LoadingTruck queued choices ->
            truckLoading model queued choices |> Maybe.map .selection

        _ ->
            TurnLifecycle.planning model.currentTurn.phase
                |> Maybe.andThen (cargoSelection model)


cargoSelection : Model -> OrderPlanning.Model -> Maybe CargoSelection
cargoSelection model =
    CargoPickup.selection (ownPlayerNumber model) (cargoContext model)


cargoContext : Model -> CargoPickup.Context
cargoContext model =
    { units = planningUnits model
    , factory = model.factory
    , factoryPlan = shownFactoryPlan model
    , reinforcements = reinforcements model
    , supplyRules = model.supplyRules
    , unitStats = model.unitStats
    }


type alias TruckLoading =
    { selection : CargoSelection
    , preview : CargoPicker.TruckPreview
    }


truckLoading : Model -> QueuedUnit -> List CargoChoice -> Maybe TruckLoading
truckLoading model queued choices =
    let
        prepare : Unit -> Movement.Rule -> Fuel -> TruckLoading
        prepare truck rule fuel =
            let
                available : Int
                available =
                    DeploymentFuel.available queued.factory (deploymentFuel model)

                forDrums : Int
                forDrums =
                    max 0 (available - fuel.current)

                rate : Movement.FuelBudget
                rate =
                    Movement.fuelForCargo rule (List.length choices) fuel
            in
            { selection =
                CargoPickup.preloadSelection (ownPlayerNumber model)
                    (cargoContext model)
                    (plannedOrders model)
                    queued.factory
                    { room = truck.cargoCapacity
                    , fuel = forDrums
                    , selected = choices
                    }
            , preview =
                { truck = truck
                , fuel = fuel
                , road = rate.roadPerTile
                , other = rate.ordinaryPerTile
                , available = available
                , remaining = forDrums - Plan.drumFuel (CargoPickup.preload choices)
                }
            }

        preview : Maybe Unit
        preview =
            factoryUnitPreview model queued

        tank : Maybe Fuel
        tank =
            preview |> Maybe.andThen .resources |> Maybe.andThen .fuel
    in
    Maybe.map3 prepare
        preview
        (Movement.ruleFor queued.kind model.movementRules)
        tank


skipEmptyPickup :
    Model
    -> OrderPlanning.Model
    -> InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
skipEmptyPickup model planning =
    let
        hasRoom : OrderPlanning.Model -> Bool
        hasRoom pickup =
            cargoSelection model pickup
                |> Maybe.map (\cargo -> cargo.room > 0)
                |> Maybe.withDefault False
    in
    case planning of
        OrderPlanning.ChoosingPassengers choice ->
            let
                truckId : UnitId
                truckId =
                    UnloadingTruck.unitId choice.truck

                units : List Unit
                units =
                    unloadUnits model

                hasCargo : Unit -> Bool
                hasCargo unit =
                    (unit.id == truckId)
                        && PlannedTransport.hasCargo units unit
            in
            if List.any hasCargo units then
                IC.happy planning

            else
                OrderPlanning.skipUnloading
                    model.map
                    (planningUnits model)
                    (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                    (buildingsWithAvailableFuel model)
                    planning
                    |> IC.andThen (skipEmptyPickup model)

        OrderPlanning.ChoosingDeploymentCargo _ ->
            if hasRoom planning then
                IC.happy planning

            else
                IC.happy (OrderPlanning.dismissDialog planning)

        OrderPlanning.ChoosingCargo _ source pickup ->
            let
                hasCargo : Bool
                hasCargo =
                    case source of
                        OrderPlanning.AtBuilding (OrderPlanning.FactoryLoading position) Nothing ->
                            CargoPickup.hasFactoryCargo
                                model.factory
                                (shownFactoryPlan model)
                                pickup.drafts.orders
                                position

                        _ ->
                            True
            in
            if hasCargo && hasRoom planning then
                IC.happy planning

            else
                OrderPlanning.dismissDialog planning
                    |> OrderPlanning.promptDismountedOrders model.map (planningUnits model)

        _ ->
            IC.happy planning


finishCargoPickup : Model -> ( Model, Eff Msg )
finishCargoPickup model =
    model
        |> mapCheckedPlanning
            (OrderPlanning.confirmCargoPickup
                model.supplyRules.fuelDrumCapacity
                >> IC.andThen
                    (OrderPlanning.promptDismountedOrders
                        model.map
                        (planningUnits model)
                    )
            )
        |> resetMobileTab (selectedUnitId model)
        |> centerDismountOrder (selectedUnitId model)
        |> focusDeploymentOrder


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
        checked :
            InvariantCheck
                OrderPlanning.InvariantViolation
                CurrentTurn.Model
        checked =
            CurrentTurn.mapPlanning
                (orderUnits model)
                (transition >> IC.andThen (skipEmptyPickup model))
                model.currentTurn

        applyChecked :
            Maybe OrderPlanning.InvariantViolation
            -> CurrentTurn.Model
            -> Model
        applyChecked violation currentTurn =
            model
                |> setCurrentTurn currentTurn
                |> prepareOrderMenu model
                |> recordPlanningViolation violation
    in
    IC.resolve applyChecked checked


recordPlanningViolation : Maybe OrderPlanning.InvariantViolation -> Model -> Model
recordPlanningViolation violation model =
    case violation of
        Just failure ->
            case PlanningReports.record model.currentTurn.number failure model.planningReports of
                Just reports ->
                    { model | planningReports = reports }
                        |> mapShared
                            (Shared.addError
                                (Error.OrderPlanningInvariantViolated failure)
                            )

                Nothing ->
                    model

        Nothing ->
            model


reportPlanningViolations : LobbyId -> Time.Posix -> Model -> ( Model, Eff Msg )
reportPlanningViolations lobbyId now model =
    let
        entry :
            PlanningReports.PlanningReport
            -> { turnNumber : Int, details : String }
        entry report =
            { turnNumber = report.turnNumber
            , details = Shared.planningErrorDetails report.violation
            }
    in
    case PlanningReports.takeBatch now model.planningReports of
        Just batch ->
            ( { model | planningReports = batch.remaining }
            , Api.Mutation.reportPlanningErrors
                { input =
                    { gameId = LobbyId.toString lobbyId
                    , clientVersion = AppVersion.current
                    , errors = List.map entry batch.entries
                    }
                }
                |> ApiRequest.mutationRequest
                |> E.request PlanningErrorReportReceived
            )

        Nothing ->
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
            ChoosingFactoryTarget id ->
                ( setMenu MenuClosed model
                , E.focus
                    { htmlId = Battlefield.unitHtmlId id }
                    FocusCompleted
                )

            FactoryOpen position _ ->
                closeFactoryDialog position model

            LoadingTruck queued _ ->
                E.withOut (openFactory queued.factory (Just (Factory.StoredUnit queued.id)) model)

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
                    >> OrderPlanning.promptDismountedOrders model.map (planningUnits model)
                )
            |> resetMobileTab (selectedUnitId model)
            |> centerDismountOrder (selectedUnitId model)
            |> focusDeploymentOrder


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
                    , units = planningUnits model
                    , ownPlayer = ownPlayerNumber model
                    , movementRules = model.movementRules
                    , reinforcement = reinforcement model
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
            OrderPlanning.selectedUnitFromSelection (planningUnits model) selection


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
                |> Maybe.andThen (reinforcement model)
                |> Maybe.map .unit


{-| Project factory crates onto the trucks that carry them at departure.
Keep the original units for the unload checklist and playback.
-}
planningUnits : Model -> List Unit
planningUnits model =
    let
        crates : List Supply.GroundCrate
        crates =
            Factory.deployedCrates model.supplyRules (shownFactoryPlan model)

        loadTruck : Unit -> Unit
        loadTruck unit =
            if isOwnUnit model unit && (unit.kind == UnitKind.Truck) then
                loadAtExit crates unit

            else
                unit

        units : List Unit
        units =
            if List.isEmpty crates then
                model.units

            else
                List.map loadTruck model.units
    in
    units ++ deploymentPassengers model


{-| A saved deployment with unloads participates in order dependencies.
Keep these trucks out of opening occupancy and automatic holds.
-}
orderUnits : Model -> List Unit
orderUnits model =
    unitsWithActiveDeployment model ++ List.map .unit (reinforcements model)


{-| Only factory preloads are available for unloading. A separate crate
picked up at the exit or placed onto an existing truck stays aboard.
-}
unloadUnits : Model -> List Unit
unloadUnits model =
    case placedDeployment model of
        Just draft ->
            let
                count : Int
                count =
                    case draft.preload of
                        Just cargo ->
                            cargo.crates + List.length cargo.drums

                        Nothing ->
                            0

                available : Unit
                available =
                    Unit.mapResources
                        (\resources ->
                            { resources
                                | supplyCargo = List.take count resources.supplyCargo
                            }
                        )
                        draft.unit
            in
            available :: model.units ++ deploymentPassengers model

        Nothing ->
            model.units


{-| Project passengers for fuel, boarding and dismount planning.
-}
deploymentPassengers : Model -> List Unit
deploymentPassengers model =
    let
        aboard : UnitId -> Maybe Plan.Preload -> List Unit
        aboard truck cargo =
            let
                passenger : UnitId -> Maybe Unit
                passenger id =
                    ListUtil.find (\unit -> unit.id == id) model.factory.units
                        |> Maybe.andThen
                            (Factory.previewUnit
                                (ownPlayerNumber model)
                                model.unitStats
                                DeploymentFuel.empty
                            )
                        |> Maybe.map (Unit.setLocation (Location.Aboard truck))
            in
            Plan.passengerIds cargo |> List.filterMap passenger

        active : List Unit
        active =
            case placedDeployment model of
                Just draft ->
                    aboard draft.unit.id draft.preload

                Nothing ->
                    []

        saved : Plan.Deployment -> List Unit
        saved entry =
            aboard entry.unitId entry.preload
    in
    active ++ List.concatMap saved (Plan.deployments (shownFactoryPlan model))


placedDeployment : Model -> Maybe OrderPlanning.PlacedDeployment
placedDeployment model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.placedDeployment


loadAtExit : List Supply.GroundCrate -> Unit -> Unit
loadAtExit crates unit =
    case ListUtil.find (\crate -> Just crate.position == Unit.mapPosition unit) crates of
        Just crate ->
            Factory.loadCrate crate.stock unit

        Nothing ->
            unit


deploymentFreight : Model -> List Supply.GroundCrate
deploymentFreight model =
    Factory.deployedCrates model.supplyRules (shownFactoryPlan model)
        ++ visibleSupplyCrates model.visibleTiles model.supplyCrates


unitsWithActiveDeployment : Model -> List Unit
unitsWithActiveDeployment model =
    case factoryOrderUnit model of
        Just unit ->
            planningUnits model ++ [ unit ]

        Nothing ->
            planningUnits model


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
                (reinforcements model)
                model.map
                (planningUnits model)
                (ownPlayerNumber model)
                model.movementRules
                (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                (buildingsWithAvailableFuel model)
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


{-| Only hide freight actually taken from the exit. Factory cargo
is already aboard before this separate choice.
-}
loadedTruckExits : Model -> List Coordinate
loadedTruckExits model =
    let
        plan : Plan
        plan =
            shownFactoryPlan model

        placed : List Coordinate
        placed =
            Plan.crateDeployments plan |> List.map .destination

        takesCrate : Factory.Reinforcement -> Bool
        takesCrate entry =
            let
                exit : Coordinate
                exit =
                    entry.deployment.destination
            in
            case entry.deployment.exitCrate of
                Just ExitCrate.Load ->
                    True

                Just ExitCrate.Leave ->
                    False

                Nothing ->
                    (entry.unit.kind == UnitKind.Truck)
                        && List.member exit placed

        saved : List Coordinate
        saved =
            reinforcements model
                |> List.filter takesCrate
                |> List.map (.deployment >> .destination)

        loadedExit : OrderPlanning.PlacedDeployment -> Maybe Coordinate
        loadedExit draft =
            if draft.exitCrate == Just ExitCrate.Load then
                Unit.mapPosition draft.unit

            else
                Nothing
    in
    case placedDeployment model |> Maybe.andThen loadedExit of
        Just position ->
            position :: saved

        Nothing ->
            saved


crateLoadsOntoTruck : Model -> Plan.CrateDeployment -> Bool
crateLoadsOntoTruck model =
    let
        existing : List Coordinate
        existing =
            model.units
                |> List.filter (\unit -> unit.kind == UnitKind.Truck)
                |> List.filterMap Unit.mapPosition

        exits : List Coordinate
        exits =
            existing ++ loadedTruckExits model
    in
    \crate -> List.member crate.destination exits


plannedFreightUnloads : Model -> List Battlefield.FreightUnload
plannedFreightUnloads model =
    let
        units : List Unit
        units =
            orderUnits model

        drops : List Plan.CrateDeployment
        drops =
            Plan.crateDeployments (shownFactoryPlan model)
                |> List.filter (not << crateLoadsOntoTruck model)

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

        factoryDrop : Plan.CrateDeployment -> Battlefield.FreightUnload
        factoryDrop deployment =
            { kind = ResourceKind.Supply
            , origin = deployment.factory
            , destination = deployment.destination
            }
    in
    List.concatMap truckUnloads (plannedOrders model)
        ++ List.map factoryDrop drops


focusedOrder : Model -> Maybe UnitOrder.MenuOption
focusedOrder model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.focusedOrder


orderMenuUnit : Model -> Maybe Unit
orderMenuUnit model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen
            (OrderPlanning.orderMenuUnit model.map (planningUnits model))


activeOrderMenu : Model -> Maybe OrderMenu.Choices
activeOrderMenu model =
    orderMenuFor model (OrderPlanning.orderMenuUnit model.map (planningUnits model))


orderMenuFor :
    Model
    -> (OrderPlanning.Model -> Maybe Unit)
    -> Maybe OrderMenu.Choices
orderMenuFor model menuUnit =
    let
        choices : OrderPlanning.Model -> Maybe OrderMenu.Choices
        choices planning =
            Maybe.map2 OrderMenu.Choices
                (menuUnit planning)
                (OrderPlanning.orderMenu planning |> Maybe.andThen .choices)
    in
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen choices


{-| Resolve choices after a planning edit has reconciled deployments.
Focus changes, guide toggles and redraws reuse the open menu.
-}
prepareOrderMenu : Model -> Model -> Model
prepareOrderMenu before model =
    case ( TurnLifecycle.planning model.currentTurn.phase, orderMenuUnit model ) of
        ( Just planning, Just unit ) ->
            let
                needsChoices : Bool
                needsChoices =
                    ((OrderPlanning.orderMenu planning |> Maybe.andThen .choices) == Nothing)
                        || (plannedOrders before /= plannedOrders model)
                        || (shownFactoryPlan before /= shownFactoryPlan model)
            in
            if needsChoices then
                let
                    storeChoices :
                        Maybe OrderPlanning.InvariantViolation
                        -> List UnitOrder.Choice
                        -> Model
                    storeChoices violation choices =
                        model
                            |> mapCurrentTurn
                                (CurrentTurn.mapPhase
                                    (TurnLifecycle.mapPlanning
                                        (OrderPlanning.setOrderChoices choices)
                                    )
                                )
                            |> recordPlanningViolation violation
                in
                OrderPlanning.orderChoices
                    (reinforcements model)
                    model.map
                    (planningUnits model)
                    model.movementRules
                    model.buildings
                    unit
                    planning
                    |> IC.resolve storeChoices

            else
                model

        _ ->
            model


dismountOrderProgress : Model -> Maybe OrderPlanning.DismountOrderProgress
dismountOrderProgress model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen (OrderPlanning.dismountOrderProgress (planningUnits model))


{-| Opening the inspector changes the usable area. Wait for the
new measurement before deciding whether the selected tile fits.
-}
requestUnorderedUnitPan : Model -> Model -> ( Model, Eff Msg )
requestUnorderedUnitPan previous model =
    let
        pending : Model
        pending =
            { model | pendingUnitPan = selectedUnitId model }
    in
    case currentSelection previous of
        Just _ ->
            resolveUnitPan pending

        Nothing ->
            E.withOut pending


resolveUnitPan : Model -> ( Model, Eff Msg )
resolveUnitPan model =
    case ( model.pendingUnitPan, model.battlefieldViewport ) of
        ( Just id, Just measured ) ->
            if isMobileView model then
                model
                    |> finishUnitPan id measured Nothing
                    |> E.withOut

            else
                ( model
                , E.measure GameMenu.headerHtmlId
                    (UnorderedUnitHeaderSizeReceived id)
                )

        _ ->
            E.withOut model


finishUnitPan : UnitId -> BattlefieldViewport -> Maybe Camera.Bounds -> Model -> Model
finishUnitPan id measured header model =
    let
        cleared : Model
        cleared =
            { model | pendingUnitPan = Nothing }
    in
    case inspectionPosition model of
        Just position ->
            if canPickOrder id model then
                panTileIntoView measured header position cleared

            else
                cleared

        Nothing ->
            cleared


panTileIntoView :
    BattlefieldViewport
    -> Maybe Camera.Bounds
    -> Coordinate
    -> Model
    -> Model
panTileIntoView measured header position model =
    let
        surface : Camera.Viewport
        surface =
            measured.camera

        viewport : Camera.Viewport
        viewport =
            { surface | rightInset = max surface.rightInset measured.mobileRailInset }

        camera : Camera.Camera
        camera =
            BattlefieldNavigation.camera model.navigation

        tile : Point
        tile =
            { x = toFloat position.x, y = toFloat position.y }

        headerOverlapsTile : Bool
        headerOverlapsTile =
            case header of
                Just bounds ->
                    Camera.tileOverlaps
                        Battlefield.projection
                        viewport.size
                        model.map
                        camera
                        tile
                        bounds

                Nothing ->
                    False

        visible : Bool
        visible =
            Camera.keepVisible
                Battlefield.projection
                viewport
                model.map
                [ tile ]
                camera
                == camera
    in
    if visible && not headerOverlapsTile then
        model

    else
        let
            centered : Camera.Camera
            centered =
                Camera.centerOn
                    Battlefield.projection
                    viewport
                    model.map
                    position
                    camera
        in
        navigateBattlefield
            (BattlefieldNavigation.setOffset centered.offset)
            model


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
        |> mapCheckedPlanning (OrderPlanning.holdRemainingInfantry (planningUnits model))
        |> resetMobileTab (selectedUnitId model)


cancelPlanningInteraction : Model -> Model
cancelPlanningInteraction model =
    model
        |> mapCheckedPlanning (OrderPlanning.cancelInteraction model.map (orderUnits model))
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


{-| A deploying truck shares the regular unload planner. Its route
is drawn and submitted by the factory plan exactly once.
-}
battlefieldOrders : Plan -> List PlannedOrder -> List PlannedOrder
battlefieldOrders plan =
    List.filter (\order -> Plan.deploymentFor order.unitId plan == Nothing)


submitRequest :
    LobbyId
    -> TurnLifecycle.Submission
    -> List PlannedOrder
    -> Graphql.Http.Request Snapshot
submitRequest lobbyId submission orders =
    let
        factories : Api.InputObject.FactoryOrdersInput
        factories =
            Plan.toInput orders submission.factoryPlan
    in
    Api.Mutation.submitTurn
        (\optionals -> { optionals | factoryOrders = OptionalArgument.Present factories })
        { id = LobbyId.toString lobbyId
        , turnNumber = submission.turnNumber
        , orders = List.map PlannedOrder.toInput (battlefieldOrders submission.factoryPlan orders)
        }
        Snapshot.selection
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
        turnsAdvanced : Int
        turnsAdvanced =
            currentTurn.number - model.currentTurn.number

        snapshotMatchesTurn : Bool
        snapshotMatchesTurn =
            snapshot.turn.number == currentTurn.number

        turnFinished : Bool
        turnFinished =
            (turnsAdvanced > 0) || (currentTurn.outcome /= Nothing)

        planningReports : PlanningReports
        planningReports =
            if turnsAdvanced /= 0 then
                PlanningReports.nextTurn model.planningReports

            else
                model.planningReports

        next : Model
        next =
            { model
                | planningReports = planningReports
                , factory =
                    if snapshotMatchesTurn then
                        snapshot.factory.stock

                    else
                        model.factory
                , finances =
                    if snapshotMatchesTurn then
                        snapshot.finances

                    else
                        model.finances
                , menu =
                    if turnFinished then
                        Menu.closeFactory model.menu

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
            | welcomeBriefing = BriefingClosed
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
                { model | supplyRules = snapshot.supplyRules }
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
            (OrderPlanning.focusOrder model.map (planningUnits model) order)


revokeSelectedOrder : Model -> Model
revokeSelectedOrder model =
    case revocableInspectedDeployment model of
        Just unit ->
            model
                |> revokeFactoryDeployment unit.id
                |> openFactory unit.factory (Just (Factory.StoredUnit unit.id))

        Nothing ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.revokeSelectedOrder model.map (orderUnits model) (ownPlayerNumber model))


choosingDirection : Model -> Bool
choosingDirection model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.map OrderPlanning.choosingDirection
        |> Maybe.withDefault False


canSaveDirection : Model -> Bool
canSaveDirection model =
    not (planningLocked model) && choosingDirection model


saveDirection : Direction -> Model -> Model
saveDirection direction model =
    if canSaveDirection model then
        model
            |> mapCheckedPlanning
                (OrderPlanning.saveDirection
                    model.map
                    (planningUnits model)
                    (ownPlayerNumber model)
                    direction
                )
            |> resetMobileTab (selectedUnitId model)
            |> centerDismountOrder (selectedUnitId model)

    else
        model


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
    Api.Query.game { id = LobbyId.toString id } Snapshot.selection
        |> ApiRequest.queryRequest


pollRequest : LobbyId -> Graphql.Http.Request PollStatus
pollRequest id =
    Api.Query.game { id = LobbyId.toString id } PollStatus.selection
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


destinationFeedback : Model -> DestinationFeedback
destinationFeedback model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.map OrderPlanning.destinationFeedback
        |> Maybe.withDefault NoDestinationFeedback


pathPreview : Model -> Maybe Movement.Option
pathPreview model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.pathPreview


choosingAttackRoute : Model -> Bool
choosingAttackRoute model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.movementPlanning
        |> Maybe.map MovePlanning.purpose
        |> (==) (Just MovePlanning.AttackMove)


canAttackInPlace : Model -> Bool
canAttackInPlace model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.movementPlanning
        |> Maybe.map MovePlanning.canAttackInPlace
        |> Maybe.withDefault False


aimingInPlace : Model -> Bool
aimingInPlace model =
    case currentSelection model of
        Just (UnitSelection { interaction }) ->
            case interaction of
                ChoosingDirection (DirectionPlanning.AttackMove move _) ->
                    List.length move.path == 1

                _ ->
                    False

        _ ->
            False


clearSelection : Model -> Model
clearSelection model =
    setSelection Nothing model


{-| Only a direct activation of the occupant is ambiguous. Orders,
deployment targets and repeat clicks keep their usual behavior.
-}
activateBoardUnit : UnitId -> Model -> Model
activateBoardUnit id model =
    if (selectedUnitId model /= Just id) && (availableFactoryForUnit id model /= Nothing) then
        setMenu (ChoosingFactoryTarget id) model

    else
        selectUnit id model


availableFactoryForUnit : UnitId -> Model -> Maybe Coordinate
availableFactoryForUnit id model =
    let
        available : Coordinate -> Maybe Coordinate
        available position =
            if canOpenFactory position model then
                Just position

            else
                Nothing
    in
    battlefieldUnit id model
        |> Maybe.andThen Unit.mapPosition
        |> Maybe.andThen available


chooseFactoryTarget :
    UnitId
    -> FactoryTarget
    -> Model
    -> ( Model, Eff Msg )
chooseFactoryTarget id target model =
    let
        closed : Model
        closed =
            setMenu MenuClosed model
    in
    if model.menu /= ChoosingFactoryTarget id then
        E.withOut model

    else
        case availableFactoryForUnit id closed of
            Nothing ->
                E.withOut closed

            Just position ->
                case target of
                    OccupyingUnit ->
                        let
                            selected : Model
                            selected =
                                selectUnit id closed
                        in
                        ( selected
                        , focusAdjacentOrder identity Nothing selected
                        )

                    OccupiedFactory ->
                        E.withOut (openFactory position Nothing closed)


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

            cancelRoute : Bool
            cancelRoute =
                choosingRoute
                    && (selectedUnitId model == Just id)
                    && not (choosingAttackRoute model)
        in
        if cancelRoute then
            cancelFactoryDeployment model

        else if (factoryDeploymentSquares model /= Nothing) || choosingRoute then
            battlefieldUnit id model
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
                    (unitsWithActiveDeployment model)
                    (ownPlayerNumber model)
                    model.movementRules
                    (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                    (buildingsWithAvailableFuel model)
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
        openFactory position Nothing model

    else
        selectBattlefieldTile position model


selectBattlefieldTile : Coordinate -> Model -> Model
selectBattlefieldTile position model =
    if planningLocked model then
        setSelection (Just (Inspecting (TileInspection position))) model

    else
        let
            freight : List Supply.GroundCrate
            freight =
                if factoryDeploymentSquares model /= Nothing then
                    deploymentFreight model

                else
                    visibleSupplyCrates model.visibleTiles model.supplyCrates
        in
        model
            |> mapCheckedPlanning
                (OrderPlanning.selectTile
                    model.map
                    (unitsWithActiveDeployment model)
                    (ownPlayerNumber model)
                    model.movementRules
                    freight
                    (buildingsWithAvailableFuel model)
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
    canBrowseFactories model
        && Factory.owns (ownPlayerNumber model) model.buildings position


canBrowseFactories : Model -> Bool
canBrowseFactories model =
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


openFactory :
    Coordinate
    -> Maybe Factory.Deployable
    -> Model
    -> Model
openFactory position focusDeployButton model =
    model
        |> clearSelection
        |> setMenu (FactoryOpen position (FactoryDialog.Opening focusDeployButton))


activeDeployment : Model -> Maybe OrderPlanning.ActiveDeployment
activeDeployment model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.activeDeployment


factoryOrderUnit : Model -> Maybe Unit
factoryOrderUnit model =
    Maybe.map .unit (placedDeployment model)


factoryDeploymentSquares : Model -> Maybe (List Coordinate)
factoryDeploymentSquares model =
    TurnLifecycle.planning model.currentTurn.phase
        |> Maybe.andThen OrderPlanning.factoryDeploymentSquares


orderingFactoryDeployment : Model -> Bool
orderingFactoryDeployment model =
    activeDeployment model /= Nothing


cancelFactoryDeployment : Model -> Model
cancelFactoryDeployment model =
    case activeDeployment model of
        Just draft ->
            openFactory draft.factory (Just draft.item) model

        Nothing ->
            model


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
mapFactoryPlan edit model =
    model
        |> mapCurrentTurn (CurrentTurn.mapPhase (TurnLifecycle.mapFactoryPlan edit))
        |> prepareOrderMenu model


factoryPlanning :
    Coordinate
    -> Model
    -> Maybe OrderPlanning.Model
factoryPlanning position model =
    let
        ownsFactory : Bool
        ownsFactory =
            Factory.owns
                (ownPlayerNumber model)
                model.buildings
                position
    in
    if gameInProgress model && ownsFactory then
        TurnLifecycle.planning model.currentTurn.phase

    else
        Nothing


editFactoryPlan :
    Coordinate
    -> (Plan -> Plan)
    -> Eff Msg
    -> Model
    -> ( Model, Eff Msg )
editFactoryPlan position edit effect model =
    case factoryPlanning position model of
        Just _ ->
            ( mapFactoryPlan edit model
            , effect
            )

        Nothing ->
            E.withOut model


startCrateDeployment :
    Coordinate
    -> Model
    -> OrderPlanning.Model
    -> Maybe OrderPlanning.Model
startCrateDeployment position model planning =
    let
        crates : Factory.Crates
        crates =
            factoryCrates position model

        squares : List Coordinate
        squares =
            crateDeploymentSquares position crates model
    in
    OrderPlanning.startCrateDeployment position squares planning


startUnitDeployment :
    Maybe Plan.Preload
    -> Coordinate
    -> UnitId
    -> Model
    -> OrderPlanning.Model
    -> Maybe OrderPlanning.Model
startUnitDeployment preload position id model planning =
    case QueuedUnit.findReady position id model.factory.units of
        Just unit ->
            if loadingAtFactory (shownFactoryPlan model) (plannedOrders model) unit.id then
                Nothing

            else
                case factoryUnitPreview model unit of
                    Just preview ->
                        OrderPlanning.startFactoryDeployment
                            model.map
                            (planningUnits model)
                            model.movementRules
                            (reinforcements model)
                            unit
                            (Factory.preloadFreight model.supplyRules preload preview)
                            preload
                            planning

                    Nothing ->
                        Nothing

        Nothing ->
            Nothing


revokeFactoryDeployment : UnitId -> Model -> Model
revokeFactoryDeployment id model =
    case
        Plan.deploymentFor id (shownFactoryPlan model)
            |> Maybe.andThen (reinforcement model)
    of
        Nothing ->
            mapFactoryPlan (Plan.revokeDeployment id) model

        Just deploying ->
            let
                revoked : OrderDependencies.DeploymentRevocations
                revoked =
                    OrderDependencies.deploymentRevocations
                        model.units
                        (plannedOrders model)
                        (shownFactoryPlan model)
                        deploying

                withoutPartners : Model
                withoutPartners =
                    if List.isEmpty revoked.orders then
                        model

                    else
                        mapCheckedPlanning
                            (OrderPlanning.revokeOrders (orderUnits model) revoked.orders)
                            model

                removeDeployments : Plan -> Plan
                removeDeployments plan =
                    List.foldl Plan.revokeDeployment plan revoked.deployments
            in
            mapFactoryPlan removeDeployments withoutPartners


factoryAvailableCash : Model -> Dollars
factoryAvailableCash model =
    Factory.availableCash
        model.finances.balance
        model.factory
        (shownFactoryPlan model)


deploymentFuel : Model -> DeploymentFuel.Allocation
deploymentFuel model =
    DeploymentFuel.allocate
        { player = ownPlayerNumber model
        , buildings = model.buildings
        , orders = battlefieldOrders (shownFactoryPlan model) (plannedOrders model)
        , plan = shownFactoryPlan model
        , queue = model.factory.units
        , stats = model.unitStats
        , active = placedDeployment model
        }


{-| Show the same unreserved refinery fuel on the board, in
inspection, and when loading cargo. Playback has no reservations.
-}
buildingsWithAvailableFuel : Model -> List Building
buildingsWithAvailableFuel model =
    DeploymentFuel.forLoading (deploymentFuel model) model.buildings


factoryUnitPreview : Model -> QueuedUnit -> Maybe Unit
factoryUnitPreview model =
    Factory.previewUnit
        (ownPlayerNumber model)
        model.unitStats
        (deploymentFuel model)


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
                    (planningUnits model)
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
                    (planningUnits model)
                    (ownPlayerNumber model)
                    model.movementRules
                    direction
                )


canConfirmPath : Model -> Bool
canConfirmPath model =
    not (planningLocked model) && (pathPreview model /= Nothing)


confirmPath : Model -> Model
confirmPath model =
    model
        |> mapCheckedPlanning
            (OrderPlanning.confirmPath
                model.map
                (planningUnits model)
                (ownPlayerNumber model)
                model.movementRules
                (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                (buildingsWithAvailableFuel model)
            )
        |> resetMobileTab (selectedUnitId model)
        |> centerDismountOrder (selectedUnitId model)


{-| Deployment opens the order menu either immediately or after
the player loads or leaves a crate at the exit.
-}
focusDeploymentOrder : Model -> ( Model, Eff Msg )
focusDeploymentOrder model =
    if orderingFactoryDeployment model then
        ( model
        , focusAdjacentOrder identity Nothing model
        )

    else
        E.withOut model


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
    case activeOrderMenu model of
        Just choices ->
            let
                orders : List UnitOrder.MenuOption
                orders =
                    UnitOrder.enabledOptions choices.orders
                        |> arrangeOptions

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
                        (planningUnits model)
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


requestSurrender : Model -> ( Model, Eff Msg )
requestSurrender model =
    if canSurrender model then
        showResignationDialog RemainInGame model

    else
        E.withOut model


showResignationDialog :
    ResignationDestination
    -> Model
    -> ( Model, Eff Msg )
showResignationDialog destination model =
    ( model
        |> setMenu (ConfirmingResignation destination)
    , E.focus
        { htmlId = GameMenu.resignationCancelButtonHtmlId }
        (GameMenu.FocusReturned >> GameMenuMsg)
    )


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
        , Api.Mutation.resignGame { id = LobbyId.toString lobbyId } Snapshot.selection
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


setMeasuredBattlefield : BattlefieldViewport -> Model -> ( Model, Eff Msg )
setMeasuredBattlefield measured model =
    model
        |> setBattlefieldViewport (Just measured)
        |> updatePlaybackCamera 0
        |> resolveUnitPan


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
    case ( playback model, advance delta model.currentTurn.phase ) of
        ( Just before, Just next ) ->
            let
                passengerCues : Eff Msg
                passengerCues =
                    PlaybackPresentation.passengerAudioDuringTick
                        { before = before
                        , after = TurnLifecycle.playback next.phase
                        }
                        |> List.map E.audio
                        |> E.batch

                result : ( Model, Eff Msg )
                result =
                    applyPlaybackFrame next model
                        |> automaticallyContinueCombat
                        |> presentPlaybackTransition delta model.currentTurn.phase
                        |> E.and passengerCues

                inputs : PlaybackAudio.Inputs
                inputs =
                    playbackAudioInputs (Tuple.first result)
            in
            if playbackAudioInputs model == inputs then
                -- A held playback frame still retries voices after audio recovers.
                result |> E.and (PlaybackAudio.refresh inputs)

            else
                result

        _ ->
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
    (model.welcomeBriefing /= BriefingClosed) || showTurnIntroduction model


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

    else if (model.welcomeBriefing /= BriefingClosed) && (model.currentTurn.number == 1) then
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
                        PollStatus.selection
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
        |> withAudio msg model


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
        availableBoard : Model
        availableBoard =
            { model
                | session = SessionUnavailable
                , menu = Menu.closeForSessionLoss model.menu
                , welcomeBriefing = BriefingClosed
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


beginDeployment :
    Maybe Plan.Preload
    -> Coordinate
    -> Factory.Deployable
    -> Model
    -> ( Model, Eff Msg )
beginDeployment preload position item model =
    let
        start : OrderPlanning.Model -> Maybe OrderPlanning.Model
        start =
            case item of
                Factory.StoredCrate ->
                    startCrateDeployment position model

                Factory.StoredUnit id ->
                    startUnitDeployment preload position id model
    in
    case
        factoryPlanning position model
            |> Maybe.andThen start
    of
        Just planning ->
            case OrderPlanning.factoryDeploymentSquares planning of
                Just (square :: _) ->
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
                    model
                        |> E.withOut

        Nothing ->
            model
                |> E.withOut


handleFactoryDialogMsg :
    LobbyId
    -> Coordinate
    -> FactoryDialog.Selection
    -> FactoryDialog.Msg
    -> Model
    -> ( Model, Eff Msg )
handleFactoryDialogMsg lobbyId position selection msg model =
    let
        selectTab : FactoryDialog.Tab -> Model
        selectTab tab =
            setMenu (FactoryOpen position (FactoryDialog.Viewing tab)) model

        factoryOpened : FactoryDialog.Tab -> ( Model, Eff Msg )
        factoryOpened tab =
            let
                selected : Model
                selected =
                    selectTab tab
            in
            if (model.currentTurn.number == 1) && not model.factoryDiscoveryDismissed then
                ( { selected | factoryDiscoveryDismissed = True }
                , E.setLocalStorage
                    { key = factoryDiscoveryKey lobbyId
                    , value = Encode.bool True
                    }
                )

            else
                E.withOut selected
    in
    case msg of
        FactoryDialog.Closed ->
            closeFactoryDialog position model

        FactoryDialog.Opened tab ->
            case selection of
                FactoryDialog.Opening (Just item) ->
                    factoryOpened tab
                        |> E.and
                            (E.focus
                                { htmlId = FactoryDialog.deployButtonHtmlId item }
                                FocusCompleted
                            )

                FactoryDialog.Opening Nothing ->
                    factoryOpened tab

                FactoryDialog.Viewing _ ->
                    E.withOut model

        FactoryDialog.TabClicked tab ->
            E.withOut (selectTab tab)

        FactoryDialog.TabNavigationPressed tab ->
            ( selectTab tab
            , E.focus
                { htmlId = FactoryDialog.tabHtmlId tab }
                FocusCompleted
            )

        FactoryDialog.BuyClicked product ->
            case Factory.productCost model.factory product of
                Just price ->
                    let
                        balance : Int
                        balance =
                            Dollars.toInt (factoryAvailableCash model)

                        cost : Int
                        cost =
                            Dollars.toInt price

                        production : Factory.Production
                        production =
                            Factory.productionAt
                                position
                                model.factory
                                (shownFactoryPlan model)

                        availability : Factory.SlotAvailability
                        availability =
                            Factory.slotAvailability
                                production.slots
                                product

                        canBuy : Bool
                        canBuy =
                            (cost <= balance)
                                && (availability /= Factory.SlotsFull)

                        purchaseFocus : Eff Msg
                        purchaseFocus =
                            if availability == Factory.LastSlot then
                                E.focus
                                    { htmlId = FactoryDialog.slotsHtmlId }
                                    FocusCompleted

                            else if balance - cost < cost then
                                focusFactoryDialogBalance

                            else
                                E.none
                    in
                    if canBuy then
                        editFactoryPlan
                            position
                            (Plan.addPurchase
                                { factory = position
                                , product = product
                                }
                            )
                            purchaseFocus
                            model

                    else
                        E.withOut model

                Nothing ->
                    E.withOut model

        FactoryDialog.RevokePurchaseClicked index ->
            editFactoryPlan
                position
                (Plan.revokePurchase
                    { factory = position
                    , index = index
                    , refundableCrates = (factoryCrates position model).refundable
                    }
                )
                focusFactoryDialogBalance
                model

        FactoryDialog.DeployClicked item ->
            beginDeployment Nothing position item model

        FactoryDialog.LoadTruckClicked id ->
            case QueuedUnit.findReady position id model.factory.units of
                Just queued ->
                    let
                        ready : Bool
                        ready =
                            deploymentStatus model (deploymentFuel model) queued
                                |> FactoryDialog.isReady
                    in
                    if
                        (queued.kind == UnitKind.Truck)
                            && ready
                            && (factoryPlanning position model /= Nothing)
                    then
                        E.withOut (setMenu (LoadingTruck queued []) model)

                    else
                        E.withOut model

                Nothing ->
                    E.withOut model

        FactoryDialog.RevokeCrateDeploymentClicked destination ->
            editFactoryPlan
                position
                (Plan.revokeCrateDeployment
                    { factory = position
                    , destination = destination
                    }
                )
                focusFactoryDialogBalance
                model

        FactoryDialog.RevokeDeploymentClicked id ->
            case
                ( factoryPlanning position model
                , QueuedUnit.findReady position id model.factory.units
                )
            of
                ( Just _, Just _ ) ->
                    ( revokeFactoryDeployment id model
                    , focusFactoryDialogBalance
                    )

                _ ->
                    E.withOut model


update : LobbyId -> Msg -> Model -> ( Model, Eff Msg )
update lobbyId msg model =
    case msg of
        FactoryTargetClicked id target ->
            chooseFactoryTarget id target model

        InspectedFactoryClicked position ->
            if canOpenFactory position model then
                E.withOut (openFactory position Nothing model)

            else
                E.withOut model

        FactoryMsg factoryMsg ->
            case model.menu of
                FactoryOpen position selection ->
                    handleFactoryDialogMsg lobbyId position selection factoryMsg model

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
                    requestSurrender model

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
            in
            if factoryDeploymentSquares model /= Nothing then
                focusDeploymentOrder next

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
                            |> setMeasuredBattlefield
                                (BattlefieldWorkspace.mobileViewport battlefield Nothing)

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
                    |> setMeasuredBattlefield
                        (BattlefieldWorkspace.mobileViewport battlefield Nothing)

            else
                case result of
                    Ok inspector ->
                        if mobile then
                            if battlefield.viewport == inspector.viewport then
                                model
                                    |> setMeasuredBattlefield
                                        (BattlefieldWorkspace.mobileViewport
                                            battlefield
                                            (Just inspector)
                                        )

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
                        model
                            |> setMeasuredBattlefield
                                (BattlefieldWorkspace.desktopViewport
                                    { battlefield = measured.battlefield
                                    , inspector = measured.inspector
                                    , controls = measuredControls
                                    }
                                )

                    Err error ->
                        model
                            |> mapShared
                                (Shared.addError
                                    (Error.BattlefieldMeasurementFailed error)
                                )
                            |> E.withOut

        UnorderedUnitHeaderSizeReceived id result ->
            case model.battlefieldViewport of
                Just measured ->
                    if isMobileView model || (model.pendingUnitPan /= Just id) then
                        E.withOut model

                    else
                        case result of
                            Ok header ->
                                model
                                    |> finishUnitPan id
                                        measured
                                        (Just (BattlefieldWorkspace.overlayBounds measured header))
                                    |> E.withOut

                            Err error ->
                                model
                                    |> mapShared
                                        (Shared.addError (Error.BattlefieldMeasurementFailed error))
                                    |> finishUnitPan id measured Nothing
                                    |> E.withOut

                Nothing ->
                    E.withOut model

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
                        (unloadUnits model)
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
                        (unitsWithActiveDeployment model)
                        (ownPlayerNumber model)
                        model.movementRules
                        (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                        (buildingsWithAvailableFuel model)
                    )
                |> resetMobileTab (selectedUnitId model)
                |> E.withOut

        UnloadSkipped ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.skipUnloading
                        model.map
                        (planningUnits model)
                        (visibleSupplyCrates model.visibleTiles model.supplyCrates)
                        (buildingsWithAvailableFuel model)
                    )
                |> resetMobileTab (selectedUnitId model)
                |> E.withOut

        DismountedInfantryClicked id ->
            let
                next : Model
                next =
                    model
                        |> mapCheckedPlanning
                            (OrderPlanning.selectDismountedInfantry (planningUnits model) id)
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

        CargoChoiceToggled choice checked ->
            case activeCargoSelection model of
                Just selection ->
                    let
                        remaining : List CargoChoice
                        remaining =
                            List.filter ((/=) choice) selection.selected

                        chosen : List CargoChoice
                        chosen =
                            if checked then
                                remaining ++ [ choice ]

                            else
                                remaining
                    in
                    if CargoPickup.isValid selection chosen then
                        case model.menu of
                            LoadingTruck queued _ ->
                                E.withOut (setMenu (LoadingTruck queued chosen) model)

                            _ ->
                                E.withOut (mapPlanning (OrderPlanning.setPickupChoices chosen) model)

                    else
                        E.withOut model

                Nothing ->
                    E.withOut model

        CargoPickupConfirmed ->
            case activeCargoSelection model of
                Just selection ->
                    case model.menu of
                        LoadingTruck queued choices ->
                            if CargoPickup.isValid selection choices then
                                beginDeployment
                                    (CargoPickup.preload choices)
                                    queued.factory
                                    (Factory.StoredUnit queued.id)
                                    model

                            else
                                E.withOut model

                        _ ->
                            if CargoPickup.canConfirm selection then
                                finishCargoPickup model

                            else
                                E.withOut model

                Nothing ->
                    E.withOut model

        UnloadCrateToggled index checked ->
            model
                |> mapCheckedPlanning
                    (OrderPlanning.toggleAvailableUnloadCargo
                        model.map
                        (unloadUnits model)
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
                |> requestUnorderedUnitPan model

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
            E.withOut (saveDirection direction model)

        PathDirectionKeyPressed direction ->
            model
                |> extendPath direction
                |> E.withOut

        PathEnterPressed ->
            if canConfirmPath model then
                E.withOut (confirmPath model)

            else
                E.withOut model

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
                            |> focusDeploymentOrder

        TurnControlsMsg turnControlsMsg ->
            handleTurnControlsMsg lobbyId turnControlsMsg model

        WelcomeBriefingMsg briefingMsg ->
            handleWelcomeBriefingMsg briefingMsg model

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
    let
        click : { detail : Int } -> (Model -> Model) -> Model
        click details action =
            if suppressesBattlefieldClick details model then
                model

            else
                action model

        navigate :
            (BattlefieldNavigation.Model -> BattlefieldNavigation.Model)
            -> Model
        navigate change =
            navigateBattlefield change model
    in
    case msg of
        Battlefield.PanLeftClicked ->
            navigate BattlefieldNavigation.panLeft

        Battlefield.PanRightClicked ->
            navigate BattlefieldNavigation.panRight

        Battlefield.PanUpClicked ->
            navigate BattlefieldNavigation.panUp

        Battlefield.PanDownClicked ->
            navigate BattlefieldNavigation.panDown

        Battlefield.ZoomInClicked ->
            navigate BattlefieldNavigation.zoomIn

        Battlefield.ZoomOutClicked ->
            navigate BattlefieldNavigation.zoomOut

        Battlefield.ResetViewClicked ->
            navigate BattlefieldNavigation.resetViewport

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

        Battlefield.ClickedUnit id details ->
            click details (activateBoardUnit id)

        Battlefield.PressedEnterOnUnit id ->
            let
                confirmsSelectedUnitPreview : Bool
                confirmsSelectedUnitPreview =
                    (pathPreview model /= Nothing)
                        && (selectedUnitId model == Just id)
            in
            if confirmsSelectedUnitPreview then
                confirmPath model

            else
                activateBoardUnit id model

        Battlefield.PressedSpaceOnUnit id ->
            activateBoardUnit id model

        Battlefield.MouseOverUnit id ->
            previewUnit id model

        Battlefield.ClickedDepot position details ->
            click details (selectTile position)

        Battlefield.PressedEnterOnDepot position ->
            selectTile position model

        Battlefield.PressedSpaceOnDepot position ->
            selectTile position model

        Battlefield.MouseOverDepot position ->
            if planningLocked model then
                model

            else
                previewTile position model

        Battlefield.ClickedDepotStock position details ->
            click details (selectDepotStock position)

        Battlefield.PressedEnterOnDepotStock position ->
            selectDepotStock position model

        Battlefield.PressedSpaceOnDepotStock position ->
            selectDepotStock position model

        Battlefield.ClickedTile position details ->
            click details (selectTile position)

        Battlefield.PressedEnterOnTile position ->
            selectTile position model

        Battlefield.PressedSpaceOnTile position ->
            selectTile position model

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
            navigate BattlefieldNavigation.resetViewport


handleBattlefieldTouch :
    BattlefieldNavigation.TouchInput
    -> Model
    -> Model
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

        traceContact :
            BattlefieldNavigation.TouchRoute
            -> Model
            -> Model
        traceContact contact =
            case contact of
                BattlefieldNavigation.TraceAt point ->
                    applyTouchRoute previewTile point

                BattlefieldNavigation.ReleaseAt point ->
                    applyTouchRoute selectTile point
    in
    List.foldl traceContact next touched.route


touchRouteCoordinate :
    Model
    -> BattlefieldViewport
    -> Point
    -> Maybe Coordinate
touchRouteCoordinate model viewport contact =
    BattlefieldWorkspace.touchRoutePoint viewport contact
        |> Maybe.andThen
            (Camera.coordinateAt
                Battlefield.projection
                viewport.camera.size
                model.map
                (BattlefieldNavigation.camera model.navigation)
            )


touchRouteTile : Point -> Model -> Maybe Coordinate
touchRouteTile point model =
    case ( pathPreview model, model.battlefieldViewport ) of
        ( Just _, Just viewport ) ->
            touchRouteCoordinate model viewport point

        _ ->
            Nothing


applyTouchRoute :
    (Coordinate -> Model -> Model)
    -> Point
    -> Model
    -> Model
applyTouchRoute action point model =
    touchRouteTile point model
        |> Maybe.map (\position -> action position model)
        |> Maybe.withDefault model


{-| Project the release against the original board. Selecting the
destination can close the preview or move the camera to another unit.
-}
touchPickedTile :
    BattlefieldNavigation.TouchInput
    -> { before : Model, after : Model }
    -> Bool
touchPickedTile input { before, after } =
    let
        pickedTile : BattlefieldNavigation.TouchRoute -> Bool
        pickedTile contact =
            case contact of
                BattlefieldNavigation.TraceAt _ ->
                    False

                BattlefieldNavigation.ReleaseAt point ->
                    touchRouteTile point before /= Nothing
    in
    case input of
        BattlefieldNavigation.TouchEnded _ ->
            BattlefieldNavigation.touchRoute input
                { before = before.navigation
                , after = after.navigation
                }
                |> List.any pickedTile

        _ ->
            False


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
                    contact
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
            model
                |> mapCurrentTurn
                    (CurrentTurn.mapPhase (limitPlaybackZoom maxZoom))
                |> mapNavigation (BattlefieldNavigation.setMaxZoom maxZoom)
                |> mapShared (Shared.setScreenSize screenSize)
                |> remeasureWorkspace
                |> E.and
                    (scrollChatHistory
                        { fullHistory = mobile || not (sessionIsAvailable model)
                        , devPanelOpen = model.shared.devPanelOpen
                        }
                        model.chat
                    )

        else
            model
                |> mapShared (Shared.setScreenSize screenSize)
                |> remeasureWorkspace


handleWelcomeBriefingMsg :
    WelcomeBriefing.Msg
    -> Model
    -> ( Model, Eff Msg )
handleWelcomeBriefingMsg briefingMsg model =
    case model.welcomeBriefing of
        BriefingClosed ->
            E.withOut model

        BriefingOpen current ->
            case briefingMsg of
                WelcomeBriefing.HelpToggled topic ->
                    let
                        ( next, focusHtmlId ) =
                            if current == Just topic then
                                ( Nothing
                                , WelcomeBriefing.buttonHtmlId topic
                                )

                            else
                                ( Just topic
                                , WelcomeBriefing.helpHtmlId topic
                                )
                    in
                    ( { model | welcomeBriefing = BriefingOpen next }
                    , E.focus { htmlId = focusHtmlId } FocusCompleted
                    )

                WelcomeBriefing.Dismissed ->
                    { model | welcomeBriefing = BriefingClosed }
                        |> resumeChatOverlay True
                        |> E.and
                            (E.setLocalStorage
                                { key = welcomeBriefingPreferenceKey
                                , value = Encode.bool True
                                }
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


handleGameMenuMsg : LobbyId -> GameMenu.Msg -> Model -> ( Model, Eff Msg )
handleGameMenuMsg lobbyId msg model =
    let
        canNavigate : Bool
        canNavigate =
            Menu.canNavigateFromMainMenu
                (pendingResignation model)
                model.menu

        canSurrenderFromMenu : Bool
        canSurrenderFromMenu =
            canNavigate && isMobileView model && gameInProgress model
    in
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
            if canNavigate then
                ( model |> setMenu FeedbackMenu
                , E.focus { htmlId = FeedbackView.inputHtmlId } FocusCompleted
                )

            else
                ( model, E.none )

        GameMenu.AboutClicked ->
            if canNavigate then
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
            if canNavigate then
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
            ( model
                |> setMenu MenuClosed
            , E.focus
                { htmlId = Menu.returnFocusHtmlId model.menu }
                (GameMenu.FocusReturned >> GameMenuMsg)
            )

        GameMenu.SurrenderClicked ->
            if canSurrenderFromMenu then
                showResignationDialog RemainInGame model

            else
                E.withOut model

        GameMenu.ResignationConfirmed ->
            case model.menu of
                ConfirmingResignation destination ->
                    resignGame lobbyId destination model

                _ ->
                    model
                        |> E.withOut

        GameMenu.ResignationCanceled ->
            case Menu.cancelResignation (isMobileView model) model.menu of
                Just cancellation ->
                    ( setMenu cancellation.menu model
                    , E.focus
                        { htmlId = cancellation.focusHtmlId }
                        (GameMenu.FocusReturned >> GameMenuMsg)
                    )

                Nothing ->
                    E.withOut model

        GameMenu.HomeClicked ->
            if not canNavigate then
                model
                    |> E.withOut

            else if not (gameInProgress model) then
                ( model, Route.navigate model.shared.deployment Route.Home )

            else
                showResignationDialog GoHome model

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
            requestSurrender model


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
                            (planningUnits model)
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
            if canPickOrder unitId model then
                model
                    |> applyOrder order
                    |> recordPlayerActivity lobbyId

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


canPickOrder : UnitId -> Model -> Bool
canPickOrder unitId model =
    let
        activeMenu : Maybe UnitId
        activeMenu =
            TurnLifecycle.planning model.currentTurn.phase
                |> Maybe.andThen OrderPlanning.orderMenuUnitId
    in
    (activeMenu == Just unitId)
        && not (planningLocked model)
        && not (hasDialog model)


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
        FactoryTargetClicked _ _ ->
            True

        InspectedFactoryClicked _ ->
            True

        FactoryMsg (FactoryDialog.Opened _) ->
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

        GameMenuMsg GameMenu.SurrenderClicked ->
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

        CargoChoiceToggled _ _ ->
            True

        CargoPickupConfirmed ->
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

        WelcomeBriefingMsg _ ->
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


{-| Use the original interaction to identify the action and the
resulting state to distinguish accepted and rejected choices.
-}
playAudio :
    Msg
    -> { before : Model, after : Model }
    -> Audio.Event
playAudio msg ({ before, after } as transition) =
    case msg of
        FactoryTargetClicked _ _ ->
            Audio.affirm

        InspectedFactoryClicked _ ->
            Audio.affirm

        FactoryMsg factoryMsg ->
            case factoryMsg of
                FactoryDialog.Opened _ ->
                    Audio.none

                FactoryDialog.Closed ->
                    Audio.cancel

                FactoryDialog.BuyClicked _ ->
                    let
                        purchases : Model -> List Plan.Purchase
                        purchases =
                            shownFactoryPlan >> Plan.purchases
                    in
                    if purchases before /= purchases after then
                        Audio.factoryPurchase

                    else
                        Audio.none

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

        UnorderedUnitHeaderSizeReceived _ _ ->
            Audio.none

        InspectorSizeReceived _ _ ->
            Audio.none

        CameraReturnFinished ->
            Audio.none

        RouteEdgeFrameElapsed _ ->
            Audio.none

        BattlefieldMsg boardMsg ->
            battlefieldAudio boardMsg transition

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

                OrderMenu.OrderPicked unitId order ->
                    if canPickOrder unitId before then
                        orderPickAudio order

                    else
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

                GameMenu.SurrenderClicked ->
                    Audio.affirm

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
            directionAudio transition

        PathDirectionKeyPressed _ ->
            Audio.affirm

        PathEnterPressed ->
            if canConfirmPath before then
                destinationAudio Audio.confirm transition

            else
                Audio.none

        NextUnorderedUnitKeyPressed ->
            Audio.affirm

        ClearMoveClicked ->
            Audio.affirm

        CancelOrderClicked ->
            Audio.cancel

        CargoUnitClicked _ ->
            Audio.affirm

        CargoChoiceToggled _ checked ->
            if checked then
                Audio.affirm

            else
                Audio.cancel

        CargoPickupConfirmed ->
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

        WelcomeBriefingMsg briefingMsg ->
            case briefingMsg of
                WelcomeBriefing.HelpToggled _ ->
                    Audio.affirm

                WelcomeBriefing.Dismissed ->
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
                            if canContinueCombatWithEnter before then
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


battlefieldAudio :
    Battlefield.Msg
    -> { before : Model, after : Model }
    -> Audio.Event
battlefieldAudio msg ({ before } as transition) =
    let
        click : { detail : Int } -> Audio.Event
        click details =
            if suppressesBattlefieldClick details before then
                Audio.none

            else
                destinationAudio Audio.affirm transition
    in
    case msg of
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

                RotationChoices.DirectionActivationKeyPressed _ ->
                    directionAudio transition

                RotationChoices.ClickedDirection _ ->
                    if BattlefieldNavigation.suppressesClick before.navigation then
                        Audio.none

                    else
                        directionAudio transition

        Battlefield.ClickedUnit _ details ->
            click details

        Battlefield.PressedEnterOnUnit _ ->
            destinationAudio Audio.affirm transition

        Battlefield.PressedSpaceOnUnit _ ->
            destinationAudio Audio.affirm transition

        Battlefield.MouseOverUnit _ ->
            Audio.none

        Battlefield.ClickedDepot _ details ->
            click details

        Battlefield.PressedEnterOnDepot _ ->
            destinationAudio Audio.affirm transition

        Battlefield.PressedSpaceOnDepot _ ->
            destinationAudio Audio.affirm transition

        Battlefield.MouseOverDepot _ ->
            Audio.none

        Battlefield.ClickedDepotStock _ details ->
            click details

        Battlefield.PressedEnterOnDepotStock _ ->
            destinationAudio Audio.affirm transition

        Battlefield.PressedSpaceOnDepotStock _ ->
            destinationAudio Audio.affirm transition

        Battlefield.ClickedTile _ details ->
            click details

        Battlefield.PressedEnterOnTile _ ->
            destinationAudio Audio.affirm transition

        Battlefield.PressedSpaceOnTile _ ->
            destinationAudio Audio.affirm transition

        Battlefield.FocusedBoardUnit _ ->
            Audio.none

        Battlefield.FocusedBoardTile _ ->
            Audio.none

        Battlefield.TargetPreviewLeft ->
            Audio.none

        Battlefield.MouseOverTile _ ->
            Audio.none

        Battlefield.TouchInputReceived input ->
            if touchPickedTile input transition then
                destinationAudio Audio.affirm transition

            else
                Audio.none

        Battlefield.PointerPressed _ ->
            Audio.none

        Battlefield.WheelScrolled _ _ ->
            Audio.none

        Battlefield.HomePressed ->
            Audio.affirm


{-| Accepted deployments and indirect targets leave the picker. Moves and
unloads report rejection directly, since a valid exit can advance to another
passenger. An explicit retry can be rejected without changing the model.
-}
destinationAudio :
    Audio.Event
    -> { before : Model, after : Model }
    -> Audio.Event
destinationAudio accepted { before, after } =
    let
        rejected : Bool
        rejected =
            (destinationFeedback after == DestinationUnavailable)
                || choosingIndirectFire after
                || (factoryDeploymentSquares after /= Nothing)
    in
    if planningLocked after then
        Audio.affirm

    else if rejected then
        Audio.invalid

    else if factoryDeploymentSquares before /= Nothing then
        Audio.factoryDeploy

    else
        accepted


directionAudio : { before : Model, after : Model } -> Audio.Event
directionAudio { before, after } =
    if not (canSaveDirection before) then
        Audio.none

    else if choosingDirection after then
        Audio.invalid

    else
        Audio.confirm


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


playbackAudioInputs : Model -> PlaybackAudio.Inputs
playbackAudioInputs model =
    { animation = playback model
    , map = model.map
    , movementPaused = model.battlefieldViewport == Nothing
    , skipLossDialogs = model.skipUnitLossDialogs
    }


withAudio :
    Msg
    -> Model
    -> ( Model, Eff Msg )
    -> ( Model, Eff Msg )
withAudio msg before ( after, effect ) =
    let
        cue : Audio.Event
        cue =
            playAudio msg { before = before, after = after }
    in
    ( after
    , E.batch
        [ E.audio cue
        , effect
        , PlaybackAudio.transition
            { before = playbackAudioInputs before
            , after = playbackAudioInputs after
            }
        ]
    )


{-| Clear the active voices when the player app leaves this game page.
-}
stopPlaybackAudio : Model -> Eff msg
stopPlaybackAudio model =
    PlaybackAudio.stop (playbackAudioInputs model)



----------------------------------------------------------------
-- ANALYTICS --
----------------------------------------------------------------


track : Msg -> Analytics.Event
track msg =
    case msg of
        FactoryTargetClicked _ _ ->
            Analytics.none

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

        UnorderedUnitHeaderSizeReceived _ _ ->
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

        GameMenuMsg GameMenu.SurrenderClicked ->
            Analytics.noData "surrender clicked"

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

        CargoChoiceToggled _ _ ->
            Analytics.none

        CargoPickupConfirmed ->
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

        WelcomeBriefingMsg _ ->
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


shownGroundFreight : Model -> List Supply.GroundCrate
shownGroundFreight model =
    let
        loaded : List Coordinate
        loaded =
            loadedTruckExits model
    in
    List.filter (\crate -> not (List.member crate.position loaded)) model.supplyCrates


battlefieldView : Model -> Html Msg
battlefieldView model =
    let
        presentation : Battlefield.Presentation
        presentation =
            battlefieldPresentation model

        units : List Unit
        units =
            unitsWithActiveDeployment model

        args : Battlefield.Args
        args =
            { map = model.map
            , units = units
            , buildings = buildingsWithAvailableFuel model
            , supplyCrates = shownGroundFreight model
            , visibleTiles = model.visibleTiles
            , frame = model.frame
            , armyStyle = armyStyle model
            , selected = selectedPosition model
            , selectedUnitId = selectedUnit model |> Maybe.map .id
            , facingUnits =
                units
                    |> List.filter (unitShowsFacing model)
                    |> List.map .id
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
                , pageOrigin = Maybe.map .origin model.battlefieldViewport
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
                    { orders = battlefieldOrders (shownFactoryPlan model) orders
                    , unloadRoutes = plannedUnloadRoutes model
                    , freightUnloads = plannedFreightUnloads model
                    , factoryDeployments = plannedFactoryDeployments model
                    }
                , readyFactories = readyFactories model
                , discoveryFactories = discoveryFactories model
                , interaction = unitBattlefieldInteraction model
                }


reinforcement : Model -> Plan.Deployment -> Maybe Factory.Reinforcement
reinforcement model =
    previewReinforcement model (factoryUnitPreview model)


previewReinforcement :
    Model
    -> (QueuedUnit -> Maybe Unit)
    -> Plan.Deployment
    -> Maybe Factory.Reinforcement
previewReinforcement model preview deployment =
    let
        crates : List Supply.GroundCrate
        crates =
            case deployment.exitCrate of
                Just ExitCrate.Load ->
                    deploymentFreight model

                Just ExitCrate.Leave ->
                    []

                Nothing ->
                    Factory.deployedCrates model.supplyRules (shownFactoryPlan model)

        loadTruck : Factory.Reinforcement -> Factory.Reinforcement
        loadTruck entry =
            if entry.unit.kind == UnitKind.Truck then
                { entry
                    | unit =
                        entry.unit
                            |> Factory.preloadFreight model.supplyRules deployment.preload
                            |> loadAtExit crates
                }

            else
                entry
    in
    Factory.reinforcement model.factory.units preview deployment
        |> Maybe.map loadTruck


reinforcements : Model -> List Factory.Reinforcement
reinforcements model =
    shownFactoryPlan model
        |> Plan.deployments
        |> List.filterMap (reinforcement model)


plannedFactoryDeployments : Model -> List Battlefield.FactoryDeployment
plannedFactoryDeployments model =
    let
        marker : Factory.Reinforcement -> Battlefield.FactoryDeployment
        marker ({ unit, deployment } as entry) =
            let
                placed : Unit
                placed =
                    case Factory.parkedTruck model.units (plannedOrders model) entry of
                        Just truckId ->
                            Unit.setLocation (Location.Aboard truckId) unit

                        Nothing ->
                            unit
            in
            { unit = placed
            , path = Plan.path deployment
            , attackDirection = Plan.attackDirection deployment
            }
    in
    List.map marker (reinforcements model)


unitBattlefieldInteraction : Model -> Battlefield.Interaction
unitBattlefieldInteraction model =
    case factoryDeploymentSquares model of
        Just squares ->
            let
                purpose : Battlefield.DestinationPurpose
                purpose =
                    case Maybe.map .item (activeDeployment model) of
                        Just Factory.StoredCrate ->
                            Battlefield.FreightExit ResourceKind.Supply

                        _ ->
                            Battlefield.FactoryDeploymentSquare
            in
            Battlefield.ChoosingDestination
                { options = List.map Movement.start squares
                , purpose = purpose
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
                            unloadingStock (unloadUnits model) unloading.truck index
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
                                    case MovePlanning.purpose planning of
                                        MovePlanning.NormalMove ->
                                            Battlefield.MoveDestination

                                        MovePlanning.AttackMove ->
                                            Battlefield.AttackMoveDestination
                            in
                            Battlefield.ChoosingDestination
                                { options = MovePlanning.options planning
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
    case CurrentTurn.playbackFinances model.currentTurn of
        Just opening ->
            Finances.status opening

        Nothing ->
            Finances.status
                { balance = Purse.fromDollars (factoryAvailableCash model)
                , estimatedIncome = model.finances.estimatedIncome
                }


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
                { header =
                    GameMenu.panel
                        { enabled = canOpenDialog model
                        , turnNumber = displayedTurnNumber model
                        , matchup = model.matchup
                        , finances = visibleFinances model
                        , mobile = True
                        }
                        |> H.map GameMenuMsg
                , submit =
                    TurnControls.headerSubmit activity (turnSubmitLabel model)
                        |> H.map TurnControlsMsg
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
    case activeOrderMenu model of
        Just choices ->
            H.div
                [ A.css [ S.col, S.g2 ] ]
                [ title
                , OrderMenu.embedded choices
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
                            case savedOrderAction model unit of
                                Just saved ->
                                    UnitStatus.actionView saved

                                Nothing ->
                                    if canCancelOrder then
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
                            if aimingInPlace model then
                                "choose a direction to attack in place"

                            else if choosingFacing then
                                "choose a direction on the map"

                            else if choosingIndirectFire model then
                                "tap a target on the map"

                            else if canAttackInPlace model then
                                "drag a route or tap your square to attack in place."

                            else if pathPreview model /= Nothing then
                                "drag to trace a route, or tap a destination."

                            else
                                ""

                        context : Html Msg
                        context =
                            case unloadPlanning model.currentTurn.phase of
                                Just planning ->
                                    mobileUnloadPreview (unloadUnits model) planning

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
        menuUnit : OrderPlanning.Model -> Maybe Unit
        menuUnit =
            OrderPlanning.visibleOrderMenuUnit model.map (planningUnits model)
    in
    case orderMenuFor model menuUnit of
        Just choices ->
            case Unit.physicalPosition model.units choices.unit of
                Just position ->
                    OrderMenu.toHtml
                        Battlefield.projection
                        model.map
                        (BattlefieldNavigation.camera model.navigation)
                        position
                        choices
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
                    unloadingStock (unloadUnits model) planning.truck index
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
        unitAt : Coordinate -> Maybe Unit
        unitAt coordinate =
            ListUtil.find
                (\unit -> Unit.mapPosition unit == Just coordinate)
                (planningUnits model)

        inspectedUnit : Maybe Unit
        inspectedUnit =
            case selectedUnit model of
                Just unit ->
                    Just unit

                Nothing ->
                    inspectionPosition model |> Maybe.andThen unitAt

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
                        movementView model

                    else
                        []

                authoritativeUnit : Unit
                authoritativeUnit =
                    model.units
                        |> ListUtil.find (\original -> original.id == unit.id)
                        |> Maybe.withDefault unit

                preloaded : List Unit
                preloaded =
                    deploymentPassengers model

                cargoUnits : List Unit
                cargoUnits =
                    model.units
                        ++ preloaded
                        ++ List.map .unit (plannedFactoryDeployments model)

                -- Selecting a preview would discard the truck's unfinished deployment.
                inspectPassenger : UnitId -> Maybe Msg
                inspectPassenger id =
                    if List.any (\passenger -> passenger.id == id) preloaded then
                        Nothing

                    else
                        Just (CargoUnitClicked id)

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
                            choosingDirection model && not (choosingAmbush model)
                    in
                    (Maybe.map .id (selectedUnit model) == Just unit.id)
                        && not cancelInFooter
                        && ((pathPreview model /= Nothing) || choosingFacing)

                portraitAction : Maybe (UnitStatus.Action Msg)
                portraitAction =
                    case savedOrderAction model unit of
                        Just saved ->
                            Just saved

                        Nothing ->
                            if canCancelOrder then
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
                        { units = cargoUnits
                        , onSelectPassenger = inspectPassenger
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
        , buildings = buildingsWithAvailableFuel model
        , supplyCrates = shownGroundFreight model
        , visibleTiles = model.visibleTiles
        , position = position
        , unit = Maybe.map unitContent inspectedUnit
        }


ownerName : Model -> Unit -> Maybe String
ownerName model =
    PlaybackPresentation.ownerName (Matchup.players model.matchup)


movementView : Model -> List (Html Msg)
movementView model =
    let
        details : List (Html Msg)
        details =
            case selectedUnit model of
                Just unit ->
                    if not (isOwnUnit model unit) then
                        []

                    else if planningLocked model then
                        []

                    else if isChoosingUnload model then
                        []

                    else if Unit.carrierId unit /= Nothing then
                        transportDetails unit

                    else if choosingIndirectFire model then
                        indirectFireDetails unit

                    else if choosingAmbush model then
                        [ H.p
                            []
                            [ H.text "choose an ambush direction on the map, or press an arrow key / wasd"
                            ]
                        ]

                    else if choosingStandGround model then
                        [ H.p [] [ H.text "choose a stand ground direction on the map, or press an arrow key / wasd" ]
                        , H.p [] [ H.text "combat ready when attacked; does not fire" ]
                        , H.p [] [ H.text ("supplies: normal upkeep + " ++ String.fromInt unit.combatRules.readinessCost ++ " readiness") ]
                        ]

                    else if aimingInPlace model then
                        [ H.p []
                            [ H.text "attack in place. choose a direction on the map or press an arrow key or wasd." ]
                        ]

                    else if choosingDirection model then
                        [ H.p [] [ H.text "choose final attack direction around the destination. click to save, or press an arrow key or wasd." ]
                        ]

                    else if canAttackInPlace model then
                        [ H.p []
                            [ H.text "trace a route. to attack in place, select your square or press enter." ]
                        ]

                    else if choosingAttackRoute model then
                        [ H.p []
                            [ H.text "trace a route to a highlighted square." ]
                        ]

                    else
                        previewLoadingNotice model unit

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
    if List.isEmpty content then
        []

    else
        [ H.div
            [ A.css
                [ S.col
                , S.g2
                ]
            ]
            content
        ]


previewLoadingNotice : Model -> Unit -> List (Html Msg)
previewLoadingNotice model unit =
    let
        movement : Maybe MovePlanning
        movement =
            TurnLifecycle.planning model.currentTurn.phase
                |> Maybe.andThen OrderPlanning.movementPlanning
    in
    case movement of
        Just planning ->
            let
                destination : Coordinate
                destination =
                    planning.preview.destination

                canLoad : Bool
                canLoad =
                    (MovePlanning.purpose planning == MovePlanning.NormalMove)
                        && MovePlanning.canStop planning destination
            in
            if canLoad then
                loadingNotice model unit destination

            else
                []

        Nothing ->
            []


savedOrderAction : Model -> Unit -> Maybe (UnitStatus.Action Msg)
savedOrderAction model unit =
    let
        saved : Maybe Msg -> String -> UnitStatus.Action Msg
        saved onRevoke label =
            UnitStatus.SavedOrder
                { label = label
                , onRevoke = onRevoke
                }

        showReadOnlyOrder : Bool
        showReadOnlyOrder =
            case model.currentTurn.phase of
                TurnLifecycle.WaitingForOpponent _ ->
                    isOwnUnit model unit
                        && (model.currentTurn.outcome == Nothing)

                TurnLifecycle.Planning { unitPlanning } ->
                    case unitPlanning of
                        OrderPlanning.ChoosingDismountedInfantry truckId _ ->
                            unit.id == truckId

                        OrderPlanning.ConfirmingSubmission _ ->
                            selectedUnitId model == Just unit.id

                        _ ->
                            False

                _ ->
                    False
    in
    if canRevokeOrder model unit then
        savedOrderLabel model unit
            |> Maybe.map (saved (Just ClearMoveClicked))

    else if showReadOnlyOrder then
        savedOrderLabel model unit
            |> Maybe.map (saved Nothing)

    else
        Nothing


savedOrderLabel : Model -> Unit -> Maybe String
savedOrderLabel model unit =
    case Plan.deploymentFor unit.id (shownFactoryPlan model) of
        Just deployment ->
            let
                partner : Maybe Unit
                partner =
                    boardingPartner model unit (Plan.finalPosition deployment)

                unloading : Bool
                unloading =
                    List.any (\order -> order.unitId == unit.id) (plannedOrders model)
            in
            if unloading then
                Just "deploy and unload"

            else if Unit.freightCount unit > 0 then
                Just "deploy and load cargo"

            else if deployment.preload /= Nothing then
                Just "deploy and load passengers"

            else
                case ( deployment.order, partner ) of
                    ( Plan.LoadDepot _ _ _, _ ) ->
                        Just "deploy and load cargo"

                    ( Plan.LoadDrums _ _ Nothing, Nothing ) ->
                        Just "deploy and load fuel drums"

                    ( Plan.LoadDrums _ _ _, _ ) ->
                        Just "deploy and load cargo"

                    ( Plan.PickUpGroundFreight _ _, _ ) ->
                        Just "deploy and load cargo"

                    ( _, Just _ ) ->
                        if unit.kind == UnitKind.Truck then
                            Just "deploy and load passengers"

                        else
                            Just "deploy and board truck"

                    ( _, Nothing ) ->
                        Just "deploy"

        Nothing ->
            plannedOrders model
                |> ListUtil.find (\order -> order.unitId == unit.id)
                |> Maybe.map (plannedOrderLabel model unit)


plannedOrderLabel : Model -> Unit -> PlannedOrder -> String
plannedOrderLabel model unit order =
    case order.action of
        PlannedOrder.SupplyTransfer _ ->
            "cargo run"

        PlannedOrder.IndirectFire _ ->
            UnitOrder.label UnitOrder.IndirectFire

        PlannedOrder.StandGround _ ->
            UnitOrder.label UnitOrder.StandGround

        PlannedOrder.Sabotage _ ->
            UnitOrder.label UnitOrder.Sabotage

        PlannedOrder.DigIn _ ->
            UnitOrder.label UnitOrder.DigIn

        PlannedOrder.Ambush _ ->
            UnitOrder.label UnitOrder.Ambush

        PlannedOrder.AttackMove _ ->
            UnitOrder.label UnitOrder.AttackMove

        PlannedOrder.Unload _ ->
            "unload"

        PlannedOrder.Hold _ ->
            transportOrderLabel model unit order

        PlannedOrder.Move _ ->
            transportOrderLabel model unit order


boardingPartner : Model -> Unit -> Coordinate -> Maybe Unit
boardingPartner model unit destination =
    let
        projected : Factory.Transport
        projected =
            Factory.transport
                (reinforcements model)
                (planningUnits model)
                (plannedOrders model)
    in
    PlannedTransport.loadingTarget projected.units unit destination projected.orders


transportOrderLabel : Model -> Unit -> PlannedOrder -> String
transportOrderLabel model unit order =
    let
        boarding : Bool
        boarding =
            boardingPartner model unit (PlannedOrder.destination order) /= Nothing
    in
    if not (List.isEmpty (PlannedOrder.unloads order)) then
        "unload"

    else if boarding then
        if unit.kind == UnitKind.Truck then
            "load passengers"

        else
            "board truck"

    else if PlannedOrder.isMoving order then
        UnitOrder.label UnitOrder.Move

    else
        UnitOrder.label UnitOrder.HoldPosition


unitShowsFacing : Model -> Unit -> Bool
unitShowsFacing model unit =
    let
        previewingFacing : Bool
        previewingFacing =
            (choosingAmbush model || choosingStandGround model || aimingInPlace model)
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
                ++ String.fromInt unit.combatRules.indirectShotCost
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
    case boardingPartner model unit destination of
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
                (unloadUnits model)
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
        , Dialog.footer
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
    case model.welcomeBriefing of
        BriefingClosed ->
            Nothing

        BriefingOpen help ->
            WelcomeBriefing.dialog
                { mapName = MapId.label model.mapType
                , map = model.map
                , player = ownPlayerNumber model
                , buildings = model.buildings
                , units = model.units
                , factory = model.factory
                , cash = factoryAvailableCash model
                , turn = model.currentTurn.number
                , help = help
                }
                |> Dialog.map WelcomeBriefingMsg
                |> Just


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
                { surrender = surrenderState model
                , mobile = isMobileView model
                , cashIncome =
                    visibleFinances model
                        |> Maybe.map .estimatedIncome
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

        LoadingTruck queued choices ->
            let
                picker : TruckLoading -> Dialog Msg
                picker loading =
                    CargoPicker.preloadDialog
                        { onCheck = CargoChoiceToggled
                        , confirm = CargoPickupConfirmed
                        , cancel = DialogDismissed
                        }
                        loading.preview
                        (CargoPickup.pickerDetails loading.selection)
            in
            truckLoading model queued choices |> Maybe.map picker

        ChoosingFactoryTarget id ->
            battlefieldUnit id model
                |> Maybe.andThen (factoryTargetDialog model)

        FactoryOpen position selection ->
            if gameInProgress model && Factory.owns (ownPlayerNumber model) model.buildings position then
                FactoryDialog.dialog
                    model.shared.screenSize
                    selection
                    (factoryDetails position model)
                    |> Dialog.map FactoryMsg
                    |> Just

            else
                Nothing

        MenuClosed ->
            Nothing


factoryTargetDialog : Model -> Unit -> Maybe (Dialog Msg)
factoryTargetDialog model unit =
    let
        unitAction : OrderPlanning.Model -> String
        unitAction planning =
            case
                OrderPlanning.unitSelection
                    model.map
                    (planningUnits model)
                    (ownPlayerNumber model)
                    unit
                    planning
            of
                UnitSelection _ ->
                    "give orders"

                Inspecting _ ->
                    "inspect unit"

        description : String
        description =
            if Plan.deploymentFor unit.id (shownFactoryPlan model) /= Nothing then
                "inspect unit"

            else
                TurnLifecycle.planning model.currentTurn.phase
                    |> Maybe.map unitAction
                    |> Maybe.withDefault "inspect unit"

        picker : Coordinate -> Dialog Msg
        picker position =
            FactoryDialog.targetDialog
                { unit = unit
                , description = description
                , onUnit = FactoryTargetClicked unit.id OccupyingUnit
                , onFactory = FactoryTargetClicked unit.id OccupiedFactory
                , onClose = DialogDismissed
                }
                (factoryDetails position model)
    in
    Unit.mapPosition unit |> Maybe.map picker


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


cargoPickerDialog : CargoSelection -> Dialog Msg
cargoPickerDialog selection =
    let
        confirm : Maybe Msg
        confirm =
            if CargoPickup.canConfirm selection then
                Just CargoPickupConfirmed

            else
                Nothing
    in
    CargoPicker.dialog
        { onCheck = CargoChoiceToggled
        , confirm = confirm
        , skip = DialogDismissed
        , cancel = EscapePressed
        }
        (CargoPickup.pickerDetails selection)


planningDialog : Model -> () -> Maybe (Dialog Msg)
planningDialog model _ =
    case TurnLifecycle.planning model.currentTurn.phase of
        Just (OrderPlanning.ConfirmingSubmission _) ->
            Just (submissionWarning model)

        Just (OrderPlanning.ChoosingPassengers choice) ->
            Just (unloadChecklist model choice)

        Just ((OrderPlanning.ChoosingDismountedInfantry _ _) as planning) ->
            Just
                (OrderPlanning.dismountedInfantryChoices (planningUnits model) planning
                    |> dismountedInfantryDialog
                )

        Just planning ->
            cargoSelection model planning
                |> Maybe.map cargoPickerDialog

        Nothing ->
            Nothing


ownedFactoryPositions : Model -> List Coordinate
ownedFactoryPositions model =
    model.buildings
        |> List.filter (Factory.isOwnedBy (ownPlayerNumber model))
        |> List.map .position


discoveryFactories : Model -> List Coordinate
discoveryFactories model =
    if
        (model.currentTurn.number == 1)
            && not model.factoryDiscoveryDismissed
            && not (planningLocked model)
            && canBrowseFactories model
    then
        ownedFactoryPositions model

    else
        []


{-| A first purchase can make crates available at a factory with no
opening stock. Check owned factories, including those absent from crateStock.
-}
readyFactories : Model -> List Coordinate
readyFactories model =
    if planningLocked model then
        []

    else
        let
            canDeployCrate : Coordinate -> Bool
            canDeployCrate position =
                let
                    crates : Factory.Crates
                    crates =
                        factoryCrates position model
                in
                not (List.isEmpty (crateDeploymentSquares position crates model))

            factoriesWithCrates : List Coordinate
            factoriesWithCrates =
                List.filter canDeployCrate (ownedFactoryPositions model)
        in
        case List.filter QueuedUnit.isReady model.factory.units of
            [] ->
                factoriesWithCrates

            ready ->
                let
                    status : QueuedUnit -> FactoryDialog.DeploymentStatus
                    status =
                        deploymentStatus model (deploymentFuel model)

                    include : QueuedUnit -> List Coordinate -> List Coordinate
                    include unit positions =
                        if List.member unit.factory positions then
                            positions

                        else if FactoryDialog.isReady (status unit) then
                            unit.factory :: positions

                        else
                            positions
                in
                List.foldl include factoriesWithCrates ready


{-| Build reservations before returning the per-unit function so
the whole queue shares the current plan's exits and fuel.
-}
deploymentStatus :
    Model
    -> DeploymentFuel.Allocation
    -> QueuedUnit
    -> FactoryDialog.DeploymentStatus
deploymentStatus model fuel =
    let
        plan : Plan
        plan =
            shownFactoryPlan model

        orders : List PlannedOrder
        orders =
            plannedOrders model

        player : PlayerNumber
        player =
            ownPlayerNumber model

        preview : QueuedUnit -> Maybe Unit
        preview =
            Factory.previewUnit player model.unitStats fuel

        deploying : List Factory.Reinforcement
        deploying =
            Plan.deployments plan
                |> List.filterMap
                    (previewReinforcement model preview)

        exits : Factory.ExitReservations
        exits =
            Factory.exitReservations player (planningUnits model) orders deploying

        status : QueuedUnit -> FactoryDialog.DeploymentStatus
        status unit =
            case Plan.deploymentFor unit.id plan of
                Just deployment ->
                    let
                        boardingTruck : Maybe UnitId
                        boardingTruck =
                            deploying
                                |> ListUtil.find (\entry -> entry.queued.id == unit.id)
                                |> Maybe.andThen (Factory.parkedTruck model.units orders)
                    in
                    case boardingTruck of
                        Just _ ->
                            FactoryDialog.BoardingTruck deployment.destination

                        Nothing ->
                            FactoryDialog.Planned deployment.destination

                Nothing ->
                    if loadingAtFactory plan orders unit.id then
                        FactoryDialog.LoadingOntoTruck

                    else
                        case preview unit of
                            Nothing ->
                                FactoryDialog.SquaresBlocked

                            Just previewedUnit ->
                                let
                                    targets : List Factory.DeploymentTarget
                                    targets =
                                        Factory.deploymentTargets
                                            model.map
                                            model.movementRules
                                            exits
                                            unit
                                            previewedUnit
                                in
                                if List.isEmpty targets then
                                    FactoryDialog.SquaresBlocked

                                else
                                    FactoryDialog.Ready
                                        (Maybe.andThen .fuel previewedUnit.resources)
    in
    status


factoryDetails : Coordinate -> Model -> FactoryDialog.Details
factoryDetails position model =
    let
        fuel : DeploymentFuel.Allocation
        fuel =
            deploymentFuel model

        production : Factory.Production
        production =
            Factory.productionAt position model.factory (shownFactoryPlan model)

        crates : Factory.Crates
        crates =
            factoryCrates position model

        crateStatus : Maybe Int -> FactoryDialog.CrateStatus
        crateStatus =
            if List.isEmpty (crateDeploymentSquares position crates model) then
                FactoryDialog.CrateSquaresBlocked

            else
                FactoryDialog.CrateReady

        placementStatus : Plan.CrateDeployment -> FactoryDialog.CrateStatus
        placementStatus crate =
            if crateLoadsOntoTruck model crate then
                FactoryDialog.CrateOnTruck crate

            else
                FactoryDialog.CratePlanned crate

        stored : Int
        stored =
            crates.available - List.length crates.refundable

        crateRows : List FactoryDialog.CrateStatus
        crateRows =
            List.map placementStatus crates.deployments
                ++ List.repeat crates.loading FactoryDialog.CrateLoadingOntoTruck
                ++ List.map (Just >> crateStatus) crates.refundable
                ++ List.repeat stored (crateStatus Nothing)

        readyRows : List FactoryDialog.DeploymentRow
        readyRows =
            case production.ready of
                [] ->
                    []

                ready ->
                    let
                        status : QueuedUnit -> FactoryDialog.DeploymentStatus
                        status =
                            deploymentStatus model fuel

                        row : QueuedUnit -> FactoryDialog.DeploymentRow
                        row unit =
                            { unit = unit
                            , status = status unit
                            }
                    in
                    List.map row ready
    in
    { player = ownPlayerNumber model
    , cash = factoryAvailableCash model
    , estimatedIncome = model.finances.estimatedIncome
    , fuel = DeploymentFuel.available position fuel
    , buildTurns = model.factory.buildTurns
    , catalog = model.factory.catalog
    , cratePrice = model.factory.cratePrice
    , slots = production.slots
    , building = production.building
    , purchases = production.purchases
    , ready = readyRows
    , readyCrates = crateRows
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

    else if canResign model then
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
        surrender : TurnControls.SurrenderState
        surrender =
            if canOpenDialog model then
                surrenderState model

            else
                TurnControls.SurrenderUnavailable

        zoomPercent : Int
        zoomPercent =
            round ((BattlefieldNavigation.camera model.navigation).zoom * 100)
    in
    TurnControls.panel
        [ Lazy.lazy2 turnSubmit (turnActivity model) (turnSubmitLabel model)
        , Lazy.lazy viewControls zoomPercent
        , TurnControls.surrender surrender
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
            case activeOrderMenu model of
                Just choices ->
                    OrderMenu.keyCommands choices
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
            if PlanningReports.hasPending model.planningReports then
                Time.every 1000 PlanningErrorReportTick

            else
                Sub.none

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
