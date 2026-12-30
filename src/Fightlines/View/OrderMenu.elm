module Fightlines.View.OrderMenu exposing
    ( Choices
    , Msg(..)
    , embedded
    , keyCommands
    , optionHtmlId
    , toHtml
    )

import Css
import Game.Camera as Camera exposing (Camera)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Map as Map exposing (Map)
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Location as Location
import Game.UnitId
    exposing
        ( UnitId
        )
import Game.UnitOrder as Order exposing (Choice, MenuOption(..), Order)
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Html.Styled.Lazy as Lazy
import Json.Decode as Decode exposing (Decoder)
import KeyCmd exposing (KeyCmd)
import Point exposing (Point)
import Style as S
import View.Aria as Aria
import View.Button as Button
import View.CardHeader as CardHeader
import View.InfoMarker as InfoMarker
import View.Layout as Layout exposing (Layout)


type alias Choices =
    { unit : Unit
    , orders : List Choice
    }


type Msg
    = InfoClicked
    | CancelClicked
    | OrderFocused MenuOption
    | OrderPicked UnitId Order
    | ArrowedUpOrderMenu MenuOption
    | ArrowedDownOrderMenu MenuOption


keyCommands : Choices -> KeyCmd Msg
keyCommands choices =
    let
        orderKey : Order -> KeyCmd Msg
        orderKey order =
            KeyCmd.fromKeys [ Order.shortcut order ] (OrderPicked choices.unit.id order)
    in
    Order.enabledOrders choices.orders
        |> List.map orderKey
        |> KeyCmd.batch


toHtml :
    Camera.Projection
    -> Map
    -> Camera
    -> Coordinate
    -> Choices
    -> Html Msg
toHtml projection map camera position choices =
    Lazy.lazy6 ordersView
        projection
        map
        camera.offset
        camera.zoom
        position
        choices


{-| Order choices inside the mobile task rail, without a map anchor.
-}
embedded : Choices -> Html Msg
embedded choices =
    H.section
        [ Aria.label "unit orders"
        , A.css
            [ S.col
            , S.g2
            ]
        ]
        (List.map
            (orderButton Layout.Mobile choices.unit)
            choices.orders
        )


ordersView :
    Camera.Projection
    -> Map
    -> Point
    -> Float
    -> Coordinate
    -> Choices
    -> Html Msg
ordersView projection map offset zoom position choices =
    let
        camera : Camera
        camera =
            { offset = offset, zoom = zoom }

        opensLeft : Bool
        opensLeft =
            position.x >= map.width // 2

        horizontalEdge : Int
        horizontalEdge =
            if opensLeft then
                position.x

            else
                position.x + 1

        menuAnchor : { x : String, y : String }
        menuAnchor =
            Camera.anchor projection
                map
                camera
                { x = toFloat horizontalEdge
                , y = toFloat position.y + 0.5
                }

        horizontalOffset : String
        horizontalOffset =
            if opensLeft then
                "calc(-100% - 0.25rem)"

            else
                "0.25rem"

        translation : String
        translation =
            "translate("
                ++ constrainedOffset "100cqw" menuAnchor.x horizontalOffset
                ++ ", "
                ++ constrainedOffset "100cqh" menuAnchor.y "-3rem"
                ++ ")"

        constrainedOffset : String -> String -> String -> String
        constrainedOffset viewportSize origin preferred =
            -- Transform percentages measure the menu itself, including wrapped content.
            "clamp(calc(0.5rem - "
                ++ origin
                ++ "), "
                ++ preferred
                ++ ", calc("
                ++ viewportSize
                ++ " - "
                ++ origin
                ++ " - 100% - 0.5rem))"
    in
    H.section
        [ Aria.label "unit orders"
        , A.css
            [ S.absolute
            , S.leftValue menuAnchor.x
            , S.topValue menuAnchor.y
            , S.z4
            , S.w52
            , S.maxWContainerInset4
            , S.maxHContainerInset4
            , S.overflowAuto
            , S.transformOriginTopLeft
            , S.transform translation
            , S.bgGray1
            , S.textGray4
            , S.outdent
            , S.shadowMenu
            , S.p2px
            , S.defaultCursor
            , S.col
            , S.g1
            , S.compactViewport
                [ S.left0
                , S.topAuto
                , S.bottom0
                , S.wFull
                , S.maxWFull
                , Css.property "max-height" "calc(100% - 3.5rem)"
                , S.transformNone
                ]
            ]
        ]
        [ CardHeader.simple "orders"
            |> CardHeader.withActions
                [ infoButton
                , closeButton
                ]
            |> CardHeader.toHtml
        , H.div
            [ Aria.role Aria.Group
            , Aria.label "choose an order"
            , A.css
                [ S.col
                , S.shrink0
                , S.compactViewport
                    [ S.grid
                    , S.gridColumns "repeat(2, minmax(0, 1fr))"
                    ]
                ]
            ]
            (List.map (orderButton Layout.Desktop choices.unit) choices.orders)
        , cancelRow
        ]


infoButton : Html Msg
infoButton =
    H.button
        [ A.type_ "button"
        , Aria.label "about orders"
        , A.title "about orders"
        , A.attribute "aria-haspopup" "dialog"
        , Ev.onClick InfoClicked
        , A.css
            [ S.batch headerButtonStyles
            , S.bgTransparent
            , S.textGray0
            , S.hover
                [ S.textGray1 ]
            ]
        ]
        [ InfoMarker.toHtml ]


closeButton : Html Msg
closeButton =
    Button.secondary "×" CancelClicked
        |> Button.iconOnly "close order menu"
        |> Button.toHtml


headerButtonStyles : List Css.Style
headerButtonStyles =
    [ S.row
    , S.itemsCenter
    , S.justifyCenter
    , S.shrink0
    , S.w6
    , S.coarsePointer
        [ S.w11
        ]
    , S.belowWidth 767
        [ S.w11
        , S.minH11
        ]
    , S.p0
    , S.borderTransparent
    , S.pointerCursor
    ]


orderHtmlId : Order -> String
orderHtmlId order =
    "unit-order-"
        ++ Order.assetName order
        ++ "-"
        ++ String.replace " " "-" (Order.label order)


optionHtmlId : MenuOption -> String
optionHtmlId option =
    case option of
        OrderOption order ->
            orderHtmlId order

        CancelOption ->
            "unit-order-cancel"


cancelRow : Html Msg
cancelRow =
    H.button
        [ A.id (optionHtmlId CancelOption)
        , A.type_ "button"
        , Ev.onClick CancelClicked
        , Ev.onFocus (OrderFocused CancelOption)
        , Ev.custom "keydown" (navigationDecoder CancelOption)
        , A.attribute "aria-keyshortcuts" "Escape"
        , A.css orderRowStyles
        ]
        [ H.span
            [ Aria.hidden True
            , A.css
                [ S.shrink0
                , S.w7p5
                , S.h7p5
                ]
            ]
            []
        , H.text "cancel (esc)"
        ]


orderButton : Layout -> Unit -> Choice -> Html Msg
orderButton layout unit { order, availability } =
    let
        enabled : Bool
        enabled =
            availability == Order.Enabled

        label : String
        label =
            Order.label order

        shortcut : String
        shortcut =
            Order.shortcut order

        buttonLabel : String
        buttonLabel =
            case layout of
                Layout.Desktop ->
                    label ++ " (" ++ shortcut ++ ")"

                Layout.Mobile ->
                    label

        shortcutAttributes : List (H.Attribute Msg)
        shortcutAttributes =
            case layout of
                Layout.Desktop ->
                    [ A.attribute "aria-keyshortcuts" shortcut ]

                Layout.Mobile ->
                    []

        title : String
        title =
            if enabled then
                label

            else if availability == Order.NoMoveDestination then
                "no destination reachable with the available fuel"

            else if availability == Order.NoAttackDestination then
                "your square is reserved and no other attack destination is reachable"

            else if Order.blockedByFuel unit order then
                "out of fuel"

            else if order == Order.Sabotage then
                "requires infantry or a tank already on an intact building and enough supplies for upkeep"

            else if order == Order.DigIn then
                "requires stationary, unentrenched infantry away from roads, depots, fortresses, and building wreckage, with "
                    ++ String.fromInt unit.combatRules.digInCost
                    ++ " supplies plus upkeep"

            else if order == Order.IndirectFire then
                "not enough supplies for readiness and one shell"

            else if order == Order.StandGround then
                "not enough supplies to stand ground"

            else if order == Order.Ambush then
                case unit.location of
                    Location.Dismounting _ ->
                        "cannot ambush on the turn you unload"

                    _ ->
                        "not enough supplies to maintain ambush readiness"

            else if order == Order.AttackMove then
                "not enough supplies for readiness and one shot"

            else
                "not available yet"

        styles : List Css.Style
        styles =
            if enabled then
                orderRowStyles

            else
                orderRowStyles ++ [ S.opacity 0.45, S.notAllowedCursor ]

        attributes : List (H.Attribute Msg)
        attributes =
            [ A.id (orderHtmlId order)
            , A.type_ "button"
            , A.disabled (not enabled)
            , A.title title
            , Ev.onClick (OrderPicked unit.id order)
            , Ev.onFocus (OrderFocused (OrderOption order))
            , Ev.custom "keydown" (navigationDecoder (OrderOption order))
            , A.css styles
            ]
    in
    H.button
        (attributes ++ shortcutAttributes)
        [ orderIcon order
        , H.text buttonLabel
        ]


navigationDecoder : MenuOption -> Decoder { message : Msg, stopPropagation : Bool, preventDefault : Bool }
navigationDecoder current =
    let
        fromKey : String -> Decoder { message : Msg, stopPropagation : Bool, preventDefault : Bool }
        fromKey key =
            let
                stopAll : Msg -> Decoder { message : Msg, stopPropagation : Bool, preventDefault : Bool }
                stopAll msg =
                    Decode.succeed
                        { message = msg
                        , stopPropagation = True
                        , preventDefault = True
                        }
            in
            case key of
                "ArrowDown" ->
                    stopAll <| ArrowedDownOrderMenu current

                "ArrowRight" ->
                    stopAll <| ArrowedDownOrderMenu current

                "ArrowLeft" ->
                    stopAll <| ArrowedUpOrderMenu current

                "ArrowUp" ->
                    stopAll <| ArrowedUpOrderMenu current

                _ ->
                    Decode.fail "not order navigation"
    in
    Decode.field "key" Decode.string
        |> Decode.andThen fromKey


orderRowStyles : List Css.Style
orderRowStyles =
    [ S.row
    , S.shrink0
    , S.itemsCenter
    , S.g2
    , S.p2
    , S.coarsePointer
        [ S.minH11
        ]
    , S.wFull
    , S.textLeft
    , S.borderTransparent
    , S.bgGray1
    , S.textGray5
    , S.pointerCursor
    , S.hover
        [ S.outdent
        , S.bgGray2
        , S.textYellow5
        ]
    , S.focusVisible
        [ S.outdent
        , S.textYellow5
        ]
    , S.active
        [ S.indent
        ]
    ]


orderIcon : Order -> Html msg
orderIcon order =
    H.img
        [ A.src (Order.image order)
        , A.alt ""
        , A.css
            [ S.shrink0
            , S.w7p5
            , S.h7p5
            , S.objectContain
            , S.imageRenderingAuto
            ]
        ]
        []
