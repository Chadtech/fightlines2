module Fightlines.View.Matchup exposing
    ( Side(..)
    , headerName
    , mobileNames
    , opening
    )

import Api.Enum.PlayerNumber as PlayerNumber
import Css
import Game.BattlefieldSnapshot
    exposing
        ( Player
        )
import Game.Matchup
    exposing
        ( Matchup
        )
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Style as S


type Side
    = Yours
    | Opposing


type NameLayout
    = Opening Side
    | Header Side
    | MobileHeader Side


headerName : Side -> Player -> Html msg
headerName side player =
    H.div
        [ A.css [ S.minW0 ] ]
        [ playerName (Header side) player ]


stackNames : List Css.Style -> Css.Style
stackNames =
    S.belowWidth 559


mobileNames : Matchup -> Html msg
mobileNames matchup =
    H.div
        [ A.css
            [ S.grid
            , S.gridColumns "repeat(2, minmax(0, max-content))"
            , S.g4
            , S.lineHeight1
            , S.minW0
            , S.justifySelfCenter
            , S.maxWFull
            , S.belowWidth 699 [ S.g2 ]
            , stackNames
                [ S.gridColumns "minmax(0, 1fr)"
                , S.g1
                ]
            ]
        ]
        [ playerName (MobileHeader Yours) matchup.you
        , playerName (MobileHeader Opposing) matchup.opponent
        ]


opening : Matchup -> Html msg
opening matchup =
    H.div
        [ A.css
            [ S.row
            , S.justifyCenter
            , S.itemsCenter
            , S.g3
            , S.textGray5
            ]
        ]
        [ playerName (Opening Yours) matchup.you
        , H.span [] [ H.text "vs" ]
        , playerName (Opening Opposing) matchup.opponent
        ]


playerName : NameLayout -> Player -> Html msg
playerName layout player =
    let
        color : Css.Style
        color =
            case player.playerNumber of
                PlayerNumber.Player1 ->
                    S.bgRed1

                PlayerNumber.Player2 ->
                    S.bgBlue1

        alignment : Css.Style
        alignment =
            case layout of
                MobileHeader side ->
                    S.batch
                        [ alignSide side
                        , S.belowWidth 699 [ S.g1 ]
                        , stackNames
                            [ S.row
                            , S.justifyStart
                            ]
                        ]

                Opening side ->
                    alignSide side

                Header side ->
                    alignSide side

        alignSide : Side -> Css.Style
        alignSide side =
            case side of
                Yours ->
                    S.justifyCenter

                Opposing ->
                    S.batch
                        [ S.justifyCenter
                        , Css.flexDirection Css.rowReverse
                        ]

        nameOverflow : Css.Style
        nameOverflow =
            case layout of
                Opening _ ->
                    S.wrapAnywhere

                _ ->
                    S.textEllipsis
    in
    H.span
        [ A.title player.name
        , A.css
            [ S.row
            , S.itemsCenter
            , S.minW0
            , S.g2
            , alignment
            ]
        ]
        [ H.span
            [ A.css
                [ color
                , S.shrink0
                , S.w2p5
                , S.h2p5
                , S.border
                , S.borderGray4
                ]
            ]
            []
        , H.span
            [ A.css
                [ S.minW0
                , nameOverflow
                ]
            ]
            [ H.text player.name ]
        ]
