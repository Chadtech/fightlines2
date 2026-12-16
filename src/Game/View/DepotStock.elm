module Game.View.DepotStock exposing
    ( Bounds
    , bounds
    , label
    , refineryColor
    , styles
    , toSvg
    )

import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Css
import Game.Building as Building exposing (Building)
import Game.Supply as Supply
import Game.View.BattlefieldBadge as BattlefieldBadge
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Lazy as Lazy
import Style as S
import Svg.Styled as Svg exposing (Svg)
import Svg.Styled.Attributes as SA
import View.Aria as Aria


styles : Html msg
styles =
    H.node "style"
        []
        [ H.text """
            @keyframes fightlines-depot-stock-blink {
                0%, 100% { opacity: 1; }
                50% { opacity: 0; }
            }
            .fightlines-depot-stock-target { cursor: pointer; outline: none; }
        """
        ]


label : Building -> Supply.Stock -> String
label depot stock =
    let
        lowDepot : Bool
        lowDepot =
            (depot.kind /= BuildingKind.Refinery)
                && (stock.current * 4 <= stock.maximum)

        warning : String
        warning =
            if stock.current == 0 then
                " · empty"

            else if lowDepot then
                " · low"

            else
                ""
    in
    Building.label depot
        ++ " · "
        ++ String.fromInt stock.current
        ++ " / "
        ++ String.fromInt stock.maximum
        ++ warning


type alias Bounds =
    { x : String
    , y : String
    , width : String
    , height : String
    }


refineryBounds : Bounds
refineryBounds =
    { x = "0.64"
    , y = "8.16"
    , width = "7.2"
    , height = "7.2"
    }


{-| The hit target stays in place throughout the blink. Leave the center of
the tile free to select an occupying unit.
-}
bounds : BuildingKind -> Bounds
bounds kind =
    case kind of
        BuildingKind.Refinery ->
            refineryBounds

        _ ->
            { x = "0.4", y = "12.4", width = "15.2", height = "3.4" }


toSvg : BuildingKind -> Supply.Stock -> Svg msg
toSvg kind stock =
    case kind of
        BuildingKind.Refinery ->
            Lazy.lazy refineryBadge stock.current

        _ ->
            Lazy.lazy depotBar stock


refineryColor : Int -> String
refineryColor fuel =
    if fuel < 256 then
        S.red1Str

    else if fuel <= 1024 then
        S.yellow5Str

    else
        S.green1Str


refineryBadge : Int -> Svg msg
refineryBadge fuel =
    let
        color : String
        color =
            refineryColor fuel

        digits : String
        digits =
            String.fromInt fuel

        -- Fit four digits without shrinking their height at low zoom.
        width : String
        width =
            String.fromInt (min 21 (9 * String.length digits))
    in
    BattlefieldBadge.blinking
        [ Svg.svg
            [ A.attribute "data-refinery-fuel" ""
            , SA.x refineryBounds.x
            , SA.y refineryBounds.y
            , SA.width refineryBounds.width
            , SA.height refineryBounds.height
            , SA.viewBox "0 0 24 24"
            ]
            [ BattlefieldBadge.square S.gray0Str
                { color = color, opacity = "0.55" }
            , Svg.text_
                [ SA.x "12"
                , SA.y "18"
                , SA.textAnchor "middle"
                , SA.textLength width
                , SA.lengthAdjust "spacingAndGlyphs"
                , SA.css
                    [ S.fontMonospace
                    , Css.fontSize (Css.px 18)
                    , Css.fontWeight Css.bold
                    ]
                , SA.fill color
                ]
                [ Svg.text digits ]
            ]
        ]


depotBar : Supply.Stock -> Svg msg
depotBar stock =
    let
        fraction : Float
        fraction =
            if stock.maximum > 0 then
                clamp 0 1 (toFloat stock.current / toFloat stock.maximum)

            else
                0

        color : String
        color =
            if stock.current == 0 then
                S.red1Str

            else if fraction <= 0.25 then
                S.yellow5Str

            else
                S.green1Str

        warningStyles : List Css.Style
        warningStyles =
            if (stock.current > 0) && (fraction <= 0.25) then
                [ S.animation "fightlines-depot-stock-blink 2s step-end infinite"
                , S.reducedMotion
                    [ S.animationNone
                    , S.opaque
                    ]
                ]

            else
                []

        emptySymbol : List (Svg msg)
        emptySymbol =
            if stock.current == 0 then
                [ Svg.rect
                    [ SA.x "6.4"
                    , SA.y "12.5"
                    , SA.width "3.2"
                    , SA.height "3.2"
                    , SA.fill S.gray0Str
                    ]
                    []
                , Svg.circle
                    [ SA.cx "8"
                    , SA.cy "14.1"
                    , SA.r "1"
                    ]
                    []
                , Svg.path
                    [ SA.d "M6.85 15.4L9.15 12.8"
                    ]
                    []
                ]

            else
                []
    in
    Svg.g
        [ SA.pointerEvents "none"
        , Aria.hidden True
        ]
        [ Svg.rect
            [ SA.x "0.6"
            , SA.y "13.65"
            , SA.width "14.8"
            , SA.height "1.9"
            , SA.fill S.gray0Str
            , SA.stroke S.gray0Str
            , SA.strokeWidth "0.3"
            ]
            []
        , Svg.g
            [ SA.css warningStyles
            ]
            [ Svg.rect
                [ SA.x "0.8"
                , SA.y "13.85"
                , SA.width "14.4"
                , SA.height "1.5"
                , SA.fill "none"
                , SA.stroke color
                , SA.strokeWidth "0.25"
                ]
                []
            , Svg.rect
                [ SA.x "0.95"
                , SA.y "14"
                , SA.width (String.fromFloat (14.1 * fraction))
                , SA.height "1.2"
                , SA.fill color
                ]
                []
            ]
        , Svg.g
            [ SA.fill "none"
            , SA.stroke color
            , SA.strokeWidth "0.22"
            ]
            emptySymbol
        ]
