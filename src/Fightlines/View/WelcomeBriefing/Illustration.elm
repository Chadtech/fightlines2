module Fightlines.View.WelcomeBriefing.Illustration exposing
    ( Icon(..)
    , pair
    , portrait
    , supplyLine
    )

import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.MapTheme as MapTheme exposing (MapTheme)
import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind exposing (ResourceKind)
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Game.Building as Building
import Game.Supply as Supply
import Game.Terrain as Terrain
import Game.View.TerrainTile as TerrainTile
import Game.View.UnitDeath as UnitDeath
import Game.View.UnitSprite as UnitSprite
import Html.Styled exposing (Html)
import Html.Styled.Attributes as A
import Style as S
import Svg.Styled as Svg exposing (Svg)
import Svg.Styled.Attributes as SA
import View.Aria as Aria



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type Icon
    = Building BuildingKind
    | Unit UnitKind
    | Cargo ResourceKind
    | Skull



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


image : String -> Svg msg
image path =
    Svg.image
        [ SA.width "16"
        , SA.height "16"
        , SA.xlinkHref path
        ]
        []


icon : PlayerNumber -> Icon -> Svg msg
icon player subject =
    case subject of
        Building kind ->
            Building.intactImage { kind = kind, owner = Just player }
                |> image

        Unit kind ->
            UnitSprite.portraitToSvg
                { kind = kind
                , playerNumber = player
                , spriteFacing = SpriteFacing.Right
                , entrenchment = Entrenchment.Exposed
                }

        Cargo resource ->
            image (Supply.cargoImage resource)

        Skull ->
            image UnitDeath.imagePath


{-| Place a square of battlefield art in illustration coordinates.
-}
square : { x : Int, y : Int, size : Int } -> Svg msg -> Svg msg
square position art =
    let
        size : String
        size =
            String.fromInt position.size
    in
    Svg.svg
        [ SA.x (String.fromInt position.x)
        , SA.y (String.fromInt position.y)
        , SA.width size
        , SA.height size
        , SA.viewBox "0 0 16 16"
        ]
        [ art ]


background : MapTheme -> Svg msg
background theme =
    let
        plain : Svg msg
        plain =
            TerrainTile.toSvg { theme = theme, terrain = Terrain.Plain }

        ground : Int -> Svg msg
        ground x =
            square { x = x, y = 0, size = 168 } plain

        trees : List (Svg msg)
        trees =
            case theme of
                MapTheme.GreenForest ->
                    let
                        forest : Svg msg
                        forest =
                            TerrainTile.toSvg { theme = theme, terrain = Terrain.Forest }
                    in
                    [ square { x = -65, y = -57, size = 124 } forest
                    , square { x = 622, y = 8, size = 142 } forest
                    ]

                _ ->
                    []
    in
    Svg.svg
        [ SA.viewBox "0 0 672 136"
        , SA.preserveAspectRatio "xMidYMid slice"
        ]
        [ Svg.g [] (List.map ground [ 0, 168, 336, 504 ])
        , Svg.g [] trees
        , Svg.rect
            [ SA.width "100%"
            , SA.height "100%"
            , SA.fill S.gray0Str
            , SA.fillOpacity "0.36"
            ]
            []
        ]


arrow : String -> Svg msg
arrow x =
    Svg.svg
        [ SA.x x
        , SA.width "10%"
        , SA.viewBox "0 0 72 26"
        , SA.fill S.yellow5Str
        , A.css [ S.filter ("drop-shadow(0 2px 1px " ++ S.gray0Str ++ ")") ]
        ]
        [ Svg.path
            [ SA.d "M0 13H54"
            , SA.stroke S.yellow5Str
            , SA.strokeWidth "4"
            , SA.strokeDasharray "8 5"
            ]
            []
        , Svg.path [ SA.d "M50 2L72 13 50 24 55 13Z" ] []
        ]


{-| Highlight the crate's square and its four neighbors. The right-hand
square shows an infantry unit drawing supplies.
-}
reach : MapTheme -> PlayerNumber -> Svg msg
reach theme player =
    let
        cell : Int -> Svg msg
        cell index =
            let
                inReach : Bool
                inReach =
                    List.member index [ 1, 3, 4, 5, 7 ]

                border : String
                border =
                    if inReach then
                        S.yellow5Str

                    else
                        S.gray0Str

                shade : String
                shade =
                    if inReach then
                        "0.12"

                    else
                        "0.65"
            in
            square
                { x = modBy 3 index * 42
                , y = (index // 3) * 42
                , size = 41
                }
                (Svg.g []
                    [ TerrainTile.toSvg { theme = theme, terrain = Terrain.Plain }
                    , Svg.rect
                        [ SA.width "16"
                        , SA.height "16"
                        , SA.stroke border
                        , SA.strokeWidth "1"
                        , SA.fill S.gray0Str
                        , SA.fillOpacity shade
                        ]
                        []
                    ]
                )
    in
    Svg.g
        [ SA.transform "translate(49 5)" ]
        [ Svg.rect
            [ SA.width "126"
            , SA.height "126"
            , SA.fill S.gray0Str
            ]
            []
        , Svg.g [] (List.map cell (List.range 0 8))
        , square { x = 44, y = 44, size = 37 }
            (icon player (Cargo ResourceKind.Supply))
        , square { x = 82, y = 40, size = 45 }
            (icon player (Unit UnitKind.Infantry))
        ]


{-| Keep the label readable even when the truck shrinks on short screens.
-}
readyTurn : Int -> Svg msg
readyTurn turn =
    Svg.g
        [ SA.transform "translate(19 -26)" ]
        [ Svg.rect
            [ SA.x "50%"
            , SA.y "100%"
            , SA.width "66"
            , SA.height "21"
            , SA.fill S.nightwood3Str
            , SA.stroke S.yellow5Str
            ]
            []
        , Svg.text_
            [ SA.x "50%"
            , SA.y "100%"
            , SA.dx "33"
            , SA.dy "15"
            , SA.textAnchor "middle"
            , SA.fill S.yellow5Str
            ]
            [ Svg.text ("turn " ++ String.fromInt turn) ]
        ]



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


portrait : PlayerNumber -> Icon -> Html msg
portrait player subject =
    Svg.svg
        [ SA.viewBox "0 0 16 16"
        , SA.width "100%"
        , SA.height "100%"
        , Aria.hidden True
        ]
        [ icon player subject ]


pair : PlayerNumber -> BuildingKind -> Icon -> Html msg
pair player building foreground =
    let
        frontSize : Int
        frontSize =
            case foreground of
                Building _ ->
                    52

                _ ->
                    36
    in
    Svg.svg
        [ SA.viewBox "0 0 76 76"
        , Aria.hidden True
        , A.css
            [ S.w20
            , S.shrink0
            , S.belowWidth 640 [ S.w16 ]
            ]
        ]
        [ square { x = -6, y = -4, size = 76 }
            (icon player (Building building))
        , square
            { x = 76 - frontSize
            , y = 76 - frontSize
            , size = frontSize
            }
            (icon player foreground)
        ]


supplyLine :
    { player : PlayerNumber
    , theme : MapTheme
    , source : BuildingKind
    , readyOn : Maybe Int
    }
    -> Html msg
supplyLine line =
    let
        crate : Svg msg
        crate =
            icon line.player (Cargo ResourceKind.Supply)

        ready : String
        ready =
            case line.readyOn of
                Just turnNumber ->
                    " truck ready on turn " ++ String.fromInt turnNumber ++ "."

                Nothing ->
                    ""

        message : String
        message =
            "load crates at a "
                ++ Building.kindLabel line.source
                ++ " and deliver them by truck. supplies reach the same square and the four sides."
                ++ ready

        turn : Svg msg
        turn =
            line.readyOn
                |> Maybe.map readyTurn
                |> Maybe.withDefault (Svg.text "")

        -- Keep each picture above its own column as the strip gets shorter.
        column : String -> List (Svg msg) -> Svg msg
        column x =
            Svg.svg
                [ SA.x x
                , SA.width "33.333%"
                , SA.viewBox "0 0 224 136"
                ]
    in
    Svg.svg
        [ Aria.role Aria.Image
        , Aria.label message
        , A.css
            [ S.block
            , S.wFull
            , S.aspectRatio { width = 672, height = 136 }
            , S.shortLandscape
                [ S.h20
                , S.belowHeight 359 [ S.h16 ]
                ]
            , S.bgNightwood3
            , S.indentStrong
            ]
        ]
        [ background line.theme
        , column "0%"
            [ square { x = 34, y = 0, size = 136 }
                (icon line.player (Building line.source))
            , square { x = 119, y = 74, size = 58 } crate
            ]
        , arrow "28.333%"
        , column "33.333%"
            [ square { x = 45, y = 1, size = 134 }
                (icon line.player (Unit UnitKind.Truck))
            , square { x = 43, y = 82, size = 49 } crate
            ]
        , arrow "61.667%"
        , column "66.667%" [ reach line.theme line.player ]
        , turn
        ]
