module Fightlines.View.CargoPicker exposing
    ( Cargo(..)
    , Choice
    , Details
    , Freight
    , Source(..)
    , dialog
    )

import Api.Enum.ResourceKind exposing (ResourceKind)
import Css
import Game.Building as Building
import Game.CargoChoice exposing (CargoChoice)
import Game.FuelReserve as FuelReserve
import Game.Supply as Supply
import Game.Unit as Unit exposing (Unit)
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
    | Refinery FuelReserve.Reservations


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

                Just (Refinery fuel) ->
                    if fuel.available == 0 then
                        "shared fuel reserve · no fuel available"

                    else
                        "shared fuel reserve · "
                            ++ String.fromInt fuel.available
                            ++ " fuel available"

                Nothing ->
                    ""

        notice : Html msg
        notice =
            case details.source of
                Just (Refinery fuel) ->
                    FuelReserve.reservationLabel fuel
                        |> Maybe.withDefault ""
                        |> H.text

                _ ->
                    if List.isEmpty details.choices then
                        H.p [] [ H.text "no cargo available" ]

                    else
                        H.text ""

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

        rows : List CargoRow
        rows =
            List.map cargoRow details.choices

        contents : Html msg
        contents =
            if List.isEmpty rows then
                H.text ""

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
                    (List.indexedMap (rowToHtml events.onCheck rows) rows)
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
        , notice
        , contents
        , footer
        ]
        |> Dialog.reference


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
                    ( H.img
                        [ A.src (Supply.cargoImage freight.kind)
                        , A.alt ""
                        , A.css [ S.block, S.wFull, S.hFull, S.objectContain ]
                        ]
                        []
                    , freightMeter freight
                    )
    in
    [ H.div
        [ A.css
            [ S.w16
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
