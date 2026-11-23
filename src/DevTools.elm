module DevTools exposing (main)

import ApiRequest
    exposing
        ( Response
        )
import Audio
import Browser
import Browser.Navigation as Navigation
import DevPanel
import DevTools.Flags as Flags
import DevTools.Page.BackdropReview as BackdropReview
import DevTools.Page.CombatChart as CombatChart
import DevTools.Page.LoggedGames as LoggedGames
import DevTools.Page.MapEditor as MapEditor
import DevTools.Route as Route
    exposing
        ( Route
        )
import Effect as E
    exposing
        ( Eff
        )
import Game.Assets as Assets
import Game.LogId exposing (GameLogId)
import Game.Replay as GameReplay
import Html.Styled as H
    exposing
        ( Html
        )
import Html.Styled.Attributes as A
import Json.Decode as Decode
import KeyCmd
import Ports.Js.From as FromJs
import Ports.Js.To as ToJs
import Random
import Shared
import Style as S
import Subscriptions
import Time
import Url
    exposing
        ( Url
        )
import View.AppControls as AppControls
import View.AppInitError as AppInitError
import View.AppShell as AppShell
import View.Aria as Aria
import View.AudioMute as AudioMute
import View.Card as Card
import View.Dialog as Dialog exposing (Dialog)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type Page
    = AppInitError Navigation.Key Decode.Error
    | Home Shared.Model
    | LoadingCombatChart Shared.Model CombatChartLoadId
    | CombatChartLoadFailed Shared.Model String
    | CombatChart CombatChart.Model
    | LoadingBackdropReview Shared.Model BackdropReviewLoadId
    | BackdropReviewLoadFailed Shared.Model String
    | BackdropReview BackdropReview.Model
    | LoadingMapEditor Shared.Model
    | MapEditorLoadFailed Shared.Model String
    | MapEditor MapEditor.Model
    | LoadingLoggedGames Shared.Model Int
    | LoggedGamesLoadFailed Shared.Model Int String
    | LoggedGames LoggedGames.Model
    | LoadingReplay Shared.Model GameLogId Int
    | ReplayLoadFailed Shared.Model GameLogId Int String
    | Replay GameLogId GameReplay.Model
    | NotFound Shared.Model


type CombatChartLoadId
    = CombatChartLoadId Int


type BackdropReviewLoadId
    = BackdropReviewLoadId Int


type Msg
    = LinkClicked Browser.UrlRequest
    | RouteReceived (Maybe Route)
    | CombatChartResponseReceived CombatChartLoadId (Response CombatChart.Flags)
    | CombatChartMsg CombatChart.Msg
    | BackdropReviewResponseReceived BackdropReviewLoadId (Response BackdropReview.Flags)
    | MapEditorResponseReceived (ApiRequest.Response MapEditor.Flags)
    | MapEditorMsg MapEditor.Msg
    | BackdropReviewMsg BackdropReview.Msg
    | LoggedGamesResponseReceived Int (Response LoggedGames.Flags)
    | ReplayResponseReceived GameLogId (Response GameReplay.Flags)
    | ReplayMsg GameLogId GameReplay.Msg
    | GotSharedMsg Shared.Msg



----------------------------------------------------------------
-- MAIN --
----------------------------------------------------------------


main : Program Decode.Value Page Msg
main =
    Browser.application
        { init =
            \value url key ->
                init value url key
                    |> Tuple.mapSecond (E.toCmd key)
        , update =
            \msg page ->
                update msg page
                    |> E.andThen (withPlaybackAudio page)
                    |> Tuple.mapSecond (E.toCmd (getKey page))
        , view = view
        , subscriptions = subscriptions
        , onUrlRequest = LinkClicked
        , onUrlChange = RouteReceived << Route.fromUrl
        }



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Decode.Value -> Url -> Navigation.Key -> ( Page, Eff Msg )
init value url key =
    case Decode.decodeValue Flags.decoder value of
        Ok flags ->
            let
                shared : Shared.Model
                shared =
                    Shared.init
                        flags.now
                        flags.timeZone
                        flags.seed
                        flags.sessionId
                        flags.operatingSystem
                        flags.screenSize
                        flags.localStorage
                        url
                        key
            in
            handleRoute shared (Route.fromUrl url)
                |> E.and (E.audio (Audio.SetMute shared.audioMute))
                |> E.and (E.audio (Audio.SetVolumes shared.audioVolumes))

        Err error ->
            ( AppInitError key error, E.none )



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


getKey : Page -> Navigation.Key
getKey page =
    case page of
        AppInitError key _ ->
            key

        Home shared ->
            shared.key

        LoadingCombatChart shared _ ->
            shared.key

        CombatChartLoadFailed shared _ ->
            shared.key

        CombatChart model ->
            model.shared.key

        LoadingBackdropReview shared _ ->
            shared.key

        BackdropReviewLoadFailed shared _ ->
            shared.key

        BackdropReview model ->
            model.shared.key

        LoadingMapEditor shared ->
            shared.key

        MapEditorLoadFailed shared _ ->
            shared.key

        MapEditor model ->
            model.shared.key

        LoadingLoggedGames shared _ ->
            shared.key

        LoggedGamesLoadFailed shared _ _ ->
            shared.key

        LoggedGames model ->
            model.shared.key

        LoadingReplay shared _ _ ->
            shared.key

        ReplayLoadFailed shared _ _ _ ->
            shared.key

        Replay _ model ->
            GameReplay.getShared model |> .key

        NotFound shared ->
            shared.key


getShared : Page -> Maybe Shared.Model
getShared page =
    case page of
        AppInitError _ _ ->
            Nothing

        Home shared ->
            Just shared

        LoadingCombatChart shared _ ->
            Just shared

        CombatChartLoadFailed shared _ ->
            Just shared

        CombatChart model ->
            Just model.shared

        LoadingBackdropReview shared _ ->
            Just shared

        BackdropReviewLoadFailed shared _ ->
            Just shared

        BackdropReview model ->
            Just model.shared

        LoadingMapEditor shared ->
            Just shared

        MapEditorLoadFailed shared _ ->
            Just shared

        MapEditor model ->
            Just model.shared

        LoadingLoggedGames shared _ ->
            Just shared

        LoggedGamesLoadFailed shared _ _ ->
            Just shared

        LoggedGames model ->
            Just model.shared

        LoadingReplay shared _ _ ->
            Just shared

        ReplayLoadFailed shared _ _ _ ->
            Just shared

        Replay _ model ->
            Just (GameReplay.getShared model)

        NotFound shared ->
            Just shared


setShared : Shared.Model -> Page -> Page
setShared shared page =
    case page of
        AppInitError _ _ ->
            page

        Home _ ->
            Home shared

        LoadingCombatChart _ requestId ->
            LoadingCombatChart shared requestId

        CombatChartLoadFailed _ error ->
            CombatChartLoadFailed shared error

        CombatChart model ->
            CombatChart (CombatChart.setShared shared model)

        LoadingBackdropReview _ requestId ->
            LoadingBackdropReview shared requestId

        BackdropReviewLoadFailed _ error ->
            BackdropReviewLoadFailed shared error

        BackdropReview model ->
            BackdropReview (BackdropReview.setShared shared model)

        LoadingMapEditor _ ->
            LoadingMapEditor shared

        MapEditorLoadFailed _ error ->
            MapEditorLoadFailed shared error

        MapEditor model ->
            MapEditor (MapEditor.setShared shared model)

        LoadingLoggedGames _ offset ->
            LoadingLoggedGames shared offset

        LoggedGamesLoadFailed _ offset error ->
            LoggedGamesLoadFailed shared offset error

        LoggedGames model ->
            LoggedGames (LoggedGames.setShared shared model)

        LoadingReplay _ id offset ->
            LoadingReplay shared id offset

        ReplayLoadFailed _ id offset error ->
            ReplayLoadFailed shared id offset error

        Replay id model ->
            Replay id (GameReplay.setShared shared model)

        NotFound _ ->
            NotFound shared


mapShared : (Shared.Model -> Shared.Model) -> Page -> Page
mapShared transform page =
    case getShared page of
        Just shared ->
            setShared (transform shared) page

        Nothing ->
            page


loadBackdropReview : Shared.Model -> ( Page, Eff Msg )
loadBackdropReview shared =
    let
        ( value, seed ) =
            Random.step (Random.int 0 2147483647) shared.seed

        requestId : BackdropReviewLoadId
        requestId =
            BackdropReviewLoadId value
    in
    ( LoadingBackdropReview (Shared.setSeed seed shared) requestId
    , E.request (BackdropReviewResponseReceived requestId) BackdropReview.load
    )



----------------------------------------------------------------
-- ROUTING --
----------------------------------------------------------------


handleRoute : Shared.Model -> Maybe Route -> ( Page, Eff Msg )
handleRoute shared route =
    case route of
        Just Route.Home ->
            ( Home shared, E.none )

        Just (Route.LoggedGames { recordingOffset }) ->
            ( LoadingLoggedGames shared recordingOffset
            , E.request (LoggedGamesResponseReceived recordingOffset)
                (LoggedGames.load recordingOffset)
            )

        Just (Route.Replay id { recordingOffset }) ->
            ( LoadingReplay shared id recordingOffset
            , E.request (ReplayResponseReceived id) (GameReplay.load id)
            )

        Just Route.CombatChart ->
            let
                ( value, seed ) =
                    Random.step (Random.int 0 2147483647) shared.seed

                requestId : CombatChartLoadId
                requestId =
                    CombatChartLoadId value
            in
            ( LoadingCombatChart (Shared.setSeed seed shared) requestId
            , E.request (CombatChartResponseReceived requestId) CombatChart.load
            )

        Just Route.BackdropReview ->
            loadBackdropReview shared

        Just Route.MapEditor ->
            ( LoadingMapEditor shared
            , MapEditor.load
                |> E.request MapEditorResponseReceived
            )

        Nothing ->
            ( NotFound shared, E.none )



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


withPlaybackAudio : Page -> Page -> ( Page, Eff Msg )
withPlaybackAudio before after =
    let
        moving : Page -> List Audio.MovingUnit
        moving page =
            case page of
                Replay _ model ->
                    GameReplay.movingUnits model

                _ ->
                    []

        ambient : Page -> List Audio.AmbientScene
        ambient page =
            case page of
                Replay _ model ->
                    GameReplay.ambience model

                _ ->
                    []

        firing : Page -> List Audio.FiringInfantry
        firing page =
            case page of
                Replay _ model ->
                    GameReplay.firingInfantry model

                _ ->
                    []
    in
    ( after
    , E.batch
        [ E.audio (Audio.syncMovement { before = moving before, after = moving after })
        , E.audio (Audio.syncAmbience { before = ambient before, after = ambient after })
        , E.audio (Audio.syncInfantryFire { before = firing before, after = firing after })
        ]
    )


update : Msg -> Page -> ( Page, Eff Msg )
update msg page =
    case msg of
        CombatChartResponseReceived requestId result ->
            case page of
                LoadingCombatChart shared currentId ->
                    if requestId /= currentId then
                        page
                            |> E.withOut

                    else
                        case result of
                            Ok flags ->
                                ( CombatChart (CombatChart.init shared flags)
                                , E.toJs (ToJs.PreloadImages Assets.combatImagePaths)
                                )

                            Err error ->
                                CombatChartLoadFailed shared (ApiRequest.errorMessage error)
                                    |> E.withOut

                _ ->
                    page
                        |> E.withOut

        CombatChartMsg chartMsg ->
            case page of
                CombatChart model ->
                    CombatChart.update chartMsg model
                        |> Tuple.mapFirst CombatChart
                        |> Tuple.mapSecond (E.map CombatChartMsg)

                _ ->
                    page
                        |> E.withOut

        BackdropReviewResponseReceived requestId result ->
            case page of
                LoadingBackdropReview shared currentId ->
                    if requestId /= currentId then
                        ( page, E.none )

                    else
                        case result of
                            Ok flags ->
                                BackdropReview.init shared flags
                                    |> Tuple.mapFirst BackdropReview
                                    |> Tuple.mapSecond (E.map BackdropReviewMsg)

                            Err error ->
                                ( BackdropReviewLoadFailed shared (ApiRequest.errorMessage error), E.none )

                _ ->
                    ( page, E.none )

        BackdropReviewMsg reviewMsg ->
            case page of
                BackdropReview model ->
                    BackdropReview.update reviewMsg model
                        |> Tuple.mapFirst BackdropReview
                        |> Tuple.mapSecond (E.map BackdropReviewMsg)

                _ ->
                    ( page, E.none )

        LoggedGamesResponseReceived offset result ->
            case page of
                LoadingLoggedGames shared currentOffset ->
                    if offset /= currentOffset then
                        page |> E.withOut

                    else
                        case result of
                            Ok flags ->
                                LoggedGames (LoggedGames.init shared offset flags)
                                    |> E.withOut

                            Err error ->
                                LoggedGamesLoadFailed shared
                                    offset
                                    (ApiRequest.errorMessage error)
                                    |> E.withOut

                _ ->
                    page
                        |> E.withOut

        ReplayResponseReceived id result ->
            case page of
                LoadingReplay shared currentId offset ->
                    if id /= currentId then
                        page
                            |> E.withOut

                    else
                        case result of
                            Ok flags ->
                                GameReplay.init
                                    { returnUrl =
                                        Route.toString
                                            (Route.LoggedGames { recordingOffset = offset })
                                    }
                                    shared
                                    id
                                    flags
                                    |> Tuple.mapFirst (Replay id)
                                    |> Tuple.mapSecond (E.map (ReplayMsg id))

                            Err error ->
                                ReplayLoadFailed shared
                                    id
                                    offset
                                    (ApiRequest.errorMessage error)
                                    |> E.withOut

                _ ->
                    page
                        |> E.withOut

        ReplayMsg id replayMsg ->
            case page of
                Replay currentId model ->
                    if id /= currentId then
                        page
                            |> E.withOut

                    else
                        GameReplay.update replayMsg model
                            |> Tuple.mapFirst (Replay id)
                            |> Tuple.mapSecond (E.map (ReplayMsg id))

                _ ->
                    page
                        |> E.withOut

        MapEditorResponseReceived result ->
            case page of
                LoadingMapEditor shared ->
                    case result of
                        Ok flags ->
                            MapEditor.init shared flags
                                |> Tuple.mapFirst MapEditor
                                |> Tuple.mapSecond (E.map MapEditorMsg)

                        Err error ->
                            ( MapEditorLoadFailed shared (ApiRequest.errorMessage error), E.none )

                _ ->
                    ( page, E.none )

        MapEditorMsg editorMsg ->
            case page of
                MapEditor model ->
                    MapEditor.update editorMsg model
                        |> Tuple.mapFirst MapEditor
                        |> Tuple.mapSecond (E.map MapEditorMsg)
                        |> Dialog.openOnChange dialog page

                _ ->
                    ( page, E.none )

        LinkClicked request ->
            case request of
                Browser.Internal url ->
                    case Route.fromUrl url of
                        Just _ ->
                            ( page, E.pushUrl (Url.toString url) )

                        Nothing ->
                            ( page, E.loadUrl (Url.toString url) )

                Browser.External url ->
                    ( page, E.loadUrl url )

        RouteReceived route ->
            case getShared page of
                Just shared ->
                    handleRoute shared route

                Nothing ->
                    page
                        |> E.withOut

        GotSharedMsg subMsg ->
            case getShared page of
                Just shared ->
                    let
                        ( newShared, effect ) =
                            Shared.update subMsg shared
                    in
                    ( setShared newShared page
                    , E.map GotSharedMsg effect
                    )
                        |> Dialog.openOnChange dialog page

                Nothing ->
                    page
                        |> E.withOut



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


view : Page -> Browser.Document Msg
view page =
    let
        shared : Maybe Shared.Model
        shared =
            getShared page

        overlayContent : List (Html Msg)
        overlayContent =
            [ AppControls.toHtml
                (Maybe.map .operatingSystem shared)
                (Maybe.map .timeZone shared |> Maybe.withDefault Time.utc)
                audioContent
            ]

        audioContent : List (Html Msg)
        audioContent =
            case shared of
                Just model ->
                    [ AudioMute.toHtml
                        { mute = model.audioMute
                        , onClick = GotSharedMsg Shared.audioMuteButtonClicked
                        }
                    ]

                Nothing ->
                    []

        dialogContent : List (Html Msg)
        dialogContent =
            case
                ( dialog page
                , shared
                )
            of
                ( Just activeDialog, Just model ) ->
                    [ activeDialog
                        |> Dialog.withOverlay overlayContent
                        |> Dialog.toHtml model.operatingSystem
                    ]

                _ ->
                    overlayContent

        content : List (Html Msg)
        content =
            AppShell.toHtml (shell page) ++ dialogContent
    in
    { title = "fightlines dev tools"
    , body = List.map H.toUnstyled content
    }


{-| The dev panel takes priority over the active page's dialog.
-}
dialog : Page -> Maybe (Dialog Msg)
dialog page =
    case getShared page of
        Just shared ->
            if shared.devPanelOpen then
                DevPanel.dialog
                    shared.timeZone
                    (Shared.devPanelErrors shared)
                    shared.features
                    shared.devPanel
                    |> Dialog.map (Shared.devPanelMsg >> GotSharedMsg)
                    |> Just

            else
                pageDialog page

        Nothing ->
            Nothing


pageDialog : Page -> Maybe (Dialog Msg)
pageDialog page =
    case page of
        MapEditor model ->
            MapEditor.dialog model
                |> Maybe.map (Dialog.map MapEditorMsg)

        Replay id model ->
            GameReplay.dialog model
                |> Maybe.map (Dialog.map (ReplayMsg id))

        _ ->
            Nothing


shell : Page -> List (Html Msg)
shell page =
    case page of
        AppInitError _ error ->
            AppInitError.view error

        Home _ ->
            homeView

        LoadingCombatChart _ _ ->
            [ H.p
                [ Aria.role Aria.Status ]
                [ H.text "loading combat chart…" ]
            ]

        CombatChartLoadFailed _ error ->
            loadFailure Route.CombatChart error

        CombatChart model ->
            List.map (H.map CombatChartMsg) (CombatChart.view model)

        LoadingBackdropReview _ _ ->
            [ H.p
                [ Aria.role Aria.Status
                ]
                [ H.text "loading backdrop review…"
                ]
            ]

        BackdropReviewLoadFailed _ error ->
            loadFailure Route.BackdropReview error

        BackdropReview model ->
            List.map (H.map BackdropReviewMsg) (BackdropReview.view model)

        LoadingMapEditor _ ->
            [ H.p
                []
                [ H.text "loading map editor…"
                ]
            ]

        MapEditorLoadFailed _ error ->
            [ H.p
                []
                [ H.text error
                ]
            , H.a
                [ A.href (Route.toString Route.MapEditor)
                ]
                [ H.text "retry"
                ]
            ]

        MapEditor model ->
            List.map (H.map MapEditorMsg) (MapEditor.view model)

        LoadingLoggedGames _ _ ->
            [ H.p
                [ Aria.role Aria.Status
                ]
                [ H.text "loading logged games…"
                ]
            ]

        LoggedGamesLoadFailed _ offset error ->
            loadFailure
                (Route.LoggedGames { recordingOffset = offset })
                error

        LoggedGames model ->
            LoggedGames.view model

        LoadingReplay _ _ _ ->
            [ H.p
                [ Aria.role Aria.Status
                ]
                [ H.text "loading replay…"
                ]
            ]

        ReplayLoadFailed _ id offset error ->
            loadFailure
                (Route.Replay id { recordingOffset = offset })
                error

        Replay id model ->
            List.map (H.map (ReplayMsg id)) (GameReplay.view model)

        NotFound _ ->
            [ [ H.p
                    []
                    [ H.text "page not found."
                    ]
              ]
                |> Card.toHtml Card.simple
            ]


homeView : List (Html msg)
homeView =
    let
        link : Route -> String -> Html msg
        link route label =
            H.a
                [ A.href (Route.toString route)
                , A.css
                    [ S.link
                    ]
                ]
                [ H.text label
                ]
    in
    [ Card.toHtml Card.simple
        [ H.p
            []
            [ H.text "development tools"
            ]
        , link Route.MapEditor "map editor"
        , link (Route.LoggedGames { recordingOffset = 0 }) "logged games"
        , link Route.BackdropReview "backdrop review"
        , link Route.CombatChart "combat chart"
        ]
    ]


loadFailure : Route -> String -> List (Html msg)
loadFailure route error =
    [ Card.toHtml Card.simple
        [ H.p
            [ Aria.role Aria.Status
            ]
            [ H.text error
            ]
        , H.a
            [ A.href (Route.toString route)
            , A.css
                [ S.link
                ]
            ]
            [ H.text "retry"
            ]
        , H.a
            [ A.href (Route.toString (Route.LoggedGames { recordingOffset = 0 }))
            , A.css
                [ S.link
                ]
            ]
            [ H.text "logged games"
            ]
        ]
    ]



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


subscriptions : Page -> Sub Msg
subscriptions page =
    [ case getShared page of
        Just shared ->
            Sub.batch
                [ Shared.subscriptions
                    |> Sub.map GotSharedMsg
                , Subscriptions.common
                    { operatingSystem = shared.operatingSystem
                    , keyCommands = keyCommands page
                    , listeners = listeners page
                    , onFromJsError =
                        GotSharedMsg << Shared.gotFromJsError
                    }
                ]

        Nothing ->
            Sub.none
    , pageSubscriptions page
    ]
        |> Sub.batch


pageSubscriptions : Page -> Sub Msg
pageSubscriptions page =
    case page of
        MapEditor model ->
            MapEditor.subscriptions model
                |> Sub.map MapEditorMsg

        Replay id model ->
            GameReplay.subscriptions model
                |> Sub.map (ReplayMsg id)

        _ ->
            Sub.none


keyCommands : Page -> KeyCmd.KeyCmd Msg
keyCommands page =
    let
        panelCommands : KeyCmd.KeyCmd Msg
        panelCommands =
            Shared.keyCommands
                |> KeyCmd.map GotSharedMsg

        activePageCommands : KeyCmd.KeyCmd Msg
        activePageCommands =
            case getShared page of
                Just shared ->
                    if shared.devPanelOpen then
                        KeyCmd.none

                    else
                        pageKeyCommands page

                Nothing ->
                    KeyCmd.none
    in
    KeyCmd.batch [ panelCommands, activePageCommands ]


pageKeyCommands : Page -> KeyCmd.KeyCmd Msg
pageKeyCommands page =
    case page of
        Replay id model ->
            GameReplay.keyCommands model
                |> KeyCmd.map (ReplayMsg id)

        _ ->
            KeyCmd.none


listeners : Page -> List (FromJs.Listener Msg)
listeners page =
    [ Shared.listeners
        |> FromJs.map GotSharedMsg
    , pageListeners page
    ]


pageListeners : Page -> FromJs.Listener Msg
pageListeners page =
    case page of
        MapEditor _ ->
            MapEditor.listeners
                |> FromJs.map MapEditorMsg

        _ ->
            FromJs.none
