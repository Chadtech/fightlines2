module Game.View.UnitCargo exposing
    ( freightExitGlyph
    , freightToSvg
    , styles
    , toSvg
    )

import Api.Enum.ResourceKind as Kind exposing (ResourceKind)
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
            @keyframes fightlines-unit-cargo-pulse {
                0%, 20%, 100% { opacity: 1; }
                50%, 70% { opacity: 0.65; }
            }
        """
        ]


type CargoKind
    = Passengers
    | SupplyCrates
    | FuelDrums


type Slot
    = LowerLeft
    | BesideCrates
    | LowerRight
    | AboveLowerRight


{-| Cargo is derived from the board's current passenger locations, including
load and unload transitions during playback. Zero means no badge.
-}
toSvg : Int -> Svg msg
toSvg =
    badge LowerRight Passengers


badge : Slot -> CargoKind -> Int -> Svg msg
badge =
    Lazy.lazy3 badgeView


badgeView : Slot -> CargoKind -> Int -> Svg msg
badgeView slot kind count =
    if count <= 0 then
        Svg.text ""

    else
        let
            badgeScale : Float
            badgeScale =
                if slot == AboveLowerRight then
                    1.25

                else
                    1.4

            width : Float
            width =
                if count > 1 then
                    4.8

                else
                    3.52

            countMarker : List (Svg msg)
            countMarker =
                if count > 1 then
                    [ Svg.text_
                        [ SA.x "3.65"
                        , SA.y "2.72"
                        , SA.style "font-size: 2.6px"
                        , SA.textAnchor "middle"
                        ]
                        [ Svg.text (String.fromInt count)
                        ]
                    ]

                else
                    []

            left : Float
            left =
                case slot of
                    LowerLeft ->
                        0.74

                    BesideCrates ->
                        0.74 + 5.4

                    LowerRight ->
                        15.26 - width * badgeScale

                    AboveLowerRight ->
                        15.26 - width * badgeScale

            top : Float
            top =
                if slot == AboveLowerRight then
                    5.68

                else
                    15.26 - 3.52 * badgeScale

            artwork : List (Svg msg)
            artwork =
                badgeArtwork kind width

            content : List (Svg msg)
            content =
                artwork ++ countMarker
        in
        Svg.g
            [ SA.transform
                ("translate("
                    ++ String.fromFloat left
                    ++ " "
                    ++ String.fromFloat top
                    ++ ") scale("
                    ++ String.fromFloat badgeScale
                    ++ ")"
                )
            , SA.fill S.nightwood3Str
            , SA.css
                [ S.animation "fightlines-unit-cargo-pulse 2s ease-in-out infinite"
                , S.reducedMotion
                    [ S.animationNone
                    , S.opaque
                    ]
                ]
            , SA.pointerEvents "none"
            , Aria.hidden True
            ]
            content


badgeArtwork : CargoKind -> Float -> List (Svg msg)
badgeArtwork kind width =
    let
        glyph : List (Svg msg)
        glyph =
            cargoGlyph kind
                { color = S.nightwood3Str
                , width = "0.24"
                }
    in
    Svg.rect
        [ SA.width (String.fromFloat width)
        , SA.height "3.52"
        , SA.fill (cargoColor kind)
        , SA.stroke S.nightwood3Str
        , SA.strokeWidth "0.2"
        ]
        []
        :: glyph


cargoColor : CargoKind -> String
cargoColor kind =
    case kind of
        Passengers ->
            S.yellow5Str

        SupplyCrates ->
            S.blue1Str

        FuelDrums ->
            S.red1Str


cargoGlyph :
    CargoKind
    -> { color : String, width : String }
    -> List (Svg msg)
cargoGlyph kind stroke =
    case kind of
        Passengers ->
            [ Svg.circle
                [ SA.cx "1.76"
                , SA.cy "1.12"
                , SA.r "0.56"
                ]
                []
            , Svg.path
                [ SA.d "M0.64 2.96V2.8a1.12 1.12 0 0 1 2.24 0v0.16Z"
                ]
                []
            ]

        SupplyCrates ->
            [ Svg.path
                [ SA.d "M0.6 0.8H2.92V2.88H0.6ZM0.6 1.38H2.92M1.18 0.8V2.88M2.34 0.8V2.88"
                , SA.fill "none"
                , SA.stroke stroke.color
                , SA.strokeWidth stroke.width
                ]
                []
            ]

        FuelDrums ->
            [ Svg.path
                [ SA.d "M0.8 1.1Q1.76 0.5 2.72 1.1V2.6Q1.76 3.2 0.8 2.6ZM0.8 1.1Q1.76 1.7 2.72 1.1M0.8 1.85H2.72"
                , SA.fill "none"
                , SA.stroke stroke.color
                , SA.strokeWidth stroke.width
                ]
                []
            ]


{-| A freight symbol centered on the caller's marker position.
-}
freightExitGlyph : ResourceKind -> Svg msg
freightExitGlyph kind =
    let
        cargo : CargoKind
        cargo =
            case kind of
                Kind.Supply ->
                    SupplyCrates

                Kind.Fuel ->
                    FuelDrums

        glyph : List (Svg msg)
        glyph =
            cargoGlyph cargo
                { color = cargoColor cargo
                , width = "0.4"
                }
    in
    Svg.g
        []
        [ Svg.rect
            [ SA.x "-1.95"
            , SA.y "-1.8"
            , SA.width "3.9"
            , SA.height "3.6"
            , SA.rx "0.45"
            , SA.fill S.nightwood3Str
            ]
            []
        , Svg.g
            [ SA.transform "scale(1.35) translate(-1.76 -1.76)" ]
            glyph
        ]


{-| Keep both cargo slots clear of the refinery's lower-left counter.
Passengers always take the lower-right corner when present.
-}
freightToSvg :
    BattlefieldBadge.Layout
    -> Int
    -> List Supply.CargoStock
    -> Svg msg
freightToSvg layout passengerCount cargo =
    if List.isEmpty cargo then
        Svg.text ""

    else
        Lazy.lazy3 freightView layout passengerCount cargo


freightView :
    BattlefieldBadge.Layout
    -> Int
    -> List Supply.CargoStock
    -> Svg msg
freightView layout passengerCount cargo =
    let
        count : ResourceKind -> Int
        count kind =
            cargo
                |> List.filter (\stock -> stock.kind == kind)
                |> List.length

        supplies : Int
        supplies =
            count Kind.Supply

        fuel : Int
        fuel =
            count Kind.Fuel

        firstSlot : Slot
        firstSlot =
            if layout /= BattlefieldBadge.BesideRefineryBadge then
                LowerLeft

            else if passengerCount > 0 then
                AboveLowerRight

            else
                LowerRight

        fuelSlot : Slot
        fuelSlot =
            if supplies == 0 then
                firstSlot

            else if layout == BattlefieldBadge.BesideRefineryBadge then
                AboveLowerRight

            else
                BesideCrates
    in
    Svg.g
        [ A.attribute "data-unit-freight" "" ]
        [ badge firstSlot SupplyCrates supplies
        , badge fuelSlot FuelDrums fuel
        ]
