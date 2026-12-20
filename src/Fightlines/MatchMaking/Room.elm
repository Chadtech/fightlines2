module Fightlines.MatchMaking.Room exposing
    ( ChatSubmission(..)
    , Model
    , Msg(..)
    , cancelAlert
    , closeAlert
    , confirmAlert
    , dialog
    , editChat
    , editCode
    , editPhone
    , entryAlertContent
    , hasAlertRequest
    , init
    , leave
    , loadAlert
    , openAlert
    , poll
    , prepareChat
    , receiveAlertChange
    , receiveAlertLookup
    , receiveChat
    , receivePoll
    , requestAlertCode
    , retryAlert
    , sendChat
    , setFollowing
    , view
    , waitingAlert
    )

import Api.Enum.TextAlertStatus as AlertStatus exposing (TextAlertStatus)
import Api.InputObject
import Api.Mutation
import Api.Object
import Api.Object.MatchmakingMessage as MessageApi
import Api.Object.MatchmakingRoom as RoomApi
import Api.Object.MatchmakingTextAlert as AlertApi
import Api.Query
import ApiRequest exposing (Response)
import Audio
import Browser.Dom
import Effect as E exposing (Eff)
import Fightlines.MatchMaking.ActionRow as ActionRow
import Graphql.Http
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Html.Styled.Keyed as Keyed
import Json.Decode as Decode
import Style as S
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.Card as Card
import View.CardHeader as CardHeader
import View.DescribedButton as DescribedButton
import View.Dialog as Dialog exposing (Dialog)
import View.TextField as TextField



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Model =
    { snapshot : Maybe Snapshot
    , polling : Maybe String
    , pollError : Maybe String
    , draft : String
    , delivery : Delivery
    , following : Bool
    , alert : AlertLookup
    , alertLookupPending : Bool
    , alertOpen : Bool
    , alertPending : Bool
    , alertError : Maybe String
    , phone : String
    , code : String
    }


type alias Snapshot =
    { revision : Int
    , messages : List Message
    , muted : Bool
    , alert : Alert
    }


type alias Message =
    { id : String
    , sender : String
    , text : String
    }


type alias Alert =
    { revision : Int
    , status : TextAlertStatus
    }


type AlertLookup
    = CheckingAlert
    | AlertCheckFailed (Graphql.Http.Error Alert)
    | KnownAlert Alert


type alias Submission =
    { id : String
    , text : String
    }


type ChatSubmission
    = NewMessage String
    | RetryMessage Submission


type Delivery
    = Editing
    | Sending Submission
    | Failed Submission String


type Msg
    = RoomReceived String (Response Snapshot)
    | ChatEdited String
    | ChatSubmitted
    | ChatReceived String Submission (Response Snapshot)
    | HistoryScrolled Bool
    | HistoryPositioned (Result Browser.Dom.Error ())
    | AlertOpened
    | AlertClosed
    | AlertLoaded (Response Alert)
    | AlertRetryClicked
    | PhoneEdited String
    | CodeEdited String
    | CodeRequested
    | CodeSubmitted
    | AlertCancelled
    | AlertChanged (Response Alert)
    | AlertFocusReturned (Result Browser.Dom.Error ())



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Model
init =
    { snapshot = Nothing
    , polling = Nothing
    , pollError = Nothing
    , draft = ""
    , delivery = Editing
    , following = True
    , alert = CheckingAlert
    , alertLookupPending = False
    , alertOpen = False
    , alertPending = False
    , alertError = Nothing
    , phone = ""
    , code = ""
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


loadAlert : Model -> ( Model, Eff Msg )
loadAlert model =
    if model.alertLookupPending then
        E.withOut model

    else
        ( { model | alertLookupPending = True }
        , Api.Query.matchmakingTextAlert alertSelection
            |> ApiRequest.queryRequest
            |> E.request AlertLoaded
        )


retryAlert : Model -> ( Model, Eff Msg )
retryAlert model =
    case model.alert of
        AlertCheckFailed _ ->
            loadAlert { model | alert = CheckingAlert }

        _ ->
            E.withOut model


receiveAlertLookup : Response Alert -> Model -> Model
receiveAlertLookup result model =
    let
        checked : Model
        checked =
            { model | alertLookupPending = False }
    in
    case result of
        Ok alert ->
            receiveAlert alert checked

        Err error ->
            case model.alert of
                CheckingAlert ->
                    { checked | alert = AlertCheckFailed error }

                _ ->
                    checked


poll : String -> Model -> ( Model, Eff Msg )
poll ticket model =
    if model.polling == Just ticket then
        E.withOut model

    else
        ( { model | polling = Just ticket }
        , Api.Query.matchmakingRoom { ticket = ticket } selection
            |> ApiRequest.queryRequest
            |> E.request (RoomReceived ticket)
        )


leave : Model -> Model
leave model =
    { init
        | alert = model.alert
        , alertLookupPending = model.alertLookupPending
        , alertPending = model.alertPending
    }


activeAlert : Model -> Bool
activeAlert model =
    alertStatus model == AlertStatus.Active


hasAlertRequest : Model -> Bool
hasAlertRequest model =
    activeAlert model || awaitingVerification model


receivePoll : String -> Response Snapshot -> Model -> ( Model, Eff Msg )
receivePoll ticket result model =
    if model.polling == Just ticket then
        let
            polled : Model
            polled =
                { model | polling = Nothing }
        in
        case result of
            Ok snapshot ->
                receive snapshot polled

            Err error ->
                if ApiRequest.isMatchmakingRoomClosed error then
                    E.withOut { polled | pollError = Nothing }

                else
                    E.withOut
                        { polled | pollError = Just (ApiRequest.errorMessage error) }

    else
        E.withOut model


editChat : String -> Model -> Model
editChat text model =
    { model | draft = text, delivery = Editing }


prepareChat : Model -> Maybe ChatSubmission
prepareChat model =
    let
        text : String
        text =
            String.trim model.draft
    in
    if sending model || muted model || String.isEmpty text then
        Nothing

    else
        case model.delivery of
            Failed submission _ ->
                Just (RetryMessage submission)

            _ ->
                Just (NewMessage text)


sendChat : String -> Submission -> Model -> ( Model, Eff Msg )
sendChat ticket submission model =
    ( { model | delivery = Sending submission }
    , sendRequest ticket submission
        |> E.request (ChatReceived ticket submission)
    )


receiveChat : Submission -> Response Snapshot -> Model -> ( Model, Eff Msg )
receiveChat submission result model =
    if model.delivery == Sending submission then
        case result of
            Ok snapshot ->
                receive snapshot { model | draft = "", delivery = Editing }
                    |> E.and (E.audio Audio.chatSent)

            Err error ->
                E.withOut { model | delivery = Failed submission (ApiRequest.errorMessage error) }

    else
        E.withOut model


setFollowing : Bool -> Model -> Model
setFollowing following model =
    { model | following = following }


openAlert : Model -> Model
openAlert model =
    { model | alertOpen = True, alertError = Nothing }


closeAlert : Maybe String -> Model -> ( Model, Eff Msg )
closeAlert returnFocusHtmlId model =
    ( { model | alertOpen = False }
    , E.focus
        { htmlId = Maybe.withDefault alertButtonHtmlId returnFocusHtmlId }
        AlertFocusReturned
    )


editPhone : String -> Model -> Model
editPhone phone model =
    { model | phone = phone, alertError = Nothing }


editCode : String -> Model -> Model
editCode code model =
    { model | code = code, alertError = Nothing }


requestAlertCode : String -> Model -> ( Model, Eff Msg )
requestAlertCode ticket model =
    if model.alertPending || String.isEmpty (String.trim model.phone) then
        E.withOut model

    else
        ( { model | alertPending = True, alertError = Nothing }
        , Api.Mutation.requestMatchmakingTextAlertCode
            { ticket = ticket, phone = model.phone }
            alertSelection
            |> ApiRequest.mutationRequest
            |> E.request AlertChanged
        )


confirmAlert : Model -> ( Model, Eff Msg )
confirmAlert model =
    if model.alertPending || String.length model.code /= 6 then
        E.withOut model

    else
        ( { model | alertPending = True, alertError = Nothing }
        , Api.Mutation.confirmMatchmakingTextAlert
            { code = model.code }
            alertSelection
            |> ApiRequest.mutationRequest
            |> E.request AlertChanged
        )


cancelAlert : Model -> ( Model, Eff Msg )
cancelAlert model =
    if model.alertPending then
        E.withOut model

    else
        ( { model | alertPending = True, alertError = Nothing }
        , Api.Mutation.clearMatchmakingTextAlert alertSelection
            |> ApiRequest.mutationRequest
            |> E.request AlertChanged
        )


receiveAlertChange : Maybe String -> Response Alert -> Model -> ( Model, Eff Msg )
receiveAlertChange currentTicket result model =
    case result of
        Ok alert ->
            let
                updated : Model
                updated =
                    receiveAlert alert
                        { model
                            | alertPending = False
                            , phone = ""
                            , code = ""
                        }

                focusHtmlId : String
                focusHtmlId =
                    if awaitingVerification updated then
                        codeHtmlId

                    else if (alertStatus updated == AlertStatus.Inactive) && (currentTicket /= Nothing) then
                        phoneHtmlId

                    else
                        closeAlertHtmlId

                focus : Eff Msg
                focus =
                    if model.alertOpen then
                        E.focus { htmlId = focusHtmlId } AlertFocusReturned

                    else
                        E.none
            in
            ( updated, focus )

        Err error ->
            loadAlert
                { model
                    | alertPending = False
                    , alertError = Just (ApiRequest.errorMessage error)
                }


receiveAlert : Alert -> Model -> Model
receiveAlert alert model =
    case model.alert of
        KnownAlert current ->
            if alert.revision < current.revision then
                model

            else
                { model | alert = KnownAlert alert }

        _ ->
            { model | alert = KnownAlert alert }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


selection : SelectionSet Snapshot Api.Object.MatchmakingRoom
selection =
    let
        message : SelectionSet Message Api.Object.MatchmakingMessage
        message =
            SS.succeed Message
                |> SS.with MessageApi.id
                |> SS.with MessageApi.sender
                |> SS.with MessageApi.text
    in
    SS.succeed Snapshot
        |> SS.with RoomApi.revision
        |> SS.with (RoomApi.messages message)
        |> SS.with RoomApi.muted
        |> SS.with (RoomApi.textAlert alertSelection)


alertSelection : SelectionSet Alert Api.Object.MatchmakingTextAlert
alertSelection =
    SS.succeed Alert
        |> SS.with AlertApi.revision
        |> SS.with AlertApi.status


receive : Snapshot -> Model -> ( Model, Eff Msg )
receive snapshot model =
    let
        newer : Bool
        newer =
            case model.snapshot of
                Just current ->
                    snapshot.revision >= current.revision

                Nothing ->
                    True

        updated : Model
        updated =
            receiveAlert snapshot.alert model

        changed : Bool
        changed =
            Maybe.map .messages model.snapshot /= Just snapshot.messages
    in
    if newer then
        ( { updated | snapshot = Just snapshot, pollError = Nothing }
        , if changed && model.following then
            E.scrollToBottom { htmlId = historyHtmlId } HistoryPositioned

          else
            E.none
        )

    else
        E.withOut updated


alertStatus : Model -> TextAlertStatus
alertStatus model =
    case model.alert of
        KnownAlert alert ->
            alert.status

        _ ->
            AlertStatus.Unavailable


awaitingVerification : Model -> Bool
awaitingVerification model =
    alertStatus model == AlertStatus.AwaitingVerification


alertButtonHtmlId : String
alertButtonHtmlId =
    "matchmaking-text-alert"


phoneHtmlId : String
phoneHtmlId =
    "matchmaking-cell-phone"


codeHtmlId : String
codeHtmlId =
    "matchmaking-verification-code"


closeAlertHtmlId : String
closeAlertHtmlId =
    "matchmaking-close-text-alert"


historyHtmlId : String
historyHtmlId =
    "matchmaking-chat-history"


muted : Model -> Bool
muted model =
    Maybe.map .muted model.snapshot |> Maybe.withDefault False


sending : Model -> Bool
sending model =
    case model.delivery of
        Sending _ ->
            True

        _ ->
            False


sendRequest : String -> Submission -> Graphql.Http.Request Snapshot
sendRequest ticket submission =
    Api.Mutation.sendMatchmakingChat
        { input =
            Api.InputObject.buildMatchmakingChatInput
                { ticket = ticket
                , text = submission.text
                , messageId = submission.id
                }
        }
        selection
        |> ApiRequest.mutationRequest



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


view : Model -> Html Msg
view model =
    let
        messages : List Message
        messages =
            Maybe.map .messages model.snapshot |> Maybe.withDefault []

        lines : List ( String, Html Msg )
        lines =
            if List.isEmpty messages then
                [ ( "empty", H.p [ A.css [ S.m0 ] ] [ H.text (emptyHistory model) ] ) ]

            else
                List.map messageLine messages

        editor : Html Msg
        editor =
            if muted model then
                H.p [ A.css [ S.m0 ], Aria.role Aria.Status ]
                    [ H.text "you’re muted in matchmaking chat." ]

            else
                chatEditor model

        alert : Maybe String
        alert =
            case model.delivery of
                Failed _ message ->
                    Just message

                _ ->
                    model.pollError

        errors : List (Html Msg)
        errors =
            errorView alert
    in
    Card.toHtml
        (Card.simple |> Card.withHeader (CardHeader.simple "matchmaking chat"))
        ([ Keyed.node "div"
            [ A.id historyHtmlId
            , A.tabindex 0
            , Aria.label "matchmaking chat history"
            , A.css
                [ S.h40
                , S.indentStrong
                , S.bgNightwood3
                , S.overflowAuto
                , S.col
                , S.g2
                , S.p2
                ]
            , Ev.on "scroll" (Decode.map HistoryScrolled followingDecoder)
            ]
            lines
         , editor
         ]
            ++ errors
        )


emptyHistory : Model -> String
emptyHistory model =
    case model.snapshot of
        Nothing ->
            "loading chat…"

        Just _ ->
            "no messages yet."


followingDecoder : Decode.Decoder Bool
followingDecoder =
    let
        atBottom : Float -> Float -> Float -> Bool
        atBottom height viewHeight scrollTop =
            height - viewHeight - scrollTop <= 4
    in
    Decode.map3 atBottom
        (Decode.at [ "target", "scrollHeight" ] Decode.float)
        (Decode.at [ "target", "clientHeight" ] Decode.float)
        (Decode.at [ "target", "scrollTop" ] Decode.float)


messageLine : Message -> ( String, Html Msg )
messageLine message =
    ( message.id
    , H.p
        [ A.css
            [ S.m0
            , S.wrapAnywhere
            ]
        ]
        [ H.span [ A.css [ S.textYellow5 ] ] [ H.text message.sender ]
        , H.text ("  " ++ message.text)
        ]
    )


chatEditor : Model -> Html Msg
chatEditor model =
    let
        send : Button Msg
        send =
            if sending model then
                Button.disabled "sending…"

            else if String.isEmpty (String.trim model.draft) then
                Button.disabled "send"

            else
                Button.submit "send"
    in
    H.form
        [ Ev.onSubmit ChatSubmitted
        , A.css
            [ S.row
            , S.itemsCenter
            , S.g2
            ]
        ]
        [ H.div
            [ A.css
                [ S.flex1
                , S.minW0
                ]
            ]
            [ TextField.simple model.draft ChatEdited
                |> TextField.accessibleLabel "message to matchmaking chat"
                |> TextField.withPlaceholder "write a message…"
                |> TextField.withoutAutocomplete
                |> TextField.disabled (sending model)
                |> TextField.toHtml
            ]
        , Button.toHtml send
        ]


entryAlertContent : Model -> List (Html Msg)
entryAlertContent model =
    let
        status : String -> Html Msg
        status message =
            H.p
                [ Aria.role Aria.Status
                , A.css [ S.m0 ]
                ]
                [ H.text message ]
    in
    case model.alert of
        CheckingAlert ->
            [ status "checking text alert status…" ]

        AlertCheckFailed error ->
            let
                message : String
                message =
                    "couldn’t check your text alert status. "
                        ++ ApiRequest.errorMessage error

                errors : List (Html Msg)
                errors =
                    errorView (Just message)

                actions : List (Html Msg)
                actions =
                    [ Button.secondary
                        "retry text alert status"
                        AlertRetryClicked
                        |> Button.toHtml
                    ]
            in
            errors ++ actions

        KnownAlert alert ->
            if alert.status == AlertStatus.Active then
                [ status "your one-time text alert is still on."
                , alertButton model |> Button.toHtml
                ]

            else if alert.status == AlertStatus.AwaitingVerification then
                [ alertButton model |> Button.toHtml ]

            else
                []


waitingAlert : Model -> Html Msg
waitingAlert model =
    let
        description : String
        description =
            case alertStatus model of
                AlertStatus.Active ->
                    "your one-time alert is on. view it or turn it off."

                AlertStatus.AwaitingVerification ->
                    "confirm your phone number to turn on your one-time alert."

                AlertStatus.Unavailable ->
                    "text alerts are currently unavailable."

                AlertStatus.Inactive ->
                    "get one text when someone joins the queue, even if you close this tab."
    in
    ActionRow.toHtml
        { label = alertButtonLabel model
        , description = description
        , descriptionHtmlId = "matchmaking-alert-description"
        , htmlId = Just alertButtonHtmlId
        , action = DescribedButton.OpenDialog AlertOpened
        }


alertButtonLabel : Model -> String
alertButtonLabel model =
    case alertStatus model of
        AlertStatus.Active ->
            "manage text alert"

        AlertStatus.AwaitingVerification ->
            "finish text alert setup"

        _ ->
            "text me"


alertButton : Model -> Button Msg
alertButton model =
    Button.secondary (alertButtonLabel model) AlertOpened
        |> Button.withHtmlId alertButtonHtmlId
        |> Button.opensDialog


dialog : Bool -> Maybe String -> Model -> Maybe (Dialog Msg)
dialog mobile ticket model =
    if model.alertOpen then
        let
            close : Html Msg
            close =
                Button.secondary "close" AlertClosed
                    |> Button.withHtmlId closeAlertHtmlId
                    |> Button.withoutFormSubmit
                    |> Button.toHtml

            content : List (Html Msg)
            content =
                if activeAlert model then
                    [ H.p [ A.css [ S.m0 ], Aria.role Aria.Status ]
                        [ H.text "alert set. you can close this tab. we’ll send one text if someone joins matchmaking within 24 hours of confirmation." ]
                    , H.div
                        [ A.css [ S.row, S.g2, S.flexWrap ] ]
                        [ cancelAlertButton "turn off alert" model
                        , close
                        ]
                    ]

                else if awaitingVerification model then
                    [ verificationForm model close ]

                else if alertStatus model == AlertStatus.Unavailable then
                    [ H.p [ Aria.role Aria.Status ] [ H.text "text alerts are currently unavailable." ]
                    , close
                    ]

                else
                    case ticket of
                        Just _ ->
                            [ alertForm model close ]

                        Nothing ->
                            [ H.p [ Aria.role Aria.Status ] [ H.text "your text alert is off." ]
                            , close
                            ]

            placement : Dialog Msg -> Dialog Msg
            placement =
                if mobile then
                    Dialog.fullscreen

                else
                    identity
        in
        Dialog.make "matchmaking-alert-dialog"
            "get a text alert"
            AlertClosed
            (content ++ errorView model.alertError)
            |> Dialog.compactForm
            |> placement
            |> Just

    else
        Nothing


cancelAlertButton : String -> Model -> Html Msg
cancelAlertButton label model =
    if model.alertPending then
        Button.disabled label
            |> Button.toHtml

    else
        Button.secondary label AlertCancelled
            |> Button.withoutFormSubmit
            |> Button.toHtml


alertForm : Model -> Html Msg -> Html Msg
alertForm model close =
    let
        submit : Button Msg
        submit =
            if model.alertPending then
                Button.disabled "sending code…"

            else if String.isEmpty (String.trim model.phone) then
                Button.disabled "send verification code"

            else
                Button.submit "send verification code"
    in
    H.form
        [ Ev.onSubmit CodeRequested
        , A.css [ S.col, S.g3 ]
        ]
        [ H.label
            [ A.for phoneHtmlId
            , A.css [ S.col, S.g1 ]
            ]
            [ H.text "cell phone number"
            , TextField.phone model.phone PhoneEdited
                |> TextField.withAutofocus
                |> TextField.withHtmlId phoneHtmlId
                |> TextField.withPlaceholder "+1 202 555 0148"
                |> TextField.disabled model.alertPending
                |> TextField.toHtml
            ]
        , H.p [ A.css [ S.m0, S.textGray4 ] ]
            [ H.text "enter your cell phone number with + and your country code. we’ll send a verification text via textbelt. confirming the code opts you in to one additional text if someone joins matchmaking in the following 24 hours." ]
        , H.div
            [ A.css [ S.row, S.g2, S.flexWrap ] ]
            [ Button.toHtml submit
            , close
            ]
        ]


verificationForm : Model -> Html Msg -> Html Msg
verificationForm model close =
    let
        submit : Button Msg
        submit =
            if model.alertPending || String.length model.code /= 6 then
                Button.disabled "confirm and set alert"

            else
                Button.submit "confirm and set alert"
    in
    H.form
        [ Ev.onSubmit CodeSubmitted
        , A.css [ S.col, S.g3 ]
        ]
        [ H.label
            [ A.for codeHtmlId
            , A.css [ S.col, S.g1 ]
            ]
            [ H.text "six-digit verification code"
            , TextField.verificationCode model.code CodeEdited
                |> TextField.withAutofocus
                |> TextField.withHtmlId codeHtmlId
                |> TextField.disabled model.alertPending
                |> TextField.toHtml
            ]
        , H.p [ A.css [ S.m0, S.textGray4 ] ]
            [ H.text "enter the code from your text within 10 minutes to agree to one matchmaking text. if it doesn’t arrive, cancel verification to try again." ]
        , H.div
            [ A.css [ S.row, S.g2, S.flexWrap ] ]
            [ Button.toHtml submit
            , cancelAlertButton "cancel verification" model
            , close
            ]
        ]


errorView : Maybe String -> List (Html msg)
errorView error =
    case error of
        Just message ->
            [ H.p
                [ Aria.role Aria.Alert
                , A.css
                    [ S.m0
                    , S.textRed1
                    , S.wrapAnywhere
                    ]
                ]
                [ H.text message ]
            ]

        Nothing ->
            []
