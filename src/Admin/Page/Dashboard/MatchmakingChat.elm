module Admin.Page.Dashboard.MatchmakingChat exposing
    ( Model
    , Msg
    , init
    , needsLogin
    , requiresCurrentDeployment
    , update
    , view
    )

import Admin.Page.Dashboard.MatchmakingChat.MessageId as MessageId exposing (MessageId)
import Api.Enum.MatchmakingModerationAction as Action exposing (MatchmakingModerationAction)
import Api.Mutation
import Api.Object
import Api.Object.MatchmakingMessage as MessageApi
import Api.Object.MatchmakingModerationHistory as HistoryApi
import Api.Object.MatchmakingModerationMessage as ModerationMessageApi
import Api.Object.MatchmakingModerationSpeaker as SpeakerApi
import Api.Query
import Api.Scalar exposing (Id)
import ApiRequest exposing (Response)
import Effect as E exposing (Eff)
import Graphql.Http
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Keyed as Keyed
import Style as S
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.Card as Card
import View.CardHeader as CardHeader



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Model =
    { expanded : Bool
    , history : Maybe Snapshot
    , pending : Bool
    , error : Maybe String
    }


type alias Snapshot =
    { messages : List Message
    , speakers : List Speaker
    }


type alias Message =
    { id : MessageId
    , speakerName : String
    , text : String
    , speakerId : Id
    , removed : Bool
    }


type alias Speaker =
    { id : Id
    , muted : Bool
    }


type Msg
    = PanelToggled
    | RefreshClicked
    | ActionClicked MessageId MatchmakingModerationAction
    | ResponseReceived (Response Snapshot)



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Model
init =
    { expanded = False
    , history = Nothing
    , pending = False
    , error = Nothing
    }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


selection : SelectionSet Snapshot Api.Object.MatchmakingModerationHistory
selection =
    let
        speaker : SelectionSet Speaker Api.Object.MatchmakingModerationSpeaker
        speaker =
            SS.succeed Speaker
                |> SS.with SpeakerApi.id
                |> SS.with SpeakerApi.muted
    in
    SS.succeed Snapshot
        |> SS.with (HistoryApi.messages messageSelection)
        |> SS.with (HistoryApi.speakers speaker)


messageSelection : SelectionSet Message Api.Object.MatchmakingModerationMessage
messageSelection =
    let
        selectMessage :
            SelectionSet
                (Id -> Bool -> Message)
                Api.Object.MatchmakingMessage
        selectMessage =
            SS.succeed Message
                |> SS.with MessageId.selection
                |> SS.with MessageApi.sender
                |> SS.with MessageApi.text
    in
    ModerationMessageApi.message selectMessage
        |> SS.with ModerationMessageApi.speakerId
        |> SS.with ModerationMessageApi.removed


needsLogin : Msg -> Bool
needsLogin msg =
    case msg of
        ResponseReceived (Err error) ->
            ApiRequest.requiresAdminLogin error

        _ ->
            False


requiresCurrentDeployment : Msg -> Bool
requiresCurrentDeployment msg =
    case msg of
        ResponseReceived (Err error) ->
            ApiRequest.requiresCurrentDeployment error

        _ ->
            False


load : Graphql.Http.Request Snapshot
load =
    Api.Query.adminMatchmakingChat selection
        |> ApiRequest.queryRequest


request : Graphql.Http.Request Snapshot -> Model -> ( Model, Eff Msg )
request requestValue model =
    if model.pending then
        model
            |> E.withOut

    else
        ( { model | pending = True, error = Nothing }
        , E.request ResponseReceived requestValue
        )



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


update : Msg -> Model -> ( Model, Eff Msg )
update msg model =
    case msg of
        PanelToggled ->
            if model.expanded then
                { model | expanded = False }
                    |> E.withOut

            else
                request load { model | expanded = True }

        RefreshClicked ->
            request load model

        ActionClicked messageId action ->
            Api.Mutation.adminModerateMatchmakingChat
                { id = MessageId.toString messageId
                , action = action
                }
                selection
                |> ApiRequest.mutationRequest
                |> (\operation -> request operation model)

        ResponseReceived result ->
            case result of
                Ok history ->
                    { model
                        | history = Just history
                        , pending = False
                        , error = Nothing
                    }
                        |> E.withOut

                Err error ->
                    { model
                        | pending = False
                        , error = Just (ApiRequest.errorMessage error)
                    }
                        |> E.withOut



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


view : Model -> Html Msg
view model =
    let
        title : String
        title =
            "matchmaking chat moderation"

        panelHtmlId : String
        panelHtmlId =
            "admin-matchmaking-chat"

        toggleLabel : String
        toggleLabel =
            if model.expanded then
                "hide"

            else
                "show"

        toggle : Html Msg
        toggle =
            Button.secondary toggleLabel PanelToggled
                |> Button.accessibleLabel (toggleLabel ++ " " ++ title)
                |> Button.disclosure { controlsHtmlId = panelHtmlId, expanded = model.expanded }
                |> Button.toHtml

        header : CardHeader.CardHeader Msg
        header =
            CardHeader.simple title
                |> CardHeader.withActions [ toggle ]

        body : Html Msg
        body =
            if model.expanded then
                H.div
                    [ A.id panelHtmlId, A.css [ S.col, S.g3 ] ]
                    (panelContents model)

            else
                H.div [ A.id panelHtmlId, A.hidden True ] []
    in
    Card.toHtml
        (Card.simple
            |> Card.withHeader header
        )
        [ body ]


panelContents : Model -> List (Html Msg)
panelContents model =
    let
        refresh : Button Msg
        refresh =
            if model.pending then
                Button.disabled "loading chat…"

            else
                Button.secondary "refresh chat" RefreshClicked

        history : Html Msg
        history =
            case model.history of
                Just snapshot ->
                    if List.isEmpty snapshot.messages then
                        H.p [ A.css [ S.m0 ] ] [ H.text "no messages yet." ]

                    else
                        snapshot.messages
                            |> List.reverse
                            |> List.map (messageView model.pending snapshot.speakers)
                            |> Keyed.node "div"
                                [ A.css [ S.col, S.g2, S.overflowAuto, S.maxH40Viewport ] ]

                Nothing ->
                    H.text ""

        errors : Html Msg
        errors =
            case model.error of
                Just error ->
                    H.p [ Aria.role Aria.Alert, A.css [ S.m0, S.textRed1 ] ]
                        [ H.text error ]

                Nothing ->
                    H.text ""
    in
    [ H.div [] [ Button.toHtml refresh ]
    , history
    , errors
    ]


messageView :
    Bool
    -> List Speaker
    -> Message
    -> ( String, Html Msg )
messageView pending speakers message =
    let
        muted : Maybe Bool
        muted =
            speakers
                |> List.filter (\speaker -> speaker.id == message.speakerId)
                |> List.head
                |> Maybe.map .muted

        statusFlags : List String
        statusFlags =
            List.filterMap identity
                [ statusFlag message.removed "removed"
                , statusFlag (muted == Just True) "muted"
                ]

        speakerLabel : String
        speakerLabel =
            String.join " · " (message.speakerName :: statusFlags)

        visibility : Html Msg
        visibility =
            if message.removed then
                actionButton pending message "restore" Action.Restore

            else
                actionButton pending message "remove" Action.Remove

        mute : Html Msg
        mute =
            case muted of
                Just True ->
                    actionButton pending message "unmute" Action.Unmute

                Just False ->
                    actionButton pending message "mute 30 min" Action.Mute

                Nothing ->
                    Button.disabled "mute status unavailable"
                        |> Button.toHtml
    in
    ( MessageId.toString message.id
    , H.div
        [ A.css
            [ S.row
            , S.itemsCenter
            , S.justifySpaceBetween
            , S.g3
            , S.p2
            , S.bgNightwood3
            , S.indent
            , S.belowWidth 550 [ S.col, S.itemsStart ]
            ]
        ]
        [ H.div
            [ A.css
                [ S.col
                , S.g1
                , S.minW0
                ]
            ]
            [ H.p
                [ A.css
                    [ S.m0
                    , S.textYellow5
                    , S.wrapAnywhere
                    ]
                ]
                [ H.text speakerLabel ]
            , H.p
                [ A.css
                    [ S.m0
                    , S.wrapAnywhere
                    ]
                ]
                [ H.text message.text ]
            ]
        , H.div
            [ A.css [ S.row, S.g2, S.flexWrap, S.shrink0 ] ]
            [ visibility
            , mute
            ]
        ]
    )


statusFlag : Bool -> String -> Maybe String
statusFlag enabled label =
    if enabled then
        Just label

    else
        Nothing


actionButton :
    Bool
    -> Message
    -> String
    -> MatchmakingModerationAction
    -> Html Msg
actionButton pending message label action =
    let
        button : Button Msg
        button =
            if pending then
                Button.disabled label

            else
                Button.secondary label (ActionClicked message.id action)
    in
    button
        |> Button.accessibleLabel
            (label ++ " · " ++ message.speakerName ++ " · " ++ message.text)
        |> Button.toHtml
