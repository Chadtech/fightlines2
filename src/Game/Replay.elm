module Game.Replay exposing
    ( Flags
    , Model
    , Msg(..)
    , ambience
    , dialog
    , firingInfantry
    , getShared
    , init
    , keyCommands
    , load
    , movingUnits
    , setShared
    , subscriptions
    , update
    , view
    )

import Api.Enum.PlayerNumber as PlayerNumberEnum exposing (PlayerNumber(..))
import Api.Enum.TurnEventKind as TurnEventKind
import Api.Object
import Api.Object.GameSnapshot as SnapshotApi
import Api.Object.LoggedGame as LoggedGameApi
import Api.Query
import ApiRequest
import Audio
import Browser.Dom
import Effect as E exposing (Eff)
import Error
import Features
import Game.AnimationFrame as AnimationFrame
import Game.Archive as Archive
import Game.Assets as Assets
import Game.BattlefieldNavigation as BattlefieldNavigation
import Game.BattlefieldSnapshot as BattlefieldSnapshot
import Game.Camera as Camera
import Game.Chat as Chat
import Game.CombatTheaterCalibrations as CombatTheaterCalibrations
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Inspection as Inspection exposing (Inspection(..))
import Game.LogId as GameLogId exposing (GameLogId)
import Game.PlaybackPresentation as PlaybackPresentation
import Game.PlayerNumber as PlayerNumber
import Game.RecordedOrder as RecordedOrder exposing (RecordedOrder)
import Game.Turn as Turn
import Game.TurnPlayback as TurnPlayback
import Game.Unit as Unit exposing (Unit)
import Game.UnitId as UnitId exposing (UnitId)
import Game.View.Battlefield as Battlefield
import Game.View.BattlefieldInspection as BattlefieldInspection
import Game.View.BattlefieldWorkspace as BattlefieldWorkspace exposing (BattlefieldViewport)
import Game.View.Chat as ChatView
import Game.View.CombatTheater as CombatTheater
import Game.View.InspectionHelp as InspectionHelp
import Game.View.TurnControls as TurnControls
import Game.View.UnitDeath as UnitDeath
import Game.View.UnitStatus as UnitStatus
import Graphql.Http
import Graphql.Operation exposing (RootQuery)
import Graphql.SelectionSet as SS
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import KeyCmd
import Ports.Js.To as ToJs
import ScreenSize exposing (ScreenSize)
import Shared
import Style as S
import Time
import Util.List as ListUtil
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.Checkbox as Checkbox
import View.Dialog as Dialog exposing (Dialog)
import View.Layout as Layout
import View.Select as Select



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Position =
    { turn : Int
    , player : PlayerNumber
    , fogOfWar : Bool
    }


type alias RecordedTurn =
    { battlefield : BattlefieldSnapshot.Snapshot
    , frames : List TurnPlayback.Frame
    , resolution : Maybe Turn.Resolution
    , orders : List RecordedOrder
    }


type alias Flags =
    { game : Archive.Game
    , turn : RecordedTurn
    , messages : List Chat.Message
    }


type alias Model =
    { shared : Shared.Model
    , returnUrl : String
    , id : GameLogId
    , game : Archive.Game
    , messages : List Chat.Message
    , chatHistoryOpen : Bool
    , battlefield : BattlefieldSnapshot.Snapshot
    , frames : List TurnPlayback.Frame
    , resolution : Maybe Turn.Resolution
    , orders : List RecordedOrder
    , showOrders : Bool
    , timeline : Timeline
    , inspection : Maybe Inspection
    , inspectionHelp : Maybe InspectionHelp.Help
    , navigation : BattlefieldNavigation.Model
    , viewport : Maybe BattlefieldViewport
    , frame : AnimationFrame.Frame
    , skipUnitLossDialogs : Bool
    , automaticallyCloseCombatTheater : Bool
    , position : Position
    , request : TurnRequest
    , playbackIntent : PlaybackIntent
    }


{-| Replay has no planning, submitting, or opponent-waiting state.
-}
type Timeline
    = Ready
    | Playing PlaybackState


type alias PlaybackState =
    { animation : TurnPlayback.Playback
    , paused : Bool
    , camera : Maybe PlaybackPresentation.PlaybackCamera
    }


type TurnRequest
    = Idle
    | Loading Position
    | Failed Position String


type PlaybackIntent
    = SingleTurnPlayback
    | ContinuousPlayback


type Msg
    = BattlefieldMsg Battlefield.Msg
    | ChatHistoryClicked
    | ChatHistoryClosed
    | ChatHistoryOpened
    | ChatScrollCompleted (Result Browser.Dom.Error ())
    | NavigationMsg BattlefieldNavigation.Msg
    | PlaybackMsg PlaybackPresentation.Msg
    | UnitDeathMsg UnitDeath.Msg
    | CombatTheaterMsg CombatTheater.Msg
    | BattlefieldSizeReceived (Result Browser.Dom.Error Browser.Dom.Element)
    | InspectorSizeReceived Browser.Dom.Element (Result Browser.Dom.Error Browser.Dom.Element)
    | ControlsSizeReceived { battlefield : Browser.Dom.Element, inspector : Browser.Dom.Element } (Result Browser.Dom.Error Browser.Dom.Element)
    | WindowResized ScreenSize
    | CameraReturnFinished
    | AnimationTimerElapsed
    | CargoUnitClicked UnitId
    | EscapePressed
    | InspectorCloseClicked
    | InspectionHelpClicked InspectionHelp.Help
    | InspectionHelpDismissed
    | InspectionHelpFocusReturned (Result Browser.Dom.Error ())
    | PanLeftKeyPressed
    | PanRightKeyPressed
    | PanUpKeyPressed
    | PanDownKeyPressed
    | ZoomInKeyPressed
    | ZoomOutKeyPressed
    | PlayClicked
    | PauseClicked
    | ShowOrdersChanged Bool
    | PreviousClicked
    | NextClicked
    | TurnSelected Int
    | PlayerSelected PlayerNumber
    | FogOfWarChanged Bool
    | RetryClicked
    | TurnResponseReceived Position (ApiRequest.Response RecordedTurn)



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


load : GameLogId -> Graphql.Http.Request Flags
load id =
    SS.succeed Flags
        |> SS.with (Api.Query.loggedGame { id = GameLogId.toString id } Archive.selection)
        |> SS.with (turnSelection id { turn = 0, player = Player1, fogOfWar = True })
        |> SS.with (Api.Query.loggedGame { id = GameLogId.toString id } (LoggedGameApi.chat Chat.selection))
        |> ApiRequest.queryRequest


init :
    { returnUrl : String }
    -> Shared.Model
    -> GameLogId
    -> Flags
    -> ( Model, Eff Msg )
init config shared id flags =
    let
        ( skipLossDialogs, lossError ) =
            PlaybackPresentation.loadPreference PlaybackPresentation.SkipLossDialogs shared.localStorage

        ( automaticallyClose, combatError ) =
            PlaybackPresentation.loadPreference PlaybackPresentation.AutomaticallyCloseCombat shared.localStorage

        model : Model
        model =
            { returnUrl = config.returnUrl
            , shared =
                shared
                    |> Shared.maybeAddError lossError
                    |> Shared.maybeAddError combatError
            , id = id
            , game = flags.game
            , messages = flags.messages
            , chatHistoryOpen = False
            , battlefield = flags.turn.battlefield
            , frames = flags.turn.frames
            , resolution = flags.turn.resolution
            , orders = flags.turn.orders
            , showOrders = False
            , timeline = Ready
            , inspection = Nothing
            , inspectionHelp = Nothing
            , navigation = BattlefieldNavigation.init
            , viewport = Nothing
            , frame = AnimationFrame.first
            , skipUnitLossDialogs = skipLossDialogs
            , automaticallyCloseCombatTheater = automaticallyClose
            , position = { turn = 0, player = Player1, fogOfWar = True }
            , request = Idle
            , playbackIntent = SingleTurnPlayback
            }
    in
    ( model
    , E.batch
        [ measureWorkspace
        , E.readScreenSize WindowResized
        , E.toJs (ToJs.PreloadImages (Assets.imagePaths model.battlefield.map.theme))
        ]
    )



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setPlaybackPaused : Bool -> PlaybackState -> PlaybackState
setPlaybackPaused paused model =
    { model | paused = paused }


setPlaybackCamera : Maybe PlaybackPresentation.PlaybackCamera -> PlaybackState -> PlaybackState
setPlaybackCamera camera model =
    { model | camera = camera }


setPlaybackAnimation : TurnPlayback.Playback -> PlaybackState -> PlaybackState
setPlaybackAnimation animation model =
    { model | animation = animation }


setTimeline : Timeline -> Model -> Model
setTimeline timeline model =
    { model | timeline = timeline }


setViewport : Maybe BattlefieldViewport -> Model -> Model
setViewport viewport model =
    { model | viewport = viewport }


setNavigation : BattlefieldNavigation.Model -> Model -> Model
setNavigation navigation model =
    { model | navigation = navigation }


mapNavigation : (BattlefieldNavigation.Model -> BattlefieldNavigation.Model) -> Model -> Model
mapNavigation change model =
    model
        |> setNavigation (change model.navigation)


setRequest : TurnRequest -> Model -> Model
setRequest request model =
    { model | request = request }


setBattlefield : BattlefieldSnapshot.Snapshot -> Model -> Model
setBattlefield battlefield model =
    { model | battlefield = battlefield }


setInspection : Maybe Inspection -> Model -> Model
setInspection inspection model =
    { model | inspection = inspection }


setPlaybackIntent : PlaybackIntent -> Model -> Model
setPlaybackIntent playbackIntent model =
    { model | playbackIntent = playbackIntent }


isLoading : Model -> Bool
isLoading model =
    case model.request of
        Loading _ ->
            True

        _ ->
            False


isPlaying : Model -> Bool
isPlaying model =
    playback model /= Nothing


isPaused : Model -> Bool
isPaused model =
    case model.timeline of
        Playing playing ->
            playing.paused

        Ready ->
            False


playback : Model -> Maybe TurnPlayback.Playback
playback model =
    case model.timeline of
        Playing playing ->
            Just playing.animation

        Ready ->
            Nothing


ambience : Model -> List Audio.AmbientScene
ambience model =
    PlaybackPresentation.ambience
        { map = model.battlefield.map
        , playback = playback model
        , paused = isPaused model
        }


movingUnits : Model -> List Audio.MovingUnit
movingUnits model =
    case model.timeline of
        Playing playing ->
            PlaybackPresentation.movingUnits
                { playback = Just playing.animation
                , paused = playing.paused || (model.viewport == Nothing)
                , skipLossDialogs = model.skipUnitLossDialogs
                }

        Ready ->
            []


firingInfantry : Model -> List Audio.FiringInfantry
firingInfantry model =
    case model.timeline of
        Playing playing ->
            PlaybackPresentation.firingInfantry
                { playback = Just playing.animation
                , paused = playing.paused
                }

        Ready ->
            []


pause : Model -> Model
pause model =
    case model.timeline of
        Playing playing ->
            model
                |> setTimeline
                    (Playing
                        (playing
                            |> setPlaybackPaused True
                        )
                    )

        Ready ->
            model


rememberPlaybackPreference : PlaybackPresentation.Preference -> Bool -> Eff msg
rememberPlaybackPreference preference enabled =
    PlaybackPresentation.encodePreference preference enabled
        |> E.setLocalStorage


startPlayback : Model -> ( Model, Eff Msg )
startPlayback model =
    case model.timeline of
        Playing playing ->
            (model
                |> setTimeline
                    (Playing
                        (playing
                            |> setPlaybackPaused False
                        )
                    )
            )
                |> updateCamera 0
                |> E.withOut

        Ready ->
            startTurnPlayback model


startTurnPlayback : Model -> ( Model, Eff Msg )
startTurnPlayback model =
    case ( model.frames, TurnPlayback.start model.frames ) of
        ( first :: _, Just animation ) ->
            let
                ( started, dialogEffect ) =
                    (model
                        |> setTimeline (Playing { animation = animation, paused = False, camera = Nothing })
                        |> setViewport Nothing
                    )
                        |> applyFrame first
                        |> updateLossDialog (activeDialogHtmlId model)
            in
            ( started, E.batch [ measureWorkspace, dialogEffect ] )

        _ ->
            let
                stopped : Model
                stopped =
                    if model.position.turn == 0 then
                        model

                    else
                        model
                            |> setPlaybackIntent SingleTurnPlayback
                            |> setShared
                                (Shared.addError
                                    (Error.TurnPlaybackInvariantViolated
                                        (TurnPlayback.TooFewFrames
                                            { resolvedTurn = model.position.turn
                                            , frameCount = List.length model.frames
                                            }
                                        )
                                    )
                                    model.shared
                                )
            in
            if isPlaying model then
                finishPlayback stopped

            else
                loadNextTurn stopped


finishPlayback : Model -> ( Model, Eff Msg )
finishPlayback model =
    (model
        |> setTimeline Ready
        |> mapNavigation BattlefieldNavigation.startReturn
    )
        |> loadNextTurn
        |> E.and (E.after PlaybackPresentation.cameraPanDurationMs CameraReturnFinished)


loadNextTurn : Model -> ( Model, Eff Msg )
loadNextTurn model =
    case ( model.playbackIntent, model.request ) of
        ( ContinuousPlayback, Idle ) ->
            loadTurn
                { turn = model.position.turn + 1
                , player = model.position.player
                , fogOfWar = model.position.fogOfWar
                }
                model

        _ ->
            model
                |> E.withOut


turnSelection : GameLogId -> Position -> SS.SelectionSet RecordedTurn RootQuery
turnSelection id position =
    Api.Query.loggedTurn
        { id = GameLogId.toString id
        , turnNumber = position.turn
        , playerNumber = position.player
        , fogOfWar = position.fogOfWar
        }
        recordedTurnSelection


recordedTurnSelection : SS.SelectionSet RecordedTurn Api.Object.GameSnapshot
recordedTurnSelection =
    SS.succeed RecordedTurn
        |> SS.with BattlefieldSnapshot.selection
        |> SS.with (TurnPlayback.selection Unit.selection Coordinate.selection)
        |> SS.with Turn.archivedResolutionSelection
        |> SS.with (SnapshotApi.replayOrders RecordedOrder.selection)


loadTurn : Position -> Model -> ( Model, Eff Msg )
loadTurn position model =
    let
        unavailable : Bool
        unavailable =
            isLoading model || (position.turn < 0) || (position.turn > model.game.turnCount)
    in
    if unavailable then
        model
            |> E.withOut

    else
        ( pause
            (model
                |> setRequest (Loading position)
            )
        , E.request
            (TurnResponseReceived position)
            (turnSelection model.id position
                |> ApiRequest.queryRequest
            )
        )


getShared : Model -> Shared.Model
getShared model =
    model.shared


measureWorkspace : Eff Msg
measureWorkspace =
    E.measure Battlefield.htmlId BattlefieldSizeReceived


setShared : Shared.Model -> Model -> Model
setShared shared model =
    { model | shared = shared }


applyFrame : TurnPlayback.Frame -> Model -> Model
applyFrame frame model =
    let
        battlefield : BattlefieldSnapshot.Snapshot
        battlefield =
            model.battlefield
    in
    model
        |> setBattlefield
            { battlefield
                | units = frame.units
                , depots = frame.depots
                , supplyCrates = frame.supplyCrates
                , visibleTiles = frame.visibleTiles
            }


navigate : (BattlefieldNavigation.Model -> BattlefieldNavigation.Model) -> Model -> Model
navigate change model =
    case model.timeline of
        Playing playing ->
            if playing.paused then
                let
                    camera : Camera.Camera
                    camera =
                        playing.camera
                            |> Maybe.map .camera
                            |> Maybe.withDefault (BattlefieldNavigation.camera model.navigation)

                    changeFromCamera : BattlefieldNavigation.Model -> BattlefieldNavigation.Model
                    changeFromCamera navigation =
                        navigation
                            |> BattlefieldNavigation.setOffset
                                camera.offset
                            |> BattlefieldNavigation.setZoom
                                camera.zoom
                            |> change
                            |> BattlefieldNavigation.finishReturn
                in
                model
                    |> mapNavigation changeFromCamera
                    |> setTimeline
                        (Playing
                            (playing
                                |> setPlaybackCamera Nothing
                            )
                        )

            else
                model
                    |> mapNavigation (change >> BattlefieldNavigation.finishReturn)
                    |> updateCamera 0

        Ready ->
            model
                |> mapNavigation (change >> BattlefieldNavigation.finishReturn)


selectUnit : UnitId -> Model -> Model
selectUnit id model =
    case ListUtil.find (\unit -> unit.id == id) model.battlefield.units of
        Just _ ->
            if model.inspection == Just (UnitInspection id) then
                model
                    |> setInspection Nothing

            else
                model
                    |> setInspection (Just (UnitInspection id))

        Nothing ->
            model


inspectTile : Coordinate -> Model -> Model
inspectTile position model =
    model
        |> setInspection (Just (TileInspection position))


withInspectionMeasurement : Maybe Inspection -> Model -> ( Model, Eff Msg )
withInspectionMeasurement previousInspection next =
    if (previousInspection == Nothing) /= (next.inspection == Nothing) then
        ( next
            |> setViewport Nothing
        , measureWorkspace
        )

    else
        next
            |> E.withOut


inspectClick : { detail : Int } -> (Model -> Model) -> Model -> Model
inspectClick click select model =
    if (click.detail /= 0) && BattlefieldNavigation.suppressesClick model.navigation then
        model

    else
        select model


handleBattlefieldMsg : Battlefield.Msg -> Model -> Model
handleBattlefieldMsg msg model =
    case msg of
        Battlefield.PanLeftClicked ->
            navigate BattlefieldNavigation.panLeft model

        Battlefield.PanRightClicked ->
            navigate BattlefieldNavigation.panRight model

        Battlefield.PanUpClicked ->
            navigate BattlefieldNavigation.panUp model

        Battlefield.PanDownClicked ->
            navigate BattlefieldNavigation.panDown model

        Battlefield.ZoomInClicked ->
            navigate BattlefieldNavigation.zoomIn model

        Battlefield.ZoomOutClicked ->
            navigate BattlefieldNavigation.zoomOut model

        Battlefield.ResetViewClicked ->
            navigate BattlefieldNavigation.resetViewport model

        Battlefield.HomePressed ->
            navigate BattlefieldNavigation.resetViewport model

        Battlefield.TouchInputReceived input ->
            navigate (BattlefieldNavigation.touch input) model

        Battlefield.PointerPressed point ->
            navigate (BattlefieldNavigation.press point) model

        Battlefield.WheelScrolled anchor delta ->
            navigate (BattlefieldNavigation.scroll anchor delta) model

        Battlefield.ClickedUnit id click ->
            inspectClick click (selectUnit id) model

        Battlefield.PressedEnterOnUnit id ->
            selectUnit id model

        Battlefield.PressedSpaceOnUnit id ->
            selectUnit id model

        Battlefield.ClickedDepot position click ->
            inspectClick click (inspectTile position) model

        Battlefield.ClickedDepotStock position click ->
            inspectClick click (inspectTile position) model

        Battlefield.ClickedTile position click ->
            inspectClick click (inspectTile position) model

        Battlefield.PressedEnterOnDepot position ->
            inspectTile position model

        Battlefield.PressedSpaceOnDepot position ->
            inspectTile position model

        Battlefield.PressedEnterOnDepotStock position ->
            inspectTile position model

        Battlefield.PressedSpaceOnDepotStock position ->
            inspectTile position model

        Battlefield.PressedEnterOnTile position ->
            inspectTile position model

        Battlefield.PressedSpaceOnTile position ->
            inspectTile position model

        Battlefield.MouseOverUnit _ ->
            model

        Battlefield.MouseOverDepot _ ->
            model

        Battlefield.MouseOverTile _ ->
            model

        Battlefield.FocusedBoardUnit _ ->
            model

        Battlefield.FocusedBoardTile _ ->
            model

        Battlefield.TargetPreviewLeft ->
            model

        Battlefield.RotationChoicesMsg _ ->
            model


continueCombat : Model -> ( Model, Eff Msg )
continueCombat model =
    case model.timeline of
        Playing playing ->
            case TurnPlayback.continueCombat playing.animation of
                Just next ->
                    (model
                        |> setTimeline
                            (Playing
                                (playing
                                    |> setPlaybackAnimation next.animation
                                )
                            )
                    )
                        |> applyFrame next.frame
                        |> updateCamera 0
                        |> updateLossDialog (activeDialogHtmlId model)

                Nothing ->
                    model
                        |> E.withOut

        Ready ->
            model
                |> E.withOut


setCombatMapView : TurnPlayback.MapView -> Model -> Model
setCombatMapView mapView model =
    case model.timeline of
        Playing playing ->
            model
                |> setTimeline
                    (Playing
                        (playing
                            |> setPlaybackAnimation (TurnPlayback.setMapView mapView playing.animation)
                        )
                    )

        Ready ->
            model


advancePlayback : Float -> Model -> ( Model, Eff Msg )
advancePlayback delta model =
    case model.timeline of
        Playing playing ->
            if playing.paused then
                model
                    |> E.withOut

            else
                let
                    advance : Float -> TurnPlayback.Playback -> ( Maybe TurnPlayback.Playback, TurnPlayback.Frame )
                    advance =
                        if model.skipUnitLossDialogs then
                            TurnPlayback.tick

                        else
                            TurnPlayback.tickUntilLoss

                    ( remaining, frame ) =
                        advance delta playing.animation

                    passengerCues : Eff Msg
                    passengerCues =
                        PlaybackPresentation.passengerAudioDuringTick
                            { before = playing.animation, after = remaining }
                            |> List.map E.audio
                            |> E.batch
                in
                (case remaining of
                    Nothing ->
                        model
                            |> applyFrame frame
                            |> finishPlayback

                    Just animation ->
                        let
                            updated : Model
                            updated =
                                (model
                                    |> setTimeline
                                        (Playing
                                            (playing
                                                |> setPlaybackAnimation animation
                                            )
                                        )
                                )
                                    |> applyFrame frame
                                    |> updateCamera delta
                        in
                        if PlaybackPresentation.readyToAutomaticallyClose model.automaticallyCloseCombatTheater animation then
                            continueCombat updated

                        else
                            updated
                                |> updateLossDialog (activeDialogHtmlId model)
                )
                    |> E.and passengerCues

        Ready ->
            model
                |> E.withOut


withPlaybackCues :
    Model
    -> ( Model, Eff Msg )
    -> ( Model, Eff Msg )
withPlaybackCues before ( next, effect ) =
    let
        cues : List (Eff Msg)
        cues =
            PlaybackPresentation.audioBetween
                { before = playback before
                , after = playback next
                }
                |> List.map E.audio
    in
    ( next, E.batch (effect :: cues) )


updateCamera : Float -> Model -> Model
updateCamera deltaMs model =
    case ( model.timeline, model.viewport ) of
        ( Playing playing, Just viewport ) ->
            if playing.paused then
                model

            else
                model
                    |> setTimeline
                        (Playing
                            (playing
                                |> setPlaybackCamera
                                    (Just
                                        (PlaybackPresentation.frameCamera
                                            { viewport = viewport.camera
                                            , map = model.battlefield.map
                                            , projection = Battlefield.projection
                                            , saved = BattlefieldNavigation.camera model.navigation
                                            , deltaMs = deltaMs
                                            }
                                            playing.animation
                                            playing.camera
                                        )
                                    )
                            )
                        )

        _ ->
            model


unitLoss : Model -> Maybe TurnPlayback.Loss
unitLoss model =
    PlaybackPresentation.loss model.skipUnitLossDialogs (playback model)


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


activeDialogHtmlId : Model -> Maybe String
activeDialogHtmlId model =
    dialog model |> Maybe.map Dialog.htmlId


updateLossDialog : Maybe String -> Model -> ( Model, Eff Msg )
updateLossDialog previousHtmlId model =
    case unitLoss model of
        Just loss ->
            let
                htmlId : String
                htmlId =
                    UnitDeath.dialogHtmlId loss
            in
            if previousHtmlId == Just htmlId then
                model
                    |> E.withOut

            else
                ( model
                    |> setShared (Shared.maybeAddError (PlaybackPresentation.lossError model.battlefield.players (Just loss)) model.shared)
                , E.toJs (ToJs.OpenDialog { htmlId = htmlId })
                )

        Nothing ->
            model
                |> E.withOut



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


update : Msg -> Model -> ( Model, Eff Msg )
update msg model =
    case msg of
        ChatHistoryClicked ->
            if activeDialogHtmlId model == Nothing then
                ( pause { model | chatHistoryOpen = True }
                , E.toJs (ToJs.OpenDialog { htmlId = replayChatDialogHtmlId })
                )

            else
                model
                    |> E.withOut

        ChatHistoryOpened ->
            if model.chatHistoryOpen then
                ( model, E.scrollToBottom { htmlId = ChatView.messagesHtmlId } ChatScrollCompleted )

            else
                model
                    |> E.withOut

        ChatScrollCompleted result ->
            case result of
                Err error ->
                    if model.chatHistoryOpen then
                        model
                            |> setShared (Shared.addError (Error.ElementScrollFailed error) model.shared)
                            |> E.withOut

                    else
                        model
                            |> E.withOut

                Ok () ->
                    model
                        |> E.withOut

        ChatHistoryClosed ->
            ( { model | chatHistoryOpen = False }
            , E.focus { htmlId = replayChatButtonHtmlId } InspectionHelpFocusReturned
            )

        BattlefieldMsg battlefieldMsg ->
            model
                |> handleBattlefieldMsg battlefieldMsg
                |> withInspectionMeasurement model.inspection

        NavigationMsg navigationMsg ->
            model
                |> navigate (BattlefieldNavigation.update BattlefieldNavigation.PanCamera navigationMsg)
                |> E.withOut

        CargoUnitClicked id ->
            (model
                |> setInspection Nothing
            )
                |> selectUnit id
                |> withInspectionMeasurement model.inspection

        InspectionHelpClicked help ->
            if dialog model /= Nothing then
                model
                    |> E.withOut

            else
                ( pause { model | inspectionHelp = Just help }
                , E.toJs (ToJs.OpenDialog { htmlId = InspectionHelp.dialogHtmlId })
                )

        InspectionHelpDismissed ->
            dismissInspectionHelp model

        InspectionHelpFocusReturned result ->
            case result of
                Ok () ->
                    model
                        |> E.withOut

                Err error ->
                    model
                        |> setShared (Shared.addError (Error.ElementFocusFailed error) model.shared)
                        |> E.withOut

        EscapePressed ->
            if model.inspectionHelp /= Nothing then
                dismissInspectionHelp model

            else
                (model
                    |> setInspection Nothing
                )
                    |> withInspectionMeasurement model.inspection

        InspectorCloseClicked ->
            (model
                |> setInspection Nothing
            )
                |> withInspectionMeasurement model.inspection

        PanLeftKeyPressed ->
            model
                |> navigate BattlefieldNavigation.panLeft
                |> E.withOut

        PanRightKeyPressed ->
            model
                |> navigate BattlefieldNavigation.panRight
                |> E.withOut

        PanUpKeyPressed ->
            model
                |> navigate BattlefieldNavigation.panUp
                |> E.withOut

        PanDownKeyPressed ->
            model
                |> navigate BattlefieldNavigation.panDown
                |> E.withOut

        ZoomInKeyPressed ->
            model
                |> navigate BattlefieldNavigation.zoomIn
                |> E.withOut

        ZoomOutKeyPressed ->
            model
                |> navigate BattlefieldNavigation.zoomOut
                |> E.withOut

        CameraReturnFinished ->
            (model
                |> mapNavigation BattlefieldNavigation.finishReturn
            )
                |> E.withOut

        WindowResized screenSize ->
            if model.shared.screenSize == screenSize then
                E.withOut model

            else
                ( model
                    |> setShared (Shared.setScreenSize screenSize model.shared)
                , measureWorkspace
                )

        BattlefieldSizeReceived result ->
            case result of
                Ok battlefield ->
                    ( model, E.measure BattlefieldWorkspace.inspectorHtmlId (InspectorSizeReceived battlefield) )

                Err error ->
                    (model
                        |> setShared (Shared.addError (Error.BattlefieldMeasurementFailed error) model.shared)
                    )
                        |> E.withOut

        InspectorSizeReceived battlefield result ->
            case result of
                Ok inspector ->
                    ( model
                    , E.measure BattlefieldWorkspace.controlsHtmlId
                        (ControlsSizeReceived { battlefield = battlefield, inspector = inspector })
                    )

                Err error ->
                    (model
                        |> setShared (Shared.addError (Error.BattlefieldMeasurementFailed error) model.shared)
                    )
                        |> E.withOut

        ControlsSizeReceived measured result ->
            case result of
                Ok measuredControls ->
                    (model
                        |> setViewport
                            (Just
                                (BattlefieldWorkspace.desktopViewport
                                    { battlefield = measured.battlefield
                                    , inspector = measured.inspector
                                    , controls = measuredControls
                                    }
                                )
                            )
                    )
                        |> updateCamera 0
                        |> E.withOut

                Err error ->
                    (model
                        |> setShared
                            (Shared.addError (Error.BattlefieldMeasurementFailed error) model.shared)
                    )
                        |> E.withOut

        AnimationTimerElapsed ->
            let
                collisionHeld : Bool
                collisionHeld =
                    playback model
                        |> Maybe.map TurnPlayback.collisionInProgress
                        |> Maybe.withDefault False
            in
            if
                List.any
                    (\unit -> Unit.onMap unit && Unit.isDying unit)
                    model.battlefield.units
                    || ((playback model |> Maybe.andThen TurnPlayback.activeEncounter) /= Nothing)
                    || collisionHeld
            then
                model
                    |> E.withOut

            else
                { model | frame = AnimationFrame.next model.frame }
                    |> E.withOut

        PlaybackMsg playbackMsg ->
            case playbackMsg of
                PlaybackPresentation.FrameElapsed delta ->
                    advancePlayback delta model
                        |> withPlaybackCues model

                PlaybackPresentation.CombatEnterReleased ->
                    continueCombat model
                        |> withPlaybackCues model

                PlaybackPresentation.CombatSeeMapReleased ->
                    model
                        |> setCombatMapView TurnPlayback.CardVisible
                        |> E.withOut

        UnitDeathMsg lossMsg ->
            case lossMsg of
                UnitDeath.ContinueClicked id ->
                    case model.timeline of
                        Playing playing ->
                            (model
                                |> setTimeline
                                    (Playing
                                        (playing
                                            |> setPlaybackAnimation (TurnPlayback.acknowledgeLoss id playing.animation)
                                        )
                                    )
                            )
                                |> updateCamera 0
                                |> updateLossDialog (activeDialogHtmlId model)

                        Ready ->
                            model
                                |> E.withOut

                UnitDeath.SkipDialogsChanged skip ->
                    { model | skipUnitLossDialogs = skip }
                        |> updateLossDialog (activeDialogHtmlId model)
                        |> E.and
                            (rememberPlaybackPreference PlaybackPresentation.SkipLossDialogs skip)

        CombatTheaterMsg theaterMsg ->
            case theaterMsg of
                CombatTheater.AutomaticallyCloseChanged enabled ->
                    ( { model | automaticallyCloseCombatTheater = enabled }
                    , rememberPlaybackPreference
                        PlaybackPresentation.AutomaticallyCloseCombat
                        enabled
                    )

                CombatTheater.ContinueClicked ->
                    continueCombat model
                        |> withPlaybackCues model

                CombatTheater.SeeMapPressed ->
                    model
                        |> setCombatMapView TurnPlayback.SeeingMap
                        |> E.withOut

                CombatTheater.SeeMapReleased ->
                    model
                        |> setCombatMapView TurnPlayback.CardVisible
                        |> E.withOut

        PlayClicked ->
            if isLoading model then
                model
                    |> E.withOut

            else if model.position.turn == 0 then
                loadTurn
                    { turn = 1
                    , player = model.position.player
                    , fogOfWar = model.position.fogOfWar
                    }
                    (model
                        |> setPlaybackIntent ContinuousPlayback
                    )

            else
                startPlayback
                    (model
                        |> setPlaybackIntent ContinuousPlayback
                    )

        PauseClicked ->
            model
                |> pause
                |> E.withOut

        ShowOrdersChanged enabled ->
            { model | showOrders = enabled }
                |> E.withOut

        PreviousClicked ->
            loadTurn
                { turn = model.position.turn - 1
                , player = model.position.player
                , fogOfWar = model.position.fogOfWar
                }
                (model
                    |> setPlaybackIntent SingleTurnPlayback
                )

        NextClicked ->
            loadTurn
                { turn = model.position.turn + 1
                , player = model.position.player
                , fogOfWar = model.position.fogOfWar
                }
                (model
                    |> setPlaybackIntent SingleTurnPlayback
                )

        TurnSelected turn ->
            loadTurn
                { turn = turn
                , player = model.position.player
                , fogOfWar = model.position.fogOfWar
                }
                (model
                    |> setPlaybackIntent SingleTurnPlayback
                )

        PlayerSelected player ->
            loadTurn
                { turn = model.position.turn
                , player = player
                , fogOfWar = model.position.fogOfWar
                }
                model

        FogOfWarChanged enabled ->
            loadTurn
                { turn = model.position.turn
                , player = model.position.player
                , fogOfWar = enabled
                }
                model

        RetryClicked ->
            case model.request of
                Failed position _ ->
                    loadTurn position model

                _ ->
                    model
                        |> E.withOut

        TurnResponseReceived position result ->
            if model.request /= Loading position then
                model
                    |> E.withOut

            else
                case result of
                    Err error ->
                        model
                            |> setRequest (Failed position (ApiRequest.errorMessage error))
                            |> E.withOut

                    Ok recorded ->
                        { model
                            | frames = recorded.frames
                            , resolution = recorded.resolution
                            , orders = recorded.orders
                            , position = position
                            , inspectionHelp = Nothing
                        }
                            |> setBattlefield recorded.battlefield
                            |> mapNavigation BattlefieldNavigation.finishReturn
                            |> setRequest Idle
                            |> startTurnPlayback



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


selectedUnit : Model -> Maybe Unit
selectedUnit model =
    case model.inspection of
        Just (UnitInspection id) ->
            ListUtil.find (\unit -> unit.id == id) model.battlefield.units

        _ ->
            Nothing


inspectionPosition : Model -> Maybe Coordinate
inspectionPosition model =
    case model.inspection of
        Just (TileInspection position) ->
            Just position

        _ ->
            selectedUnit model
                |> Maybe.andThen (Unit.physicalPosition model.battlefield.units)


facingUnits : Model -> List UnitId
facingUnits model =
    if isPlaying model then
        model.resolution
            |> Maybe.map
                (.events
                    >> List.filter
                        (\event ->
                            List.member
                                event.kind
                                [ TurnEventKind.Ambush, TurnEventKind.StandGround ]
                        )
                    >> List.map .unitId
                )
            |> Maybe.withDefault []

    else
        []


battlefieldPresentation : Model -> Battlefield.Presentation
battlefieldPresentation model =
    let
        visibleOrders : List RecordedOrder
        visibleOrders =
            if model.showOrders then
                model.orders

            else
                []

        playing : Maybe Battlefield.PlaybackView
        playing =
            playback model |> Maybe.map playbackView

        playbackView : TurnPlayback.Playback -> Battlefield.PlaybackView
        playbackView animation =
            { animation = animation
            , loss = unitLoss model
            }
    in
    Battlefield.Reviewing { playback = playing, orders = visibleOrders }


battlefieldView : Model -> Html Msg
battlefieldView model =
    let
        heldCamera : Maybe PlaybackPresentation.PlaybackCamera
        heldCamera =
            case model.timeline of
                Playing playing ->
                    playing.camera

                Ready ->
                    Nothing

        presentation : Battlefield.Presentation
        presentation =
            battlefieldPresentation model

        args : Battlefield.Args
        args =
            { map = model.battlefield.map
            , units = model.battlefield.units
            , buildings = model.battlefield.depots
            , supplyCrates = model.battlefield.supplyCrates
            , visibleTiles = model.battlefield.visibleTiles
            , frame = model.frame
            , armyStyle = Nothing
            , selected = inspectionPosition model
            , selectedUnitId = selectedUnit model |> Maybe.map .id
            , facingUnits = facingUnits model
            , combatFacingStyle = Features.combatFacingStyle model.shared.features
            , presentation = presentation
            }

        viewportAttributes : List (H.Attribute Msg)
        viewportAttributes =
            Battlefield.viewportAttributes
                { dragging = BattlefieldNavigation.active model.navigation
                , interaction = Battlefield.interaction presentation
                , pageOrigin = Maybe.map .origin model.viewport
                }
                |> List.map (A.map BattlefieldMsg)
    in
    H.div
        viewportAttributes
        [ Battlefield.camera
            { camera =
                Maybe.withDefault
                    (BattlefieldNavigation.camera model.navigation)
                    (Maybe.map .camera heldCamera)
            , map = model.battlefield.map
            , reducedMotionCamera = Maybe.map .target heldCamera
            , transitioning =
                (heldCamera == Nothing) && BattlefieldNavigation.returning model.navigation
            }
            [ Battlefield.toSvg args
                |> H.fromUnstyled
            ]
            |> H.map BattlefieldMsg
        ]


view : Model -> List (Html Msg)
view model =
    BattlefieldWorkspace.toHtml
        { loss = unitLoss model /= Nothing
        , combat = (playback model |> Maybe.andThen TurnPlayback.activeEncounter) /= Nothing
        , dying = List.any (\unit -> Unit.onMap unit && Unit.isDying unit) model.battlefield.units
        , battlefield = battlefieldView model
        , orders = H.text ""
        , header = Nothing
        , controls = controls model
        , notification = Nothing
        , inspection = selectionView model
        , hasSelection = model.inspection /= Nothing
        , onCloseInspection = InspectorCloseClicked
        , combatOverlay =
            PlaybackPresentation.combatOverlay
                { calibrations = CombatTheaterCalibrations.catalog
                , automaticallyClose = model.automaticallyCloseCombatTheater
                , armyStyle = Nothing
                , players = model.battlefield.players
                , mobile = Shared.isMobileView model.shared
                }
                model.battlefield.map
                (playback model)
                |> H.map CombatTheaterMsg
        }


selectionView : Model -> Html Msg
selectionView model =
    let
        inspectedUnit : Maybe Unit
        inspectedUnit =
            case selectedUnit model of
                Just unit ->
                    Just unit

                Nothing ->
                    inspectionPosition model
                        |> Maybe.andThen (\position -> ListUtil.find (\unit -> Unit.mapPosition unit == Just position) model.battlefield.units)

        unitContent : Unit -> { unit : Unit, content : List (Html Msg) }
        unitContent unit =
            { unit = unit
            , content =
                [ UnitStatus.toHtml
                    Layout.Desktop
                    InspectionHelpClicked
                    (PlaybackPresentation.ownerName model.battlefield.players unit |> Maybe.withDefault "")
                    unit
                    Nothing
                , BattlefieldInspection.cargo
                    { units = model.battlefield.units
                    , onSelectPassenger = CargoUnitClicked >> Just
                    , onHelp = InspectionHelpClicked
                    }
                    unit
                ]
            }
    in
    BattlefieldInspection.toHtml
        Layout.Desktop
        { onHelp = InspectionHelpClicked
        , map = model.battlefield.map
        , buildings = model.battlefield.depots
        , supplyCrates = model.battlefield.supplyCrates
        , visibleTiles = model.battlefield.visibleTiles
        , position = inspectionPosition model
        , unit = Maybe.map unitContent inspectedUnit
        }


controls : Model -> Html Msg
controls model =
    let
        busy : Bool
        busy =
            isLoading model

        fogOfWar : Bool
        fogOfWar =
            case model.request of
                Loading position ->
                    position.fogOfWar

                _ ->
                    model.position.fogOfWar

        playing : Bool
        playing =
            isPlaying model && not (isPaused model)

        playButton : Button Msg
        playButton =
            if busy || (model.game.turnCount == 0) then
                Button.disabled "play"

            else if playing then
                Button.primary "pause" PauseClicked

            else
                Button.primary "play" PlayClicked

        previous : Button Msg
        previous =
            if busy || (model.position.turn == 0) then
                Button.disabled "previous"

            else
                Button.secondary "previous" PreviousClicked

        next : Button Msg
        next =
            if busy || (model.position.turn >= model.game.turnCount) then
                Button.disabled "next"

            else
                Button.secondary "next" NextClicked

        turnOption : Int -> { value : Int, label : String }
        turnOption turn =
            { value = turn
            , label =
                if turn == 0 then
                    "starting board"

                else
                    "turn " ++ String.fromInt turn
            }

        turnSelector : Html Msg
        turnSelector =
            H.div
                [ A.css
                    [ S.w40
                    , S.maxWFull
                    ]
                ]
                [ Select.new
                    { selected = model.position.turn
                    , options = List.map turnOption (List.range 0 model.game.turnCount)
                    , onChange = TurnSelected
                    }
                    |> Select.accessibleLabel "turn"
                    |> Select.disabled busy
                    |> Select.toHtml
                ]

        playerOption : PlayerNumber -> { value : PlayerNumber, label : String }
        playerOption playerNumber =
            let
                name : String
                name =
                    model.game.players
                        |> ListUtil.find (\player -> player.playerNumber == playerNumber)
                        |> Maybe.map .name
                        |> Maybe.withDefault (PlayerNumber.label playerNumber)

                color : String
                color =
                    case playerNumber of
                        Player1 ->
                            "red"

                        Player2 ->
                            "blue"
            in
            { value = playerNumber
            , label = name ++ " (" ++ color ++ ")"
            }

        playerSelector : Html Msg
        playerSelector =
            H.div
                [ A.css
                    [ S.wFitContent
                    , S.maxWFull
                    ]
                ]
                [ Select.new
                    { selected = model.position.player
                    , options = List.map playerOption PlayerNumberEnum.list
                    , onChange = PlayerSelected
                    }
                    |> Select.accessibleLabel "view"
                    |> Select.disabled busy
                    |> Select.toHtml
                ]
    in
    TurnControls.replayPanel
        [ H.div
            [ A.css
                [ S.col
                , S.minW0
                , S.maxWFull
                ]
            ]
            [ controlsHeader
                { gameName = model.game.name
                , returnUrl = model.returnUrl
                , zoomPercent = round (model.navigation.zoom * 100)
                }
            , H.div
                [ A.css
                    [ S.row
                    , S.flexWrap
                    , S.itemsCenter
                    , S.g1
                    , S.mt2
                    ]
                ]
                [ H.div
                    [ Aria.role Aria.Group
                    , Aria.label "playback"
                    , A.css
                        [ S.row
                        , S.flexWrap
                        , S.g1
                        ]
                    ]
                    [ Button.toHtml previous
                    , Button.toHtml playButton
                    , Button.toHtml next
                    ]
                , H.div
                    [ A.css
                        [ S.row
                        , S.flexWrap
                        , S.g1
                        , S.maxWFull
                        ]
                    ]
                    [ turnSelector
                    , playerSelector
                    ]
                , H.div
                    [ A.css
                        [ S.row
                        , S.flexWrap
                        , S.g2
                        , S.compactViewport [ S.minH11 ]
                        ]
                    ]
                    [ Checkbox.new
                        { label = "fog of war"
                        , checked = fogOfWar
                        , onCheck = FogOfWarChanged
                        }
                        |> Checkbox.disabled busy
                        |> Checkbox.toHtml [ H.text "fog of war" ]
                    , Checkbox.new
                        { label = "show orders"
                        , checked = model.showOrders
                        , onCheck = ShowOrdersChanged
                        }
                        |> Checkbox.toHtml [ H.text "show orders" ]
                    ]
                ]
            , requestFeedback model.request
            ]
        ]


controlsHeader :
    { gameName : String, returnUrl : String, zoomPercent : Int }
    -> Html Msg
controlsHeader header =
    H.div
        [ A.css
            [ S.row
            , S.flexWrap
            , S.itemsCenter
            , S.justifySpaceBetween
            , S.g2
            ]
        ]
        [ H.h1
            [ A.css
                [ S.wrapAnywhere
                , S.textGray4
                ]
            ]
            [ H.text header.gameName ]
        , H.div
            [ A.css
                [ S.maxWFull
                , S.compactViewport [ S.w36 ]
                ]
            ]
            [ Battlefield.navigationControls header.zoomPercent
                |> H.map BattlefieldMsg
            ]
        , H.div
            [ A.css
                [ S.row
                , S.flexWrap
                , S.itemsCenter
                , S.g2
                ]
            ]
            [ Button.secondary "message history" ChatHistoryClicked
                |> Button.withHtmlId replayChatButtonHtmlId
                |> Button.small
                |> Button.toHtml
            , H.a
                [ A.href header.returnUrl
                , A.css [ S.link ]
                ]
                [ H.text "back to recordings" ]
            ]
        ]


requestFeedback : TurnRequest -> Html Msg
requestFeedback request =
    case request of
        Failed _ message ->
            H.div
                [ A.css
                    [ S.row
                    , S.flexWrap
                    , S.itemsCenter
                    , S.wrapAnywhere
                    , S.g2
                    , S.mt2
                    ]
                ]
                [ H.p
                    [ Aria.role Aria.Status ]
                    [ H.text message ]
                , Button.secondary "retry" RetryClicked
                    |> Button.toHtml
                ]

        _ ->
            H.text ""


dialog : Model -> Maybe (Dialog Msg)
dialog model =
    if model.chatHistoryOpen then
        Just
            (Dialog.make replayChatDialogHtmlId
                "message history"
                ChatHistoryClosed
                [ ChatView.history { onScroll = Nothing } model.messages ]
                |> Dialog.reference
                |> Dialog.onOpened ChatHistoryOpened
                |> Dialog.withCloseButton
            )

    else
        battlefieldDialog model


replayChatDialogHtmlId : String
replayChatDialogHtmlId =
    "replay-chat-history"


replayChatButtonHtmlId : String
replayChatButtonHtmlId =
    "replay-chat-button"


battlefieldDialog : Model -> Maybe (Dialog Msg)
battlefieldDialog model =
    case model.inspectionHelp of
        Just help ->
            Just
                (InspectionHelp.dialog
                    { mobile = Shared.isMobileView model.shared
                    , stats = model.battlefield.unitStats
                    , onClose = InspectionHelpDismissed
                    }
                    help
                )

        Nothing ->
            PlaybackPresentation.lossDialog
                { skipDialogs = model.skipUnitLossDialogs
                , players = model.battlefield.players
                , ownPlayer = model.position.player
                }
                (playback model)
                |> Maybe.map (Dialog.map UnitDeathMsg)



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


subscriptions : Model -> Sub Msg
subscriptions model =
    Sub.batch
        [ ScreenSize.subscription WindowResized
        , Time.every AnimationFrame.intervalMs (\_ -> AnimationTimerElapsed)
        , PlaybackPresentation.subscriptions
            (model.viewport /= Nothing)
            (playback model)
            |> Sub.map PlaybackMsg
        , BattlefieldNavigation.subscriptions model.navigation
            |> Sub.map NavigationMsg
        ]


keyCommands : Model -> KeyCmd.KeyCmd Msg
keyCommands model =
    let
        blocked : Bool
        blocked =
            (dialog model /= Nothing)
                || ((playback model
                        |> Maybe.andThen TurnPlayback.activeEncounter
                    )
                        /= Nothing
                   )
    in
    if blocked then
        KeyCmd.none

    else
        KeyCmd.batch
            [ KeyCmd.escape EscapePressed
            , KeyCmd.plus ZoomInKeyPressed
            , KeyCmd.minus ZoomOutKeyPressed
            , KeyCmd.leftGamerKeys PanLeftKeyPressed
            , KeyCmd.rightGamerKeys PanRightKeyPressed
            , KeyCmd.upGamerKeys PanUpKeyPressed
            , KeyCmd.downGamerKeys PanDownKeyPressed
            ]
