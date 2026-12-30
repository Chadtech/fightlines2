module Game.View.BattlefieldBadge exposing
    ( Layout(..)
    , blinkOpacity
    , blinking
    , clockClass
    , factoryDiscoveryClass
    , factoryReady
    , square
    , styles
    )

import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Style as S
import Svg.Styled as Svg exposing (Svg)
import Svg.Styled.Attributes as SA
import View.Aria as Aria


type Layout
    = NoBuildingBadge
    | BesideFactoryBadge
    | BesideRefineryBadge


{-| Start one animation on the battlefield so newly rendered badges
inherit the current phase immediately.
-}
clockClass : String
clockClass =
    "fightlines-badge-clock"


blinkOpacity : String
blinkOpacity =
    "var(--fightlines-badge-opacity, 1)"


factoryDiscoveryClass : String
factoryDiscoveryClass =
    "fightlines-factory-discovery"


styles : Html msg
styles =
    H.node "style"
        []
        [ H.text
            ("""
            @keyframes fightlines-badge-blink {
                0%, 100% { --fightlines-badge-opacity: 1; }
                50% { --fightlines-badge-opacity: 0; }
            }
            @keyframes fightlines-factory-discovery {
                0%, 25%, 100% { opacity: 1; }
                65%, 75% { opacity: 0; }
            }
            @media (prefers-reduced-motion: no-preference) {
                .""" ++ clockClass ++ """ {
                    animation: fightlines-badge-blink 2s step-end infinite;
                }
                .""" ++ factoryDiscoveryClass ++ """ {
                    animation: fightlines-factory-discovery 2.4s ease-in-out infinite;
                }
            }
        """)
        ]


blinking : List (Svg msg) -> Svg msg
blinking badges =
    Svg.g
        [ SA.opacity blinkOpacity
        , SA.pointerEvents "none"
        , Aria.hidden True
        ]
        badges


square : String -> { color : String, opacity : String } -> Svg msg
square background border =
    Svg.rect
        [ SA.x "0.6"
        , SA.y "0.6"
        , SA.width "22.8"
        , SA.height "22.8"
        , SA.fill background
        , SA.stroke border.color
        , SA.strokeOpacity border.opacity
        , SA.strokeWidth "1.2"
        ]
        []


factoryReady : Svg msg
factoryReady =
    blinking
        [ Svg.svg
            [ A.attribute "data-factory-ready" ""
            , SA.x "10.96"
            , SA.y "0.64"
            , SA.width "4.4"
            , SA.height "4.4"
            , SA.viewBox "0 0 24 24"
            ]
            [ Svg.rect
                [ SA.x "1"
                , SA.y "1"
                , SA.width "22"
                , SA.height "22"
                , SA.fill S.green1Str
                , SA.stroke S.gray0Str
                , SA.strokeWidth "2"
                ]
                []
            , Svg.path
                [ SA.d "M4 10V8.5L5.6 8Q6.3 3 12 3Q17.7 3 18.4 8L20 8.5V10ZM8 11.4H16Q15.6 14.3 14 15C18 15.6 20 17 20 21H4C4 17 6 15.6 10 15Q8.4 14.3 8 11.4Z"
                , SA.fill S.gray0Str
                ]
                []
            ]
        ]
