module Admin.Page.Dashboard.MatchmakingChat.MessageId exposing
    ( MessageId
    , selection
    , toString
    )

import Api.Object exposing (MatchmakingMessage)
import Api.Object.MatchmakingMessage as MessageApi
import Graphql.SelectionSet as SS exposing (SelectionSet)


type MessageId
    = MessageId String


selection : SelectionSet MessageId MatchmakingMessage
selection =
    MessageApi.id |> SS.map MessageId


toString : MessageId -> String
toString (MessageId value) =
    value
