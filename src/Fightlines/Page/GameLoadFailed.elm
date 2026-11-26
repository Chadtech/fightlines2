module Fightlines.Page.GameLoadFailed exposing
    ( Failure(..)
    , Model
    , Msg
    , init
    , setShared
    , track
    , update
    , view
    )

import Analytics
import Effect
    exposing
        ( Eff
        )
import Fightlines.GameOrigin
    exposing
        ( GameOrigin
        )
import Fightlines.Route as Route
import Html.Styled as H
    exposing
        ( Html
        )
import Html.Styled.Attributes as A
import LobbyId exposing (LobbyId)
import Shared
import Style as S
import View.Aria as Aria
import View.Button as Button
import View.Card as Card
import View.CardHeader as CardHeader



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Model =
    { shared : Shared.Model
    , failure : Failure
    }


type Failure
    = GameNotFound
    | RequestFailed
        { id : LobbyId
        , origin : GameOrigin
        , message : String
        }


type Msg
    = RetryButtonClicked LobbyId GameOrigin
    | ReturnHomeButtonClicked



----------------------------------------------------------------
-- INIT --
----------------------------------------------------------------


init : Shared.Model -> Failure -> Model
init shared failure =
    { shared = shared
    , failure = failure
    }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


setShared : Shared.Model -> Model -> Model
setShared shared model =
    { model | shared = shared }



----------------------------------------------------------------
-- UPDATE --
----------------------------------------------------------------


track : Msg -> Analytics.Event
track msg =
    case msg of
        RetryButtonClicked _ _ ->
            Analytics.noData "retry clicked"

        ReturnHomeButtonClicked ->
            Analytics.noData "return home clicked"


update : Msg -> Model -> Eff Msg
update msg model =
    case msg of
        RetryButtonClicked id origin ->
            Route.navigate
                model.shared.deployment
                (Route.Game id origin)

        ReturnHomeButtonClicked ->
            Route.navigate model.shared.deployment Route.Home



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


view : Model -> List (Html Msg)
view model =
    let
        content :
            { heading : String
            , message : String
            , retry : List (Html Msg)
            }
        content =
            case model.failure of
                GameNotFound ->
                    { heading = "game not found"
                    , message = "the game may have ended or the link may be incorrect."
                    , retry = []
                    }

                RequestFailed failure ->
                    { heading = "game unavailable"
                    , message = failure.message
                    , retry =
                        [ Button.secondary "retry"
                            (RetryButtonClicked failure.id failure.origin)
                            |> Button.toHtml
                        ]
                    }

        home : List (Html Msg)
        home =
            [ Button.primary "return home" ReturnHomeButtonClicked
                |> Button.toHtml
            ]

        actions : List (Html Msg)
        actions =
            home ++ content.retry
    in
    [ H.div
        [ A.css
            [ S.flex1
            , S.col
            , S.itemsCenter
            , S.justifyCenter
            ]
        ]
        [ H.div
            [ A.css
                [ S.wFull
                , S.maxW96
                ]
            ]
            [ [ H.p
                    [ Aria.role Aria.Status
                    ]
                    [ H.text content.message
                    ]
              , H.div
                    [ A.css
                        [ S.row
                        , S.g2
                        , S.flexWrap
                        ]
                    ]
                    actions
              ]
                |> Card.toHtml
                    (Card.simple
                        |> Card.withHeader (CardHeader.simple content.heading)
                    )
            ]
        ]
    ]
