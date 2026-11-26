module Game.View.CombatFacing exposing
    ( Cue
    , Timing(..)
    , label
    , layers
    )

import Api.Enum.Direction as Direction exposing (Direction)
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Features exposing (CombatFacingStyle(..))
import Game.CombatFacing as CombatFacing exposing (CombatFacing)
import Game.UnitId as UnitId exposing (UnitId)
import Html.Attributes as HA
import Style as S
import Svg exposing (Svg)
import Svg.Attributes as SA
import Svg.Keyed as Keyed
import View.Aria as Aria


type alias Cue =
    { unitId : UnitId
    , player : PlayerNumber
    , facing : CombatFacing
    , timing : Timing
    , transform : String
    , opacity : Float
    }


type Timing
    = Resolving
    | Planned
    | PreviousTurn


label : Cue -> String
label cue =
    let
        facing : String
        facing =
            CombatFacing.label cue.facing
    in
    case cue.timing of
        Resolving ->
            facing

        Planned ->
            "planned " ++ facing

        PreviousTurn ->
            facing ++ " last turn"


layers :
    CombatFacingStyle
    -> List Cue
    -> { wash : Svg msg, edges : Svg msg }
layers style cues =
    let
        attacking : List Cue
        attacking =
            List.filter (.facing >> .attackMove) cues

        wash : Svg msg
        wash =
            if List.isEmpty attacking then
                Svg.text ""

            else
                Svg.g layerAttributes
                    [ washDefinitions
                    , Keyed.node "g" [] (List.map (keyed washCue) attacking)
                    ]
    in
    { wash = wash
    , edges = Keyed.node "g" layerAttributes (List.map (keyed (edgeCue style)) cues)
    }


layerAttributes : List (Svg.Attribute msg)
layerAttributes =
    [ SA.pointerEvents "none"
    , Aria.svgHidden True
    ]


keyed : (Cue -> Svg msg) -> Cue -> ( String, Svg msg )
keyed render cue =
    ( UnitId.toString cue.unitId
    , render cue
    )


cueAttributes : Cue -> List (Svg.Attribute msg)
cueAttributes cue =
    [ SA.transform cue.transform
    , SA.opacity (String.fromFloat cue.opacity)
    ]


edgeCue : CombatFacingStyle -> Cue -> Svg msg
edgeCue style cue =
    let
        facing : CombatFacing
        facing =
            cue.facing

        color : String
        color =
            teamColor cue.player

        isChevron : Bool
        isChevron =
            facing.attackMove && (List.length facing.directions == 1)

        outlined : Bool
        outlined =
            (style == Outlined) && facing.attackMove

        appearance :
            { chevron : String
            , corner : String
            , strokeWidth : String
            , lineCap : String
            }
        appearance =
            if outlined then
                { chevron = "M 1.15 .7 L 8 -2.1 L 14.85 .7"
                , corner = "7.8,.25 17.35,-1.35 15.75,8.2"
                , strokeWidth = ".9"
                , lineCap = "round"
                }

            else
                { chevron = "M .64 .55 L 8 -.9 L 15.36 .55"
                , corner = "8,0 16,0 16,8"
                , strokeWidth = ".6"
                , lineCap = "butt"
                }

        path : String
        path =
            if isChevron then
                appearance.chevron

            else
                "M .2 .2 H 15.8"

        edge : Direction -> Svg msg
        edge direction =
            Svg.path
                [ SA.transform (rotation direction)
                , SA.d path
                ]
                []

        markers : List (Svg msg)
        markers =
            case diagonalCorner facing of
                Just direction ->
                    [ Svg.polyline
                        [ SA.transform (rotation direction)
                        , SA.points appearance.corner
                        ]
                        []
                    ]

                Nothing ->
                    List.map edge facing.directions

        outline : List (Svg msg)
        outline =
            if outlined then
                [ Svg.g
                    [ SA.stroke S.gray0Str
                    , SA.strokeWidth "1.77"
                    ]
                    markers
                ]

            else
                []

        action : String
        action =
            if facing.attackMove then
                "attack move"

            else
                "stand ground"
    in
    Svg.g
        (cueAttributes cue)
        [ Svg.g
            [ SA.fill "none"
            , SA.stroke color
            , SA.strokeWidth appearance.strokeWidth
            , SA.strokeLinecap appearance.lineCap
            , SA.strokeLinejoin "round"
            , HA.attribute "data-combat-facing" action
            ]
            (outline ++ markers)
        ]


{-| The corner between a side and its clockwise neighbor. A route can
approach that corner in either order.
-}
diagonalCorner : CombatFacing -> Maybe Direction
diagonalCorner facing =
    case ( facing.attackMove, facing.directions ) of
        ( True, [ first, second ] ) ->
            case modBy 360 (degrees second - degrees first) of
                90 ->
                    Just first

                270 ->
                    Just second

                _ ->
                    Nothing

        _ ->
            Nothing


washCue : Cue -> Svg msg
washCue cue =
    let
        fill : String
        fill =
            "url(#" ++ gradientHtmlId cue.player ++ ")"

        forward : Direction -> Svg msg
        forward direction =
            Svg.rect
                [ SA.transform (rotation direction)
                , SA.y "-10"
                , SA.width "16"
                , SA.height "10"
                , SA.fill fill
                , SA.opacity ".23"
                ]
                []
    in
    Svg.g (cueAttributes cue) (List.map forward cue.facing.directions)


rotation : Direction -> String
rotation direction =
    "rotate(" ++ String.fromInt (degrees direction) ++ " 8 8)"


degrees : Direction -> Int
degrees direction =
    case direction of
        Direction.North ->
            0

        Direction.East ->
            90

        Direction.South ->
            180

        Direction.West ->
            270


washDefinitions : Svg msg
washDefinitions =
    let
        gradient : PlayerNumber -> Svg msg
        gradient player =
            Svg.linearGradient
                [ SA.id (gradientHtmlId player)
                , SA.x2 "0%"
                , SA.y1 "100%"
                , SA.y2 "0%"
                ]
                [ Svg.stop
                    [ SA.offset "0%", SA.stopColor (teamColor player) ]
                    []
                , Svg.stop
                    [ SA.offset "100%"
                    , SA.stopColor (teamColor player)
                    , SA.stopOpacity "0"
                    ]
                    []
                ]
    in
    Svg.defs [] (List.map gradient PlayerNumber.list)


gradientHtmlId : PlayerNumber -> String
gradientHtmlId player =
    case player of
        PlayerNumber.Player1 ->
            "fightlines-facing-red-wash"

        PlayerNumber.Player2 ->
            "fightlines-facing-blue-wash"


teamColor : PlayerNumber -> String
teamColor player =
    let
        base : String
        base =
            case player of
                PlayerNumber.Player1 ->
                    S.red1Str

                PlayerNumber.Player2 ->
                    S.blue0Str
    in
    "color-mix(in srgb, " ++ base ++ " 45%, " ++ S.gray5Str ++ ")"
