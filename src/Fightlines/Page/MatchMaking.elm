module Fightlines.Page.MatchMaking exposing
    ( Error
    , Flags
    , Model
    , Msg
    , dialog
    , fromLoadError
    , init
    , leave
    , load
    , loadFailedView
    , loadingView
    , prepareVisit
    , setShared
    , subscriptions
    , track
    , update
    , view
    , visibilityListener
    , visitId
    )

import Analytics
import Api.Mutation
import Api.Object.MatchMakingIdle as IdleApi
import Api.Object.MatchMakingMatched as MatchedApi
import Api.Object.MatchMakingWaiting as WaitingApi
import Api.Query
import Api.Union
import Api.Union.MatchMakingSnapshot as SnapshotApi
import ApiRequest exposing (Response)
import Audio
import Browser.Events
import EditableMap exposing (NamedMap)
import Effect as E exposing (Eff)
import Features
import Fightlines.GameOrigin as GameOrigin
import Fightlines.MatchMaking.Room as Room
import Fightlines.MatchMaking.VisitId as VisitId exposing (VisitId)
import Fightlines.Route as Route
import Fightlines.UserName as UserName
import Game.MapId as MapId
import Game.View.MapPreview as MapPreview
import Graphql.Http
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Json.Decode as Decode
import LobbyId exposing (LobbyId)
import Ports.Js.From as FromJs
import Ports.Js.To as ToJs
import Random
import Shared
import Style as S
import Time
import View.Aria as Aria
import View.Button as Button
import View.Card as Card
import View.CardHeader as CardHeader
import View.Dialog as Dialog exposing (Dialog)
import View.LoadingBar as LoadingBar
import View.TextField as TextField



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| The server-issued ID for one queue entry. Poll and cancel requests use it
with the browser session to keep delayed requests from affecting a later entry.
-}
type Ticket
    = Ticket String


type Error
    = InvalidName
    | QueueStopped
    | RequestFailed (Graphql.Http.Error Snapshot)


type alias Model =
    { shared : Shared.Model
    , visit : VisitId
    , name : String
    , stage : Stage
    , lastGameStartedAt : Maybe Time.Posix
    , error : Maybe Error
    , roomEnabled : Bool
    , room : Room.Model
    , windowVisibility : Maybe Browser.Events.Visibility
    }


type Stage
    = Entry
    | Joining
    | Waiting Ticket Time.Posix Activity
    | PreparingReady ReadyMatch
    | GettingReady ReadyMatch Time.Posix
    | EnteringGame


type alias ReadyMatch =
    { gameId : LobbyId
    , map : NamedMap
    , opponentName : String
    , remainingMilliseconds : Int
    }


type Activity
    = Available
    | Polling
    | Cancelling
    | MatchingAi


type QueueState
    = Idle
    | Queued Ticket Int
    | Matched ReadyMatch


type alias Snapshot =
    { state : QueueState
    , lastGameSecondsAgo : Maybe Int
    }


type alias Flags =
    { matchMaking : Snapshot
    }


type Msg
    = NameInputChanged String
    | FindGameRequested
    | JoinResponseReceived String (Response Snapshot)
    | ReadyTimeReceived Time.Posix
    | ReadyTimerElapsed
    | WindowVisibilityReceived Browser.Events.Visibility
    | VisibleTimeReceived Time.Posix
    | PollTick
    | AlertRefreshTimerElapsed
    | PollResponseReceived Ticket (Response Snapshot)
    | CancelButtonClicked
    | CancelResponseReceived Ticket (Response Snapshot)
    | WaitTimeReceived Ticket Time.Posix
    | AiMatchButtonClicked
    | AiMatchResponseReceived Ticket (Response Snapshot)
    | RoomMsg Room.Msg



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


prepareVisit : Shared.Model -> ( VisitId, Shared.Model )
prepareVisit shared =
    let
        ( id, seed ) =
            Random.step VisitId.generator shared.seed
    in
    ( id, Shared.setSeed seed shared )


init : VisitId -> Shared.Model -> Flags -> ( Model, Eff Msg )
init id shared flags =
    let
        ( name, storageError ) =
            case UserName.fromLocalStorage shared.localStorage of
                Ok saved ->
                    ( Maybe.withDefault "" saved, Nothing )

                Err error ->
                    ( "", Just error )

        model : Model
        model =
            { shared = Shared.addError storageError shared
            , visit = id
            , name = name
            , stage = Entry
            , lastGameStartedAt = Nothing
            , error = Nothing
            , roomEnabled =
                Features.enabled Features.MatchmakingRoom shared.features
            , room = Room.init
            , windowVisibility = Nothing
            }
    in
    receive flags.matchMaking model
        |> E.andThen loadRoomAlert
        |> E.and (E.toJs (ToJs.ReadMatchmakingVisibility { visitId = VisitId.toInt id }))



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


fromLoadError : Graphql.Http.Error Flags -> Error
fromLoadError error =
    error
        |> Graphql.Http.mapError .matchMaking
        |> RequestFailed


visitId : Model -> VisitId
visitId model =
    model.visit


setShared : Shared.Model -> Model -> Model
setShared shared model =
    { model | shared = shared }


load : Graphql.Http.Request Flags
load =
    SS.succeed Flags
        |> SS.with (Api.Query.matchMaking selection)
        |> ApiRequest.queryRequest


{-| Best-effort departure during in-app navigation; closed documents expire
through the server's presence timeout.
-}
leave : Model -> Eff Msg
leave model =
    case model.stage of
        Waiting ((Ticket value) as ticket) _ _ ->
            Api.Mutation.leaveMatchMaking { ticket = value } selection
                |> ApiRequest.mutationRequest
                |> E.request (CancelResponseReceived ticket)

        _ ->
            E.none


selection : SelectionSet Snapshot Api.Union.MatchMakingSnapshot
selection =
    SnapshotApi.fragments
        { onMatchMakingIdle =
            SS.succeed (Snapshot Idle)
                |> SS.with IdleApi.lastGameStartedSecondsAgo
        , onMatchMakingWaiting =
            SS.succeed Snapshot
                |> SS.with
                    (SS.succeed Queued
                        |> SS.with (WaitingApi.ticket |> SS.map Ticket)
                        |> SS.with WaitingApi.waitedMilliseconds
                    )
                |> SS.with WaitingApi.lastGameStartedSecondsAgo
        , onMatchMakingMatched =
            SS.succeed Snapshot
                |> SS.with
                    (SS.succeed ReadyMatch
                        |> SS.with (MatchedApi.gameId |> SS.mapOrFail LobbyId.parse)
                        |> SS.with (MatchedApi.map EditableMap.namedSelection)
                        |> SS.with MatchedApi.opponentName
                        |> SS.with MatchedApi.readyRemainingMilliseconds
                        |> SS.map Matched
                    )
                |> SS.with MatchedApi.lastGameStartedSecondsAgo
        }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setStage : Stage -> Model -> Model
setStage stage model =
    { model | stage = stage }


setError : Maybe Error -> Model -> Model
setError error model =
    { model | error = error }


receive : Snapshot -> Model -> ( Model, Eff Msg )
receive snapshot model =
    let
        f : Model -> ( Model, Eff Msg )
        f =
            case snapshot.state of
                Idle ->
                    finishWaiting >> setStage Entry >> E.withOut

                Queued ticket milliseconds ->
                    enterWaiting ticket milliseconds

                Matched found ->
                    if found.remainingMilliseconds <= 0 then
                        enterGame found

                    else
                        setStage (PreparingReady found)
                            >> finishWaiting
                            >> E.with (E.now ReadyTimeReceived)
    in
    { model
        | lastGameStartedAt =
            snapshot.lastGameSecondsAgo
                |> Maybe.map
                    (\secondsAgo ->
                        Time.millisToPosix (Time.posixToMillis model.shared.now - secondsAgo * 1000)
                    )
        , error = Nothing
    }
        |> f


finishWaiting : Model -> Model
finishWaiting model =
    { model | room = Room.leave model.room }


loadRoomAlert : Model -> ( Model, Eff Msg )
loadRoomAlert model =
    if canLoadRoomAlert model then
        Room.loadAlert model.room |> withRoom model

    else
        E.withOut model


canLoadRoomAlert : Model -> Bool
canLoadRoomAlert model =
    let
        canCheckInStage : Bool
        canCheckInStage =
            (model.stage /= Entry)
                || (model.windowVisibility == Just Browser.Events.Visible)
    in
    model.roomEnabled && canCheckInStage


refreshEntryAlert : Model -> ( Model, Eff Msg )
refreshEntryAlert model =
    case model.stage of
        Entry ->
            loadRoomAlert model

        _ ->
            E.withOut model


pollRoom : String -> Model -> ( Model, Eff Msg )
pollRoom ticket model =
    if model.roomEnabled then
        Room.poll ticket model.room |> withRoom model

    else
        E.withOut model


enterWaiting : Ticket -> Int -> Model -> ( Model, Eff Msg )
enterWaiting ((Ticket value) as ticket) milliseconds model =
    case model.stage of
        Waiting current startedAt _ ->
            if current == ticket then
                setStage (Waiting ticket startedAt Available) model |> E.withOut

            else
                beginWaiting ticket value milliseconds model

        _ ->
            beginWaiting ticket value milliseconds model


beginWaiting : Ticket -> String -> Int -> Model -> ( Model, Eff Msg )
beginWaiting ticket value milliseconds model =
    let
        startedAt : Time.Posix
        startedAt =
            waitStartedAt milliseconds model.shared.now
    in
    model
        |> finishWaiting
        |> setStage (Waiting ticket startedAt Available)
        |> pollRoom value
        |> E.and (E.now (waitStartedAt milliseconds >> WaitTimeReceived ticket))


waitStartedAt : Int -> Time.Posix -> Time.Posix
waitStartedAt milliseconds now =
    Time.millisToPosix (Time.posixToMillis now - milliseconds)


elapsedWait : Model -> Time.Posix -> Int
elapsedWait model startedAt =
    max 0 ((Time.posixToMillis model.shared.now - Time.posixToMillis startedAt) // 1000)


waitingTicket : Model -> Maybe String
waitingTicket model =
    case model.stage of
        Waiting (Ticket value) _ _ ->
            Just value

        _ ->
            Nothing


findGameHtmlId : String
findGameHtmlId =
    "matchmaking-find-game"


withRoom : Model -> ( Room.Model, Eff Room.Msg ) -> ( Model, Eff Msg )
withRoom model ( room, effect ) =
    ( { model | room = room }, E.map RoomMsg effect )


mapRoom : (Room.Model -> Room.Model) -> Model -> Model
mapRoom transform model =
    { model | room = transform model.room }


receiveRoomForTicket :
    String
    -> (Room.Model -> ( Room.Model, Eff Room.Msg ))
    -> Model
    -> ( Model, Eff Msg )
receiveRoomForTicket requested receiveResponse model =
    if waitingTicket model == Just requested then
        receiveResponse model.room
            |> withRoom model

    else
        E.withOut model


sendRoomChat : Model -> ( Model, Eff Msg )
sendRoomChat model =
    case ( waitingTicket model, Room.prepareChat model.room ) of
        ( Just ticket, Just (Room.NewMessage text) ) ->
            let
                ( numbers, seed ) =
                    Random.step
                        (Random.list 4 (Random.int 0 Random.maxInt))
                        model.shared.seed
            in
            Room.sendChat
                ticket
                { id = String.join "-" (List.map String.fromInt numbers)
                , text = text
                }
                model.room
                |> withRoom (setShared (Shared.setSeed seed model.shared) model)

        ( Just ticket, Just (Room.RetryMessage submission) ) ->
            Room.sendChat ticket submission model.room
                |> withRoom model

        _ ->
            E.withOut model


recentMatchSecondsAgo : Model -> Maybe Int
recentMatchSecondsAgo model =
    let
        elapsedSeconds : Time.Posix -> Int
        elapsedSeconds startedAt =
            max 0 ((Time.posixToMillis model.shared.now - Time.posixToMillis startedAt) // 1000)
    in
    Maybe.map elapsedSeconds model.lastGameStartedAt


enterGame : ReadyMatch -> Model -> ( Model, Eff Msg )
enterGame found model =
    model
        |> setStage EnteringGame
        |> finishWaiting
        |> E.with
            (Route.navigateReplacing model.shared.deployment
                (Route.Game found.gameId GameOrigin.MatchMaking)
            )


join : Model -> ( Model, Eff Msg )
join model =
    let
        name : String
        name =
            String.trim model.name
    in
    if String.isEmpty name || (String.length name > 40) then
        model
            |> setError (Just InvalidName)
            |> E.withOut

    else
        let
            request : Graphql.Http.Request Snapshot
            request =
                Api.Mutation.joinMatchMaking { name = name } selection
                    |> ApiRequest.mutationRequest
        in
        ( model
            |> setStage Joining
            |> setError Nothing
        , E.request (JoinResponseReceived name) request
        )


activityText : Int -> String
activityText elapsed =
    let
        ago : Int -> String -> String
        ago count unit =
            "last game started " ++ String.fromInt count ++ " " ++ unit ++ " ago"
    in
    if elapsed < 60 then
        "last game started just now"

    else if elapsed < 120 then
        ago 1 "minute"

    else if elapsed < 3600 then
        ago (elapsed // 60) "minutes"

    else if elapsed < 7200 then
        ago 1 "hour"

    else if elapsed < 86400 then
        ago (elapsed // 3600) "hours"

    else if elapsed < 172800 then
        ago 1 "day"

    else
        ago (elapsed // 86400) "days"


handoff : Graphql.Http.Error response -> Eff Msg
handoff error =
    if ApiRequest.requiresCurrentDeployment error then
        Route.load Route.MatchMaking

    else
        E.none


withEntryAlertHandoff :
    Response response
    -> ( Model, Eff Msg )
    -> ( Model, Eff Msg )
withEntryAlertHandoff result ( model, effect ) =
    case ( model.stage, result ) of
        ( Entry, Err error ) ->
            if ApiRequest.requiresCurrentDeployment error then
                ( model, handoff error )

            else
                ( model, effect )

        _ ->
            ( model, effect )


isTransitioning : Activity -> Bool
isTransitioning activity =
    List.member activity [ Cancelling, MatchingAi ]


finishOperation : Activity -> Ticket -> Response Snapshot -> Model -> ( Model, Eff Msg )
finishOperation expected ticket result model =
    case model.stage of
        Waiting current startedAt activity ->
            if (activity /= expected) || (current /= ticket) then
                E.withOut model

            else
                case result of
                    Ok snapshot ->
                        receive snapshot model

                    Err error ->
                        model
                            |> setStage (Waiting ticket startedAt Available)
                            |> setError (Just (RequestFailed error))
                            |> E.with (handoff error)

        _ ->
            E.withOut model



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


track : Msg -> Analytics.Event
track msg =
    case msg of
        NameInputChanged _ ->
            Analytics.none

        FindGameRequested ->
            Analytics.noData "find game requested"

        JoinResponseReceived _ _ ->
            Analytics.none

        ReadyTimeReceived _ ->
            Analytics.none

        ReadyTimerElapsed ->
            Analytics.none

        WindowVisibilityReceived _ ->
            Analytics.none

        VisibleTimeReceived _ ->
            Analytics.none

        PollTick ->
            Analytics.none

        AlertRefreshTimerElapsed ->
            Analytics.none

        PollResponseReceived _ _ ->
            Analytics.none

        CancelButtonClicked ->
            Analytics.noData "cancel clicked"

        CancelResponseReceived _ _ ->
            Analytics.none

        WaitTimeReceived _ _ ->
            Analytics.none

        AiMatchButtonClicked ->
            Analytics.noData "ai matchmaking requested"

        AiMatchResponseReceived _ _ ->
            Analytics.none

        RoomMsg _ ->
            Analytics.none


update : Msg -> Model -> ( Model, Eff Msg )
update msg model =
    case msg of
        NameInputChanged name ->
            ( { model | name = name }, E.none )

        FindGameRequested ->
            case model.stage of
                Entry ->
                    join model

                _ ->
                    ( model, E.none )

        JoinResponseReceived submittedName result ->
            case ( model.stage, result ) of
                ( Joining, Ok snapshot ) ->
                    receive snapshot model
                        |> E.and (UserName.remember submittedName)

                ( Joining, Err error ) ->
                    model
                        |> setStage Entry
                        |> setError (Just (RequestFailed error))
                        |> E.with (handoff error)

                _ ->
                    ( model, E.none )

        ReadyTimeReceived now ->
            case model.stage of
                PreparingReady found ->
                    let
                        endsAt : Time.Posix
                        endsAt =
                            Time.millisToPosix
                                (Time.posixToMillis now + found.remainingMilliseconds)
                    in
                    ( setStage (GettingReady found endsAt) model
                    , E.batch
                        [ E.audio Audio.matchMakingReady
                        , E.after
                            (toFloat found.remainingMilliseconds)
                            ReadyTimerElapsed
                        ]
                    )

                _ ->
                    E.withOut model

        ReadyTimerElapsed ->
            case model.stage of
                GettingReady found _ ->
                    enterGame found model

                _ ->
                    E.withOut model

        WindowVisibilityReceived visibility ->
            let
                updated : Model
                updated =
                    { model | windowVisibility = Just visibility }

                becameVisible : Bool
                becameVisible =
                    (visibility == Browser.Events.Visible)
                        && (model.windowVisibility /= Just visibility)
            in
            if becameVisible then
                case updated.stage of
                    GettingReady _ _ ->
                        E.with (E.now VisibleTimeReceived) updated

                    _ ->
                        refreshEntryAlert updated

            else
                E.withOut updated

        VisibleTimeReceived now ->
            case model.stage of
                GettingReady found endsAt ->
                    if Time.posixToMillis now >= Time.posixToMillis endsAt then
                        enterGame found model

                    else
                        E.withOut model

                _ ->
                    E.withOut model

        PollTick ->
            case model.stage of
                Waiting ((Ticket value) as ticket) startedAt Available ->
                    let
                        heartbeat : Eff Msg
                        heartbeat =
                            Api.Mutation.pollMatchMaking { ticket = value } selection
                                |> ApiRequest.mutationRequest
                                |> E.request (PollResponseReceived ticket)
                    in
                    model
                        |> setStage (Waiting ticket startedAt Polling)
                        |> pollRoom value
                        |> E.and heartbeat

                _ ->
                    ( model, E.none )

        AlertRefreshTimerElapsed ->
            refreshEntryAlert model

        PollResponseReceived ticket result ->
            case model.stage of
                Waiting current startedAt Polling ->
                    if ticket == current then
                        case result of
                            Ok snapshot ->
                                case snapshot.state of
                                    Idle ->
                                        model
                                            |> finishWaiting
                                            |> setStage Entry
                                            |> setError (Just QueueStopped)
                                            |> E.withOut

                                    _ ->
                                        receive snapshot model

                            Err error ->
                                model
                                    |> setStage (Waiting ticket startedAt Available)
                                    |> setError (Just (RequestFailed error))
                                    |> E.with (handoff error)

                    else
                        ( model, E.none )

                _ ->
                    ( model, E.none )

        CancelButtonClicked ->
            case model.stage of
                Waiting ((Ticket value) as ticket) startedAt activity ->
                    if isTransitioning activity then
                        ( model, E.none )

                    else
                        ( model
                            |> setStage (Waiting ticket startedAt Cancelling)
                            |> setError Nothing
                        , Api.Mutation.leaveMatchMaking { ticket = value } selection
                            |> ApiRequest.mutationRequest
                            |> E.request (CancelResponseReceived ticket)
                        )

                _ ->
                    ( model, E.none )

        CancelResponseReceived ticket result ->
            finishOperation Cancelling ticket result model

        WaitTimeReceived ticket startedAt ->
            case model.stage of
                Waiting current _ activity ->
                    if ticket == current then
                        setStage (Waiting current startedAt activity) model
                            |> E.withOut

                    else
                        E.withOut model

                _ ->
                    E.withOut model

        AiMatchButtonClicked ->
            case model.stage of
                Waiting ((Ticket value) as ticket) startedAt activity ->
                    let
                        canMatchAi : Bool
                        canMatchAi =
                            model.roomEnabled
                                && not (isTransitioning activity)
                                && (elapsedWait model startedAt >= 30)
                    in
                    if canMatchAi then
                        ( model
                            |> setStage (Waiting ticket startedAt MatchingAi)
                            |> setError Nothing
                        , Api.Mutation.matchAgainstAi { ticket = value } selection
                            |> ApiRequest.mutationRequest
                            |> E.request (AiMatchResponseReceived ticket)
                        )

                    else
                        E.withOut model

                _ ->
                    E.withOut model

        AiMatchResponseReceived ticket result ->
            finishOperation MatchingAi ticket result model

        RoomMsg roomMsg ->
            if model.roomEnabled then
                handleRoomMsg roomMsg model

            else
                E.withOut model


handleRoomMsg : Room.Msg -> Model -> ( Model, Eff Msg )
handleRoomMsg msg model =
    case msg of
        Room.RoomReceived requested result ->
            receiveRoomForTicket
                requested
                (Room.receivePoll requested result)
                model

        Room.ChatEdited text ->
            mapRoom (Room.editChat text) model
                |> E.withOut

        Room.ChatSubmitted ->
            sendRoomChat model

        Room.ChatReceived requested submission result ->
            receiveRoomForTicket
                requested
                (Room.receiveChat submission result)
                model

        Room.HistoryScrolled following ->
            mapRoom (Room.setFollowing following) model
                |> E.withOut

        Room.HistoryPositioned _ ->
            E.withOut model

        Room.AlertOpened ->
            mapRoom Room.openAlert model
                |> E.withOut

        Room.AlertClosed ->
            let
                canReturnToFindGame : Bool
                canReturnToFindGame =
                    (waitingTicket model == Nothing)
                        && not (Room.hasAlertRequest model.room)

                returnFocusHtmlId : Maybe String
                returnFocusHtmlId =
                    if canReturnToFindGame then
                        Just findGameHtmlId

                    else
                        Nothing
            in
            Room.closeAlert returnFocusHtmlId model.room
                |> withRoom model

        Room.AlertLoaded result ->
            mapRoom (Room.receiveAlertLookup result) model
                |> E.withOut
                |> withEntryAlertHandoff result

        Room.AlertRetryClicked ->
            case model.stage of
                Entry ->
                    Room.retryAlert model.room |> withRoom model

                _ ->
                    E.withOut model

        Room.PhoneEdited phone ->
            mapRoom (Room.editPhone phone) model
                |> E.withOut

        Room.CodeEdited code ->
            mapRoom (Room.editCode code) model
                |> E.withOut

        Room.CodeRequested ->
            case waitingTicket model of
                Just value ->
                    Room.requestAlertCode value model.room |> withRoom model

                Nothing ->
                    E.withOut model

        Room.CodeSubmitted ->
            Room.confirmAlert model.room |> withRoom model

        Room.AlertCancelled ->
            Room.cancelAlert model.room |> withRoom model

        Room.AlertChanged result ->
            Room.receiveAlertChange
                (waitingTicket model)
                result
                model.room
                |> withRoom model
                |> withEntryAlertHandoff result

        Room.AlertFocusReturned _ ->
            E.withOut model



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


view : Model -> List (Html Msg)
view model =
    let
        errors : List (Html Msg)
        errors =
            case model.error of
                Nothing ->
                    []

                Just error ->
                    [ errorView error ]
    in
    case model.stage of
        Entry ->
            panel (entryContent model ++ errors)

        Joining ->
            panel (waitingStatus "finding a game…" :: errors)

        Waiting _ startedAt activity ->
            if model.roomEnabled then
                waitingLayout model (elapsedWait model startedAt) activity errors

            else
                panel (standardWaitingContent model activity ++ errors)

        PreparingReady found ->
            panel (readyContent found found.remainingMilliseconds ++ errors)

        GettingReady found endsAt ->
            panel
                (readyContent found
                    (Time.posixToMillis endsAt - Time.posixToMillis model.shared.now)
                    ++ errors
                )

        EnteringGame ->
            panel (waitingStatus "starting game…" :: errors)


dialog : Model -> Maybe (Dialog Msg)
dialog model =
    if model.roomEnabled then
        Room.dialog
            (Shared.isMobileView model.shared)
            (waitingTicket model)
            model.room
            |> Maybe.map (Dialog.map RoomMsg)

    else
        Nothing


entryContent : Model -> List (Html Msg)
entryContent model =
    let
        entry : Html Msg
        entry =
            H.form
                [ Ev.onSubmit FindGameRequested
                , A.css [ S.col, S.g4 ]
                ]
                [ H.label
                    [ A.css [ S.col, S.g2 ] ]
                    [ H.text "user name"
                    , TextField.simple model.name NameInputChanged
                        |> TextField.withHtmlId "match-making-user-name"
                        |> TextField.toHtml
                    ]
                , Button.submit "find a game"
                    |> Button.withHtmlId findGameHtmlId
                    |> Button.fullWidth
                    |> Button.toHtml
                ]

        alertContent : List (Html Msg)
        alertContent =
            if model.roomEnabled then
                Room.entryAlertContent model.room
                    |> List.map (H.map RoomMsg)

            else
                []
    in
    entry :: alertContent


loadFailedView : { error : Error, onRetry : msg } -> List (Html msg)
loadFailedView args =
    panel
        [ Button.secondary "try again" args.onRetry
            |> Button.toHtml
        , errorView args.error
        ]


errorToString : Error -> String
errorToString error =
    case error of
        InvalidName ->
            "enter a name between 1 and 40 characters."

        QueueStopped ->
            "match making stopped. find a game to try again."

        RequestFailed requestError ->
            ApiRequest.errorMessage requestError


errorView : Error -> Html msg
errorView error =
    H.p
        [ Aria.role Aria.Status
        , A.css
            [ S.m0
            , S.bgRed0
            , S.textGray5
            , S.p2
            ]
        ]
        [ H.text (errorToString error)
        ]


panel : List (Html msg) -> List (Html msg)
panel content =
    [ H.div
        [ A.css
            [ S.flex1
            , S.col
            , S.itemsCenter
            , S.justifyCenter
            , S.py8
            ]
        ]
        [ H.div
            [ A.css
                [ S.wFull
                , S.maxW96
                ]
            ]
            [ Card.toHtml Card.simple content
            ]
        ]
    ]


loadingView : List (Html msg)
loadingView =
    panel
        [ waitingStatus "loading match making…"
        ]


waitingStatus : String -> Html msg
waitingStatus text =
    H.div
        [ A.css
            [ S.col
            , S.itemsCenter
            , S.g4
            , S.py3
            ]
        ]
        [ H.p
            [ Aria.role Aria.Status
            , A.css
                [ S.m0
                , S.textGray5
                ]
            ]
            [ H.text text
            ]
        , LoadingBar.toHtml True
        ]


standardWaitingContent : Model -> Activity -> List (Html Msg)
standardWaitingContent model activity =
    let
        recentActivity : List (Html Msg)
        recentActivity =
            case recentMatchSecondsAgo model of
                Nothing ->
                    []

                Just seconds ->
                    [ H.p
                        [ A.css
                            [ S.m0
                            , S.textAlignCenter
                            , S.py3
                            ]
                        ]
                        [ H.text (activityText seconds) ]
                    ]

        cancel : Button.Button Msg
        cancel =
            if isTransitioning activity then
                Button.disabled "cancel"

            else
                Button.secondary "cancel" CancelButtonClicked

        actions : List (Html Msg)
        actions =
            [ cancel
                |> Button.fullWidth
                |> Button.toHtml
            ]
    in
    waitingStatus "finding a game…" :: recentActivity ++ actions


waitingLayout : Model -> Int -> Activity -> List (Html Msg) -> List (Html Msg)
waitingLayout model elapsed activity errors =
    [ H.node "style"
        []
        [ H.text "@keyframes fightlines-wait-options { from { opacity: 0; } to { opacity: 1; } }" ]
    , H.div
        [ A.css
            [ S.grid
            , S.gridColumns "minmax(0, 5fr) minmax(0, 4fr)"
            , S.gridRows "max-content 1fr"
            , S.itemsStart
            , S.g3
            , S.wFull
            , S.maxWContainerRem 53
            , S.selfCenter
            , S.py8
            , S.belowWidth 680
                [ S.gridCols1
                , S.maxW120
                ]
            ]
        ]
        [ H.div
            [ A.css [ S.gridArea "1 / 1" ] ]
            [ queueCard model elapsed activity errors ]
        , H.div
            [ A.css
                [ S.gridArea "1 / 2 / 3"
                , S.belowWidth 680 [ S.gridArea "2 / 1" ]
                ]
            ]
            [ H.map RoomMsg (Room.view model.room) ]
        , H.div
            [ A.css
                [ S.gridArea "2 / 1"
                , S.belowWidth 680 [ S.gridArea "3 / 1" ]
                ]
            ]
            [ waitOptions elapsed activity model.room ]
        ]
    ]


queueCard : Model -> Int -> Activity -> List (Html Msg) -> Html Msg
queueCard model elapsed activity errors =
    let
        recentActivity : Html Msg
        recentActivity =
            case recentMatchSecondsAgo model of
                Nothing ->
                    H.text ""

                Just seconds ->
                    H.p [ A.css [ S.m0, S.textGray4 ] ]
                        [ H.text (activityText seconds) ]

        leaveQueue : Button.Button Msg
        leaveQueue =
            if isTransitioning activity then
                Button.disabled "leave queue"

            else
                Button.danger "leave queue" CancelButtonClicked

        contents : List (Html Msg)
        contents =
            [ H.div
                [ A.css [ S.row, S.justifySpaceBetween, S.itemsCenter, S.g3 ] ]
                [ H.p [ Aria.role Aria.Status, A.css [ S.m0 ] ]
                    [ H.text "finding a game…" ]
                , H.p
                    [ A.attribute "role" "timer"
                    , Aria.label "time in queue"
                    , A.css [ S.m0, S.textGray4, S.tabularNums, S.textAlignRight ]
                    ]
                    [ H.text (clockText elapsed ++ " in queue") ]
                ]
            , H.div
                [ A.css
                    [ S.grid
                    , S.gridColumns "minmax(0, 1fr) auto"
                    , S.itemsCenter
                    , S.g3
                    ]
                ]
                [ LoadingBar.toHtml True
                , Button.toHtml leaveQueue
                ]
            , recentActivity
            ]
    in
    Card.toHtml Card.simple (contents ++ errors)


clockText : Int -> String
clockText elapsed =
    String.fromInt (elapsed // 60)
        ++ ":"
        ++ String.padLeft 2 '0' (String.fromInt (modBy 60 elapsed))


waitOptions : Int -> Activity -> Room.Model -> Html Msg
waitOptions elapsed activity room =
    let
        revealed : Bool
        revealed =
            elapsed >= 30

        visibility : List (H.Attribute Msg)
        visibility =
            if revealed then
                [ A.css
                    [ S.animation "fightlines-wait-options 4s ease-in-out both"
                    , S.reducedMotion [ S.animationNone ]
                    ]
                ]

            else
                [ A.attribute "inert" ""
                , Aria.hidden True
                , A.css [ S.transparent, S.pointerEventsNone ]
                ]

        ai : Button.Button Msg
        ai =
            if activity == MatchingAi then
                Button.disabled "matching with ai…"

            else if activity == Cancelling then
                Button.disabled "play vs. ai"

            else
                Button.secondary "play vs. ai" AiMatchButtonClicked
    in
    H.section
        (A.id "matchmaking-wait-options" :: visibility)
        [ Card.toHtml
            (Card.simple
                |> Card.withHeader (CardHeader.simple "still waiting?")
            )
            [ H.div
                [ A.css
                    [ S.grid
                    , S.gridRows "1fr 1fr"
                    , S.g3
                    ]
                ]
                [ ai
                    |> Button.actionRow
                        { description = "start a match against a medium ai opponent."
                        , descriptionHtmlId = "matchmaking-ai-description"
                        }
                    |> Button.toHtml
                , H.map RoomMsg (Room.waitingAlert room)
                ]
            ]
        ]


readyContent : ReadyMatch -> Int -> List (Html Msg)
readyContent found millisecondsUntilReady =
    let
        remainingMilliseconds : Int
        remainingMilliseconds =
            clamp 0 found.remainingMilliseconds millisecondsUntilReady

        seconds : Int
        seconds =
            ceiling (toFloat remainingMilliseconds / 1000)
    in
    [ H.p
        [ A.css
            [ S.m0
            , S.textAlignCenter
            , S.textYellow5
            ]
        ]
        [ H.text "get ready"
        ]
    , H.p
        [ A.css
            [ S.m0
            , S.textAlignCenter
            , S.wrapAnywhere
            ]
        ]
        [ H.text ("opponent: " ++ found.opponentName)
        ]
    , H.div
        [ A.css
            [ S.wFull
            , S.h64
            , S.bgNightwood2
            , S.indentStrong
            ]
        ]
        [ MapPreview.toHtml found.map
        ]
    , H.p
        [ A.css
            [ S.m0
            , S.textAlignCenter
            ]
        ]
        [ H.text (MapId.label found.map.mapType)
        ]
    , H.p
        [ Aria.role Aria.Status
        , A.css
            [ S.m0
            , S.textAlignCenter
            , S.textYellow5
            ]
        ]
        [ H.text ("starting in " ++ String.fromInt seconds ++ "…")
        ]
    ]



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


subscriptions : Model -> Sub Msg
subscriptions model =
    let
        timer : Sub Msg
        timer =
            case model.stage of
                Entry ->
                    if canLoadRoomAlert model then
                        Time.every 10000 (always AlertRefreshTimerElapsed)

                    else
                        Sub.none

                Waiting _ _ _ ->
                    Time.every 2000 (\_ -> PollTick)

                _ ->
                    Sub.none
    in
    Sub.batch
        [ Browser.Events.onVisibilityChange WindowVisibilityReceived
        , timer
        ]


visibilityListener : (VisitId -> Msg -> msg) -> FromJs.Listener msg
visibilityListener toMsg =
    let
        visibilityReceived : VisitId -> Bool -> msg
        visibilityReceived id hidden =
            if hidden then
                toMsg id (WindowVisibilityReceived Browser.Events.Hidden)

            else
                toMsg id (WindowVisibilityReceived Browser.Events.Visible)
    in
    FromJs.data "matchmaking visibility"
        (Decode.map2 visibilityReceived
            (Decode.field "visitId" VisitId.decoder)
            (Decode.field "hidden" Decode.bool)
        )
        identity
