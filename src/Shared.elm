module Shared exposing
    ( Model
    , Msg
    , addError
    , audioMuteButtonClicked
    , devPanelErrors
    , devPanelMsg
    , gotFromJsError
    , init
    , isMobileView
    , keyCommands
    , listeners
    , maybeAddError
    , planningErrorDetails
    , setAudioMute
    , setAudioVolumes
    , setDevPanelOpen
    , setScreenSize
    , setSeed
    , subscriptions
    , update
    )

import ApiRequest
import Audio
import Browser.Dom
import Browser.Navigation as Navigation
import Deployment
import DevPanel
import Effect as E exposing (Eff)
import Error exposing (Error)
import ErrorHistory
import Features
import Game.Coordinate exposing (Coordinate)
import Game.DirectionPlanning as DirectionPlanning
import Game.Factory as Factory
import Game.IndirectFirePlanning as IndirectFirePlanning
import Game.Movement as Movement
import Game.OrderDependencies as OrderDependencies
import Game.OrderPlanning as OrderPlanning
import Game.PlannedTransport as PlannedTransport
import Game.PlayerNumber as PlayerNumber
import Game.Terrain as Terrain
import Game.TurnPlayback as TurnPlayback
import Game.UnitId as UnitId
import Game.UnitKind as UnitKind
import Game.UnitOrder as UnitOrder
import Json.Decode as Decode
import KeyCmd exposing (KeyCmd)
import LocalStorage exposing (LocalStorage)
import OperatingSystem exposing (OperatingSystem)
import Ports.Js.From as FromJs
import Random
import ScreenSize exposing (ScreenSize)
import SessionId exposing (SessionId)
import Time
import Url exposing (Url)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| Browser state and diagnostics shared by all applications.
`now` is the latest browser clock sample, initialized by JavaScript and refreshed
by the shared clock subscription. `origin` contains the scheme, hostname, and
optional port for constructing complete application links. `screenSize` is the
viewport size from startup flags or the last page to measure it.
`timeZone` comes from the browser's startup offsets and is used to display
calendar dates and clock times.
-}
type alias Model =
    { deployment : Deployment.Model
    , now : Time.Posix
    , timeZone : Time.Zone
    , key : Navigation.Key
    , screenSize : ScreenSize
    , operatingSystem : OperatingSystem
    , localStorage : LocalStorage
    , features : Features.Model
    , seed : Random.Seed
    , sessionId : SessionId
    , errors : ErrorHistory.Model Error
    , devPanel : DevPanel.Model
    , devPanelOpen : Bool
    , audioMute : Audio.MuteState
    , audioVolumes : Audio.Volumes
    , origin : String
    }


type Msg
    = CurrentTimeReceived Time.Posix
    | GotLocalstorage LocalStorage
    | GotFromJsError FromJs.Error
    | AudioErrorReceived Error
    | DevPanelToggleKeyPressed
    | DevPanelMsg DevPanel.Msg
    | DevPanelTabFocused (Result Browser.Dom.Error ())
    | AudioMuteButtonClicked



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init :
    Time.Posix
    -> Time.Zone
    -> Random.Seed
    -> SessionId
    -> OperatingSystem
    -> ScreenSize
    -> LocalStorage
    -> Url
    -> Navigation.Key
    -> Model
init now timeZone seed sessionId operatingSystem screenSize localStorage url key =
    let
        ( features, featuresError ) =
            Features.init localStorage

        ( audioMute, muteError ) =
            Audio.loadMutePreference localStorage

        ( audioVolumes, volumesError ) =
            Audio.loadVolumesPreference localStorage
    in
    { deployment = Deployment.init url
    , now = now
    , timeZone = timeZone
    , key = key
    , screenSize = screenSize
    , operatingSystem = operatingSystem
    , localStorage = localStorage
    , features = features
    , seed = seed
    , sessionId = sessionId
    , errors = ErrorHistory.init
    , devPanel = DevPanel.init
    , devPanelOpen = False
    , audioMute = audioMute
    , audioVolumes = audioVolumes
    , origin =
        Url.toString
            { url
                | path = ""
                , query = Nothing
                , fragment = Nothing
            }
    }
        |> maybeAddError muteError
        |> maybeAddError volumesError
        |> maybeAddError featuresError



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


{-| Use the same device and viewport rules for mobile layout in every app.
-}
isMobileView : Model -> Bool
isMobileView model =
    ScreenSize.usesMobileLayout model.operatingSystem model.screenSize


audioMuteButtonClicked : Msg
audioMuteButtonClicked =
    AudioMuteButtonClicked


devPanelErrors : Model -> List DevPanel.Error
devPanelErrors model =
    List.map toDevPanelError model.errors.errors


devPanelMsg : DevPanel.Msg -> Msg
devPanelMsg =
    DevPanelMsg


gotFromJsError : FromJs.Error -> Msg
gotFromJsError =
    GotFromJsError


setAudioMute : Audio.MuteState -> Model -> Model
setAudioMute audioMute model =
    { model | audioMute = audioMute }


setAudioVolumes : Audio.Volumes -> Model -> Model
setAudioVolumes audioVolumes model =
    { model | audioVolumes = audioVolumes }


setScreenSize : ScreenSize -> Model -> Model
setScreenSize screenSize model =
    { model | screenSize = screenSize }


setSeed : Random.Seed -> Model -> Model
setSeed seed model =
    { model | seed = seed }


addError : Error -> Model -> Model
addError error =
    maybeAddError (Just error)


maybeAddError : Maybe Error -> Model -> Model
maybeAddError maybeError model =
    { model | errors = ErrorHistory.add maybeError model.errors }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


audioErrorDecoder : Decode.Decoder Error
audioErrorDecoder =
    Decode.map2
        (\operation details -> Error.AudioFailed { operation = operation, details = details })
        (Decode.field "operation" Decode.string)
        (Decode.field "details" Decode.string)


setDevPanelOpen : Bool -> Model -> Model
setDevPanelOpen devPanelOpen model =
    { model | devPanelOpen = devPanelOpen }


toDevPanelError : Error -> DevPanel.Error
toDevPanelError error =
    case error of
        Error.TestError ->
            DevPanel.Error
                { title = "test error"
                , details = "this error was added with the test error button."
                }

        Error.LocalStorageDecodeFailed failure ->
            DevPanel.Error
                { title = "local storage decode failed"
                , details = failure.key ++ ": " ++ Decode.errorToString failure.error
                }

        Error.UnitOwnerNotFound missing ->
            DevPanel.Error
                { title = "unit owner not found"
                , details = "unit " ++ UnitId.toString missing.unitId ++ " · " ++ PlayerNumber.label missing.playerNumber
                }

        Error.FromJsFailed failure ->
            DevPanel.Error
                { title = "javascript message failed"
                , details = FromJs.errorToString failure
                }

        Error.AudioFailed failure ->
            DevPanel.Error
                { title = "audio " ++ failure.operation
                , details = failure.details
                }

        Error.DeploymentStatusFailed failure ->
            DevPanel.Error
                { title = "deployment status failed"
                , details = ApiRequest.errorDetails failure
                }

        Error.ElementFocusFailed failure ->
            DevPanel.Error
                { title = "element focus failed"
                , details = domErrorDetails failure
                }

        Error.BattlefieldMeasurementFailed failure ->
            DevPanel.Error
                { title = "battlefield measurement failed"
                , details = domErrorDetails failure
                }

        Error.ElementScrollFailed failure ->
            DevPanel.Error
                { title = "element scroll failed"
                , details = domErrorDetails failure
                }

        Error.OrderPlanningInvariantViolated violation ->
            DevPanel.Error
                { title = "order planning invariant violated"
                , details = planningErrorDetails violation
                }

        Error.PlanningErrorReportFailed message ->
            DevPanel.Error
                { title = "could not report planning error"
                , details = message
                }

        Error.AnalyticsRecordingFailed failure ->
            DevPanel.Error
                { title = "could not record analytics"
                , details = ApiRequest.errorDetails failure
                }

        Error.TurnPlaybackInvariantViolated (TurnPlayback.TooFewFrames missing) ->
            DevPanel.Error
                { title = "turn playback invariant violated"
                , details =
                    "resolved turn "
                        ++ String.fromInt missing.resolvedTurn
                        ++ " has "
                        ++ String.fromInt missing.frameCount
                        ++ " playback frames (expected at least two)"
                }


domErrorDetails : Browser.Dom.Error -> String
domErrorDetails failure =
    case failure of
        Browser.Dom.NotFound elementHtmlId ->
            "could not find element \"" ++ elementHtmlId ++ "\"."


planningErrorDetails : OrderPlanning.InvariantViolation -> String
planningErrorDetails violation =
    case violation of
        OrderPlanning.PlanningUnitNotFound unitId ->
            "planning unit not found: " ++ UnitId.toString unitId

        OrderPlanning.FactoryDeploymentUnitNotFound missing ->
            "queued unit "
                ++ UnitId.toString missing.unitId
                ++ " not found for deployment at exit "
                ++ coordinateLabel missing.exit
                ++ " with destination "
                ++ coordinateLabel missing.destination

        OrderPlanning.FactoryDeploymentBlocked unit square ->
            "factory deployment of "
                ++ UnitKind.label unit.kind
                ++ " "
                ++ UnitId.toString unit.id
                ++ " from "
                ++ coordinateLabel unit.factory
                ++ " blocked at "
                ++ blockedDeploymentDetails square

        OrderPlanning.OrderPickedWithoutActiveMenu order ->
            "order picked without an active order menu: " ++ UnitOrder.label order

        OrderPlanning.OrderUnitHasNoPosition unitId ->
            "order unit has no position: " ++ UnitId.toString unitId

        OrderPlanning.LoadingOrderNotFound unitId ->
            "loading order not found: " ++ UnitId.toString unitId

        OrderPlanning.DismountTruckOrderNotFound truckId ->
            "truck order not found for infantry dismount: " ++ UnitId.toString truckId

        OrderPlanning.MovementInvariantViolated (Movement.RuleNotFound missing) ->
            "movement rule not found for "
                ++ UnitKind.label missing.kind
                ++ " "
                ++ UnitId.toString missing.unitId

        OrderPlanning.PassengerNotAboard relationship ->
            "passenger "
                ++ UnitId.toString relationship.passengerId
                ++ " is not aboard truck "
                ++ UnitId.toString relationship.truckId

        OrderPlanning.TransportInvariantViolated transport ->
            case transport of
                PlannedTransport.CarrierNotFound missing ->
                    "carrier " ++ UnitId.toString missing.carrierId ++ " not found for passenger " ++ UnitId.toString missing.passengerId

                PlannedTransport.CarrierNotOnMap missing ->
                    "carrier " ++ UnitId.toString missing.carrierId ++ " not on map for passenger " ++ UnitId.toString missing.passengerId

                PlannedTransport.ReceiverHasNoPosition unitId ->
                    "receiver has no position: " ++ UnitId.toString unitId

                PlannedTransport.UnloadPassengerNotFound unitId ->
                    "planned unload passenger not found: " ++ UnitId.toString unitId

                PlannedTransport.UnloadPassengerNotAboard relationship ->
                    "planned unload passenger "
                        ++ UnitId.toString relationship.passengerId
                        ++ " is not aboard truck "
                        ++ UnitId.toString relationship.truckId

        OrderPlanning.OrderDependenciesInvariantViolated dependency ->
            case dependency of
                OrderDependencies.OrderUnitNotFound unitId ->
                    "order unit not found: " ++ UnitId.toString unitId

        OrderPlanning.DirectionInvariantViolated direction ->
            case direction of
                DirectionPlanning.OrderUnitNotOnMap unitId ->
                    "direction order unit not on map: " ++ UnitId.toString unitId

        OrderPlanning.IndirectFireInvariantViolated indirectFire ->
            case indirectFire of
                IndirectFirePlanning.OrderUnitNotOnMap unitId ->
                    "indirect fire order unit not on map: " ++ UnitId.toString unitId


blockedDeploymentDetails : OrderPlanning.BlockedDeploymentSquare -> String
blockedDeploymentDetails square =
    case square of
        OrderPlanning.DeploymentExit position blocker ->
            "exit " ++ coordinateLabel position ++ " because " ++ exitBlockerDetails blocker

        OrderPlanning.DeploymentDestination position reservation ->
            "destination " ++ coordinateLabel position ++ " because " ++ reservationDetails reservation


exitBlockerDetails : Factory.ExitBlocker -> String
exitBlockerDetails blocker =
    case blocker of
        Factory.ExitOutsideMap ->
            "the square is outside the map"

        Factory.ExitNotBesideFactory ->
            "the square is neither on nor adjacent to the factory"

        Factory.ExitOccupied unitId ->
            "unit " ++ UnitId.toString unitId ++ " starts there"

        Factory.ExitReserved reservation ->
            reservationDetails reservation

        Factory.ExitImpassable terrain ->
            "the unit cannot deploy on " ++ Terrain.label { includeRoadShape = True } terrain

        Factory.ExitMovementRuleMissing ->
            "the unit kind has no movement rule"


reservationDetails : Factory.ReservationSource -> String
reservationDetails reservation =
    case reservation of
        Factory.StationaryUnit unitId ->
            "unit " ++ UnitId.toString unitId ++ " plans to stay there"

        Factory.UnitArrival unitId ->
            "unit " ++ UnitId.toString unitId ++ " plans to move there"

        Factory.PassengerUnload unload ->
            "truck "
                ++ UnitId.toString unload.truckId
                ++ " plans to unload passenger "
                ++ UnitId.toString unload.passengerId
                ++ " there"

        Factory.FactoryExit unitId ->
            "queued unit " ++ UnitId.toString unitId ++ " plans to deploy there"

        Factory.FactoryDestination unitId ->
            "queued unit " ++ UnitId.toString unitId ++ " plans to end its move there"


coordinateLabel : Coordinate -> String
coordinateLabel position =
    "(" ++ String.fromInt position.x ++ ", " ++ String.fromInt position.y ++ ")"



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


update : Msg -> Model -> ( Model, Eff Msg )
update msg model =
    case msg of
        CurrentTimeReceived now ->
            ( { model | now = now }
            , E.none
            )

        AudioMuteButtonClicked ->
            let
                audioMute : Audio.MuteState
                audioMute =
                    Audio.toggleMute model.audioMute
            in
            ( setAudioMute audioMute model
            , E.batch
                [ E.audio (Audio.SetMute audioMute)
                , E.setLocalStorage (Audio.encodeMutePreference audioMute)
                ]
            )

        DevPanelToggleKeyPressed ->
            ( model
                |> setDevPanelOpen (not model.devPanelOpen)
            , E.none
            )

        DevPanelMsg panelMsg ->
            handleDevPanelMsg panelMsg model

        DevPanelTabFocused result ->
            case result of
                Ok () ->
                    ( model
                    , E.none
                    )

                Err error ->
                    ( addError (Error.ElementFocusFailed error) model
                    , E.none
                    )

        GotLocalstorage localStorage ->
            let
                ( features, featuresError ) =
                    Features.init localStorage

                ( audioMute, muteError ) =
                    Audio.loadMutePreference localStorage

                ( audioVolumes, volumesError ) =
                    Audio.loadVolumesPreference localStorage

                muteEffect : Eff Msg
                muteEffect =
                    if audioMute == model.audioMute then
                        E.none

                    else
                        E.audio (Audio.SetMute audioMute)

                volumesEffect : Eff Msg
                volumesEffect =
                    if audioVolumes == model.audioVolumes then
                        E.none

                    else
                        E.audio (Audio.SetVolumes audioVolumes)
            in
            ( { model
                | localStorage = localStorage
                , features = features
                , audioMute = audioMute
                , audioVolumes = audioVolumes
              }
                |> maybeAddError muteError
                |> maybeAddError volumesError
                |> maybeAddError featuresError
            , E.batch [ muteEffect, volumesEffect ]
            )

        GotFromJsError error ->
            ( addError (Error.FromJsFailed error) model, E.none )

        AudioErrorReceived error ->
            ( addError error model, E.none )


handleDevPanelMsg : DevPanel.Msg -> Model -> ( Model, Eff Msg )
handleDevPanelMsg msg model =
    case msg of
        DevPanel.Canceled ->
            ( model
                |> setDevPanelOpen False
            , E.none
            )

        DevPanel.TabClicked tab ->
            let
                panel : DevPanel.Model
                panel =
                    model.devPanel
            in
            ( { model
                | devPanel =
                    { panel | selectedTab = tab }
              }
            , E.none
            )

        DevPanel.TabNavigationPressed tab ->
            let
                panel : DevPanel.Model
                panel =
                    model.devPanel
            in
            ( { model
                | devPanel =
                    { panel | selectedTab = tab }
              }
            , E.focus
                { htmlId = DevPanel.tabHtmlId tab }
                DevPanelTabFocused
            )

        DevPanel.FeatureCheckboxChanged feature isEnabled ->
            let
                features : Features.Model
                features =
                    Features.setEnabled feature isEnabled model.features
            in
            ( { model | features = features }
            , E.setLocalStorage (Features.encodePreference features)
            )

        DevPanel.TestErrorButtonClicked ->
            ( addError Error.TestError model, E.none )



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


subscriptions : Sub Msg
subscriptions =
    Time.every 1000 CurrentTimeReceived


keyCommands : KeyCmd Msg
keyCommands =
    KeyCmd.backQuote DevPanelToggleKeyPressed


listeners : FromJs.Listener Msg
listeners =
    FromJs.batch
        [ FromJs.data
            "local storage changed"
            LocalStorage.decoder
            GotLocalstorage
        , FromJs.data
            "audio error"
            audioErrorDecoder
            AudioErrorReceived
        ]
