module Fightlines.GameChat exposing
    ( Msg(..)
    , dialog
    , isUserInteraction
    , notification
    , overlay
    , subscriptions
    )

import ApiRequest
import Browser.Dom
import Game.Chat as Chat
import Game.View.Chat as ChatView
import Html.Styled as H exposing (Html)
import Time
import View.Dialog as Dialog exposing (Dialog)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type Msg
    = ViewEvent ChatView.Msg
    | OpenShortcutPressed
    | PollElapsed Time.Posix
    | PollReceived (ApiRequest.Response (List Chat.Message))
    | SendReceived Chat.Submission (ApiRequest.Response Chat.Message)
    | OverlayExpired Int
    | ScrollCompleted (Result Browser.Dom.Error ())



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


isUserInteraction : Msg -> Bool
isUserInteraction msg =
    case msg of
        OpenShortcutPressed ->
            True

        ViewEvent ChatView.CloseClicked ->
            True

        ViewEvent (ChatView.TextChanged _) ->
            True

        ViewEvent ChatView.HistoryClicked ->
            True

        ViewEvent ChatView.SendPressed ->
            True

        ViewEvent ChatView.RetrySendPressed ->
            True

        ViewEvent ChatView.RetryUpdatesPressed ->
            True

        ViewEvent ChatView.DismissErrorClicked ->
            True

        _ ->
            False



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


dialog :
    { mobile : Bool, sessionAvailable : Bool }
    -> Chat.Model
    -> Maybe (Dialog Msg)
dialog { mobile, sessionAvailable } chat =
    case chat.panel of
        Chat.Composing composer ->
            let
                content : Dialog ChatView.Msg
                content =
                    if sessionAvailable then
                        ChatView.dialog { mobile = mobile } chat composer

                    else
                        ChatView.readOnlyDialog chat
            in
            Just (Dialog.map ViewEvent content)

        _ ->
            Nothing


notification : Chat.Model -> Maybe (Html Msg)
notification chat =
    if Chat.isOpen chat then
        Nothing

    else
        ChatView.notification chat |> Maybe.map (H.map ViewEvent)


overlay : Chat.Model -> Html msg
overlay chat =
    ChatView.overlay chat.recent



----------------------------------------------------------------
-- SUBSCRIPTIONS --
----------------------------------------------------------------


subscriptions : Sub Msg
subscriptions =
    Time.every 1000 PollElapsed
