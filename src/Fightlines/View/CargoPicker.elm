module Fightlines.View.CargoPicker exposing
    ( Cargo(..)
    , Choice
    , Details
    , Freight
    , Source(..)
    , TruckPreview
    , dialog
    , preloadDialog
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.ResourceKind exposing (ResourceKind)
import Api.Enum.UnitKind as Kind
import Css
import Game.Building as Building
import Game.CargoChoice exposing (CargoChoice)
import Game.Supply as Supply
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Fuel exposing (Fuel)
import Game.UnitKind as UnitKind
import Game.View.UnitSprite as UnitSprite
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Style as S
import Svg.Styled as Svg
import Svg.Styled.Attributes as SA
import View.Aria as Aria
import View.Button as Button
import View.Checkbox as Checkbox
import View.Dialog as Dialog exposing (Dialog)


type Cargo
    = Passenger Unit
    | FreightLoad Freight


type alias Freight =
    { kind : ResourceKind
    , stock : Maybe Supply.Stock
    , onGround : Bool
    }


type Source
    = Depot Building.LoadingSource
    | Refinery Supply.Stock


type alias Details =
    { title : String
    , source : Maybe Source
    , room : Int
    , choices : List Choice
    }


type alias Choice =
    { id : CargoChoice
    , cargo : Cargo
    , checked : Bool
    , enabled : Bool
    }


type alias CargoRow =
    { choice : Choice
    , title : String
    , detail : String
    }


dialog :
    { onCheck : CargoChoice -> Bool -> msg
    , confirm : Maybe msg
    , skip : msg
    , cancel : msg
    }
    -> Details
    -> Dialog msg
dialog events details =
    let
        selected : Int
        selected =
            List.length (List.filter .checked details.choices)

        source : String
        source =
            case details.source of
                Just (Depot depot) ->
                    case depot.stock of
                        Just stock ->
                            "depot · "
                                ++ String.fromInt stock.current
                                ++ " "
                                ++ Supply.resourceLabel depot.kind

                        Nothing ->
                            "depot"

                Just (Refinery stock) ->
                    "refinery · "
                        ++ String.fromInt stock.current
                        ++ " fuel available"

                Nothing ->
                    ""

        footer : Html msg
        footer =
            H.div
                [ A.css [ S.row, S.flexWrap, S.g2, S.shrink0 ] ]
                [ events.confirm
                    |> Maybe.map (Button.primary "load cargo")
                    |> Maybe.withDefault (Button.disabled "load cargo")
                    |> Button.toHtml
                , Button.secondary "proceed without loading" events.skip
                    |> Button.toHtml
                ]
    in
    Dialog.make "truck-cargo-picker"
        details.title
        events.cancel
        [ H.div
            [ A.css [ S.row, S.itemsCenter, S.justifySpaceBetween, S.flexWrap, S.g2 ] ]
            [ H.output
                [ A.attribute "aria-live" "polite"
                , A.css [ S.textGray5, S.tabularNums ]
                ]
                [ H.text
                    (String.fromInt selected
                        ++ " / "
                        ++ String.fromInt details.room
                        ++ " berths selected"
                    )
                ]
            , H.span [ A.css [ S.textGray4 ] ] [ H.text source ]
            ]
        , checklist events.onCheck details.choices
        , footer
        ]
        |> Dialog.reference


checklist : (CargoChoice -> Bool -> msg) -> List Choice -> Html msg
checklist onCheck choices =
    let
        rows : List CargoRow
        rows =
            List.map cargoRow choices
    in
    if List.isEmpty rows then
        H.p [] [ H.text "no cargo available" ]

    else
        H.ul
            [ Aria.label "available cargo"
            , A.css
                [ S.listStyleNone
                , S.m0
                , S.p2
                , S.col
                , S.g2
                , S.indentStrong
                , S.bgNightwood3
                , S.overflowAuto
                , Css.property "max-height" "min(26rem, 53dvh)"
                , Css.property "overscroll-behavior" "contain"
                ]
            ]
            (List.indexedMap (rowToHtml onCheck rows) rows)


type alias TruckPreview =
    { truck : Unit
    , fuel : Fuel
    , road : Int
    , other : Int
    , available : Int
    , remaining : Int
    }


{-| Put the preview beside the checklist before a stacked
preview leaves too little room for a full cargo row.
-}
compactPreload : List Css.Style -> Css.Style
compactPreload =
    S.belowHeight 620


preloadDialog :
    { onCheck : CargoChoice -> Bool -> msg
    , confirm : msg
    , cancel : msg
    }
    -> TruckPreview
    -> Details
    -> Dialog msg
preloadDialog events preview details =
    let
        selected : List Cargo
        selected =
            List.filter .checked details.choices |> List.map .cargo

        action : String
        action =
            if List.isEmpty selected then
                "deploy empty"

            else
                "choose deployment square"

        counter : String
        counter =
            String.fromInt (List.length selected) ++ " / " ++ String.fromInt details.room ++ " berths filled"
    in
    Dialog.make "factory-truck-cargo"
        details.title
        events.cancel
        [ H.div
            [ A.css
                [ S.col
                , S.minH0
                , S.g2

                -- Keep the actions in view when the cargo list scrolls.
                , Css.property "max-height" "calc(100dvh - 10rem)"
                , compactPreload
                    [ Css.property "max-height" "none"
                    , S.grid
                    , S.gridColumns "minmax(0, 2fr) minmax(0, 3fr)"
                    , S.gridRows "minmax(0, 1fr)"
                    ]
                ]
            ]
            [ truckPreview preview selected
            , H.div
                [ A.css [ S.col, S.minH0, S.g1 ] ]
                [ H.div
                    [ A.css [ S.row, S.itemsCenter, S.flexWrap, S.justifySpaceBetween, S.g1 ] ]
                    [ H.span [ A.css [ S.textGray5 ] ] [ H.text "factory cargo" ]
                    , H.output
                        [ A.attribute "aria-live" "polite"
                        , A.css [ S.textYellow5 ]
                        ]
                        [ H.text counter ]
                    ]
                , checklist events.onCheck details.choices
                ]
            ]
        , H.div
            [ A.css [ S.row, S.flexWrap, S.g2, S.justifySpaceBetween, S.shrink0 ] ]
            [ Button.secondary "back to factory" events.cancel |> Button.toHtml
            , Button.primary action events.confirm |> Button.toHtml
            ]
        ]
        |> Dialog.reference


truckPreview : TruckPreview -> List Cargo -> Html msg
truckPreview preview selected =
    let
        line : String -> String -> Html msg
        line label value =
            H.div
                [ A.css [ S.row, S.justifySpaceBetween, S.flexWrap, S.columnGap1p5 ] ]
                [ H.span [ A.css [ S.textGray5 ] ] [ H.text label ]
                , H.span [] [ H.text value ]
                ]

        tank : String
        tank =
            String.fromInt preview.fuel.current ++ " / " ++ String.fromInt preview.fuel.maximum

        rate : String
        rate =
            String.fromInt preview.road ++ " road · " ++ String.fromInt preview.other ++ " other"

        stock : String
        stock =
            String.fromInt preview.remaining ++ " of " ++ String.fromInt preview.available

        fill : Float
        fill =
            100 * toFloat preview.fuel.current / toFloat preview.fuel.maximum

        refinery : String
        refinery =
            Building.intactImage { kind = BuildingKind.Refinery, owner = Just preview.truck.playerNumber }
    in
    H.div
        [ A.css
            [ S.grid
            , S.gridColumns "minmax(0, 1.2fr) minmax(16.5rem, 1fr)"
            , S.g3
            , S.shrink0
            , S.belowWidth 620 [ S.col, S.g1 ]
            , compactPreload
                [ S.col
                , S.g1
                , S.minH0
                , S.overflowAuto
                ]
            ]
        ]
        [ loadingYard preview.truck selected
        , H.div
            [ A.css
                [ S.col
                , S.g1
                , S.justifySpaceBetween
                , S.shrink0
                , S.tabularNums
                , compactPreload [ Css.lineHeight (Css.num 1.15) ]
                ]
            ]
            [ H.div
                []
                [ line "truck fuel" tank
                , H.div [ A.css [ S.bgNightwood0, S.h2 ] ]
                    [ H.div [ A.css [ S.bgGreen1, S.hFull, S.widthPct fill ] ] [] ]
                ]
            , line "fuel per tile" rate
            , H.div
                [ A.css [ S.row, S.itemsCenter, S.g2 ] ]
                [ H.img
                    [ A.src refinery
                    , A.alt ""
                    , A.css
                        [ S.w12
                        , S.h12
                        , compactPreload [ S.displayNone ]
                        , S.belowWidth 620 [ S.displayNone ]
                        ]
                    ]
                    []
                , H.div [ A.css [ S.flex1 ] ] [ line "refinery fuel left" stock ]
                ]
            ]
        ]


loadingYard : Unit -> List Cargo -> Html msg
loadingYard truck selected =
    let
        sprite : Float -> Int -> Html msg -> Html msg
        sprite width ratio art =
            H.div
                [ A.css
                    [ S.widthPct width
                    , S.maxHFull
                    , S.aspectRatio { width = ratio, height = 16 }
                    ]
                ]
                [ art ]

        cargoArt : Cargo -> Html msg
        cargoArt cargo =
            case cargo of
                Passenger unit ->
                    if unit.kind == Kind.FieldGun then
                        sprite 47 40 (portrait unit)

                    else
                        sprite 20 16 (portrait unit)

                FreightLoad freight ->
                    sprite 17 16 (freightImage freight)

        images : List (Html msg)
        images =
            List.map cargoArt selected ++ [ sprite 32 16 (portrait truck) ]
    in
    H.div
        [ A.css
            [ S.row
            , S.itemsEnd
            , S.justifyEnd
            , S.indentStrong
            , S.aspectRatio { width = 5, height = 2 }
            , S.wFull
            , S.shrink0
            , S.p2
            , compactPreload
                [ Css.flexShrink (Css.num 1)
                , S.minH0
                ]
            , S.belowHeight 310 [ S.p1 ]
            , Css.backgroundImage (Css.url "assets/combat-backdrops-anime-v1/depot.png")
            , Css.backgroundSize Css.cover
            , Css.property "background-position" "center 16%"
            ]
        , Aria.hidden True
        ]
        images


freightImage : Freight -> Html msg
freightImage freight =
    H.img
        [ A.src (Supply.cargoImage freight.kind)
        , A.alt ""
        , A.css [ S.block, S.wFull, S.hFull, S.objectContain ]
        ]
        []


cargoRow : Choice -> CargoRow
cargoRow choice =
    case choice.cargo of
        Passenger unit ->
            { choice = choice
            , title = UnitKind.label unit.kind
            , detail = "ready to board"
            }

        FreightLoad freight ->
            let
                name : String
                name =
                    Supply.cargoLabel freight.kind

                title : String
                title =
                    if freight.onGround then
                        name ++ " on ground"

                    else
                        name
            in
            { choice = choice
            , title = title
            , detail = stockLabel freight
            }


stockLabel : Freight -> String
stockLabel freight =
    case freight.stock of
        Just stock ->
            String.fromInt stock.current
                ++ " / "
                ++ String.fromInt stock.maximum
                ++ " "
                ++ Supply.resourceLabel freight.kind

        Nothing ->
            "stock outside sight"


rowToHtml :
    (CargoChoice -> Bool -> msg)
    -> List CargoRow
    -> Int
    -> CargoRow
    -> Html msg
rowToHtml onCheck rows index item =
    let
        choice : Choice
        choice =
            item.choice

        sameDescription : CargoRow -> Bool
        sameDescription other =
            (other.choice.id /= choice.id)
                && (other.title == item.title)
                && (other.detail == item.detail)

        name : String
        name =
            item.title ++ ", " ++ item.detail

        label : String
        label =
            if List.any sameDescription rows then
                name ++ ", cargo " ++ String.fromInt (index + 1)

            else
                name
    in
    H.li
        [ A.css
            [ S.bgGray2
            , S.outdent
            , S.p2
            , S.when choice.checked [ S.bgYellow1, S.borderYellow5 ]
            ]
        ]
        [ Checkbox.new
            { label = label
            , checked = choice.checked
            , onCheck = onCheck choice.id
            }
            |> Checkbox.disabled (not choice.enabled)
            |> Checkbox.toHtml (description item)
        ]


description : CargoRow -> List (Html msg)
description item =
    let
        ( illustration, meter ) =
            case item.choice.cargo of
                Passenger unit ->
                    ( portrait unit
                    , H.text ""
                    )

                FreightLoad freight ->
                    ( freightImage freight
                    , freightMeter freight
                    )

        width : Css.Style
        width =
            case item.choice.cargo of
                Passenger unit ->
                    if unit.kind == Kind.FieldGun then
                        S.batch [ S.w36, Css.maxWidth (Css.pct 44) ]

                    else
                        S.w16

                FreightLoad _ ->
                    S.w16
    in
    [ H.div
        [ A.css
            [ width
            , S.h16
            , S.bgNightwood3
            , S.indentStrong
            , S.shrink0
            , S.p1
            ]
        ]
        [ illustration ]
    , H.div
        [ A.css [ S.col, S.g1, S.minW0, S.flex1 ] ]
        [ H.span [ A.css [ S.textGray5 ] ] [ H.text item.title ]
        , H.span
            [ A.css [ S.textGray4, S.tabularNums ] ]
            [ H.text item.detail ]
        , meter
        ]
    ]


portrait : Unit -> Html msg
portrait unit =
    let
        appearance : UnitSprite.Appearance
        appearance =
            UnitSprite.appearance unit
    in
    Svg.svg
        [ SA.viewBox
            ("0 0 " ++ String.fromFloat (UnitSprite.portraitWidth appearance) ++ " 16")
        , SA.css [ S.wFull, S.hFull ]
        , Aria.hidden True
        ]
        [ UnitSprite.portraitToSvg appearance ]


freightMeter : Freight -> Html msg
freightMeter freight =
    case freight.stock of
        Just stock ->
            let
                fills : Float
                fills =
                    clamp 0 100 (100 * toFloat stock.current / toFloat stock.maximum)
            in
            H.div
                [ Aria.role Aria.Meter
                , Aria.label (Supply.resourceLabel freight.kind)
                , Aria.valueMin 0
                , Aria.valueMax stock.maximum
                , Aria.valueNow stock.current
                , A.css [ S.bgNightwood0, S.h1 ]
                ]
                [ H.div
                    [ A.css [ S.bgYellow4, S.hFull, S.widthPct fills ] ]
                    []
                ]

        Nothing ->
            H.text ""
