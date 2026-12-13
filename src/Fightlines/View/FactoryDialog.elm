module Fightlines.View.FactoryDialog exposing
    ( DeploymentRow
    , DeploymentStatus(..)
    , Details
    , Msg(..)
    , balanceHtmlId
    , deployButtonHtmlId
    , dialog
    , slotsHtmlId
    )

import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind exposing (UnitKind)
import Css
import Game.Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory as Factory exposing (ProductionSlots)
import Game.Factory.Plan as Plan
import Game.Factory.Price as Price exposing (Price)
import Game.Factory.QueuedUnit exposing (QueuedUnit)
import Game.FuelReserve as FuelReserve
import Game.Supply as Supply
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitKind as UnitKind
import Game.View.UnitSprite as UnitSprite
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Style as S
import Svg.Styled as Svg
import Svg.Styled.Attributes as SA
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.Dialog as Dialog exposing (Dialog)


type Msg
    = Closed
    | Opened
    | BuyClicked Plan.Product
    | RevokePurchaseClicked Int
    | DeployClicked UnitId
    | RevokeDeploymentClicked UnitId


type alias DeploymentRow =
    { unit : QueuedUnit
    , status : DeploymentStatus
    }


type DeploymentStatus
    = Planned Coordinate
    | Ready
    | NeedsFuel Int
    | SquaresBlocked
    | LoadingOntoTruck


type alias Details =
    { player : PlayerNumber
    , cash : Dollars
    , fuel : Maybe FuelReserve.Reservations
    , buildTurns : Int
    , catalog : List Price
    , cratePrice : Dollars
    , crateStock : Int
    , slots : ProductionSlots
    , building : List QueuedUnit
    , purchases : List ( Int, Plan.Purchase )
    , ready : List DeploymentRow
    , editable : Bool
    }


balanceHtmlId : String
balanceHtmlId =
    "factory-available-cash"


slotsHtmlId : String
slotsHtmlId =
    "factory-unit-slots"


deployButtonHtmlId : UnitId -> String
deployButtonHtmlId id =
    "factory-deploy-" ++ UnitId.toString id


readout :
    { label : String
    , value : String
    , focusHtmlId : Maybe String
    }
    -> Html Msg
readout field =
    let
        focus : List (H.Attribute Msg)
        focus =
            case field.focusHtmlId of
                Just htmlId ->
                    [ A.id htmlId
                    , A.tabindex -1
                    ]

                Nothing ->
                    []

        attributes : List (H.Attribute Msg)
        attributes =
            [ A.attribute "aria-label" field.label
            , A.attribute "aria-live" "polite"
            , A.css [ S.textGray5 ]
            ]
    in
    H.div
        [ A.css
            [ S.row
            , S.g2
            ]
        ]
        [ H.span
            []
            [ H.text field.label ]
        , H.output
            (focus ++ attributes)
            [ H.text field.value ]
        ]


dialog : Details -> Dialog Msg
dialog details =
    let
        purchases : List (Html Msg)
        purchases =
            List.map (purchaseRow details) details.purchases

        inProduction : List (Html Msg)
        inProduction =
            List.map (productionRow details.player) details.building

        catalog : List (Html Msg)
        catalog =
            catalogRow details Plan.SupplyCrate details.cratePrice
                :: List.map (\price -> catalogRow details (Plan.UnitProduct price.kind) price.cost) details.catalog

        cash : Html Msg
        cash =
            readout
                { label = "available cash"
                , value = Dollars.label details.cash
                , focusHtmlId = Just balanceHtmlId
                }

        fuel : Int -> Html Msg
        fuel amount =
            readout
                { label = "available fuel"
                , value = String.fromInt amount
                , focusHtmlId = Nothing
                }

        slots : Html Msg
        slots =
            readout
                { label = "unit slots used"
                , value =
                    String.fromInt details.slots.used
                        ++ "/"
                        ++ String.fromInt details.slots.total
                , focusHtmlId = Just slotsHtmlId
                }

        balances : List (Html Msg)
        balances =
            case details.fuel of
                Just reserved ->
                    let
                        summary : Html Msg
                        summary =
                            FuelReserve.reservationLabel reserved
                                |> Maybe.withDefault ""
                                |> H.text
                    in
                    [ cash, fuel reserved.available, slots, summary ]

                Nothing ->
                    [ cash, slots ]
    in
    Dialog.make "factory-dialog"
        "factory"
        Closed
        [ H.div [ A.css [ S.row, S.g4, S.flexWrap, S.shrink0 ] ] balances
        , H.div
            [ A.css
                [ S.minH0
                , S.grid
                , S.gridColumns "minmax(0, 1fr) minmax(0, 1.12fr) minmax(0, 1fr)"
                , S.gridRows "auto minmax(0, 1fr)"
                , S.g4
                , S.belowWidth 680
                    [ S.col
                    , S.overflowAuto
                    ]
                ]
            ]
            [ column "purchase"
                (turns details.buildTurns ++ " to build units")
                "no products available"
                catalog
            , column "production" "" "no purchases or units in production" (inProduction ++ purchases)
            , column "deploy" "" "no units ready" (List.map (deploymentRow details) details.ready)
            ]
        , H.div
            [ A.css [ S.row, S.justifyStart, S.shrink0 ] ]
            [ Button.primary "done" Closed
                |> Button.toHtml
            ]
        ]
        |> Dialog.wideWorkspace
        |> Dialog.onOpened Opened


column : String -> String -> String -> List (Html Msg) -> Html Msg
column name detail empty rows =
    let
        title : String
        title =
            "factory-" ++ name ++ "-title"

        headingDetail : Html Msg
        headingDetail =
            if String.isEmpty detail then
                H.text ""

            else
                H.span
                    [ A.css [ S.textGray4 ] ]
                    [ H.text detail ]

        content : Html Msg
        content =
            if List.isEmpty rows then
                H.p
                    [ A.css [ S.py1 ] ]
                    [ H.text empty ]

            else
                H.ul
                    [ A.css [ S.listNone, S.p0, S.m0 ] ]
                    rows
    in
    H.section
        [ Aria.labelledBy title
        , A.css
            [ S.grid
            , S.gridRows "subgrid"
            , Css.property "grid-row" "span 2"
            , S.minH0
            , S.minW0
            , S.belowWidth 680 [ S.col, S.g2, S.shrink0 ]
            ]
        ]
        [ H.div
            [ A.css
                [ S.row
                , S.flexWrap
                , S.g2
                , S.shrink0
                ]
            ]
            [ H.h3
                [ A.id title, A.css [ S.textGray5 ] ]
                [ H.text name ]
            , headingDetail
            ]
        , H.div
            [ A.css
                [ S.bgNightwood3
                , S.indentStrong
                , S.overflowAuto
                , S.minH0
                , S.p2
                , S.h80
                , S.maxHFull
                , Css.property "scrollbar-gutter" "stable"
                , S.belowWidth 680
                    [ S.hAuto
                    , S.maxH68
                    ]
                ]
            ]
            [ content ]
        ]


catalogRow : Details -> Plan.Product -> Dollars -> Html Msg
catalogRow details product cost =
    let
        available : Bool
        available =
            details.editable
                && (Dollars.toInt cost <= Dollars.toInt details.cash)
                && (Factory.slotAvailability details.slots product
                        /= Factory.SlotsFull
                   )

        action : Button Msg
        action =
            if available then
                Button.secondary "buy" (BuyClicked product)

            else
                Button.disabled "buy"
    in
    productRow details.player
        product
        (catalogDetail details product cost)
        (action
            |> Button.accessibleLabel ("buy " ++ productLabel product ++ " for " ++ Dollars.label cost)
            |> Button.toHtml
        )


catalogDetail : Details -> Plan.Product -> Dollars -> Html Msg
catalogDetail details product cost =
    let
        label : String
        label =
            case product of
                Plan.SupplyCrate ->
                    Dollars.label cost
                        ++ " · "
                        ++ String.fromInt details.crateStock
                        ++ " ready"

                Plan.UnitProduct _ ->
                    Dollars.label cost
    in
    H.span [ A.css [ S.textGray5 ] ] [ H.text label ]


productLabel : Plan.Product -> String
productLabel product =
    case product of
        Plan.UnitProduct kind ->
            UnitKind.label kind

        Plan.SupplyCrate ->
            Supply.cargoLabel ResourceKind.Supply


productRow : PlayerNumber -> Plan.Product -> Html Msg -> Html Msg -> Html Msg
productRow player product detail action =
    case product of
        Plan.UnitProduct kind ->
            row player kind detail action

        Plan.SupplyCrate ->
            rowContent
                cratePortrait
                (productLabel product)
                detail
                action


cratePortrait : Html Msg
cratePortrait =
    H.img
        [ A.src (Supply.cargoImage ResourceKind.Supply)
        , A.alt ""
        , A.css
            [ S.square8
            , S.objectContain
            ]
        ]
        []


productionRow : PlayerNumber -> QueuedUnit -> Html Msg
productionRow player unit =
    row player unit.kind (H.text (turns unit.turnsLeft ++ " left")) (H.text "")


purchaseRow : Details -> ( Int, Plan.Purchase ) -> Html Msg
purchaseRow details ( index, purchase ) =
    let
        status : String
        status =
            if details.editable then
                cost
                    |> Maybe.map (\price -> Dollars.label price ++ " reserved")
                    |> Maybe.withDefault "draft"

            else
                case purchase.product of
                    Plan.SupplyCrate ->
                        "ready next turn"

                    Plan.UnitProduct _ ->
                        "starting this turn"

        cost : Maybe Dollars
        cost =
            case purchase.product of
                Plan.SupplyCrate ->
                    Just details.cratePrice

                Plan.UnitProduct kind ->
                    Price.costOf kind details.catalog

        action : Html Msg
        action =
            if details.editable then
                Button.secondary "revoke" (RevokePurchaseClicked index)
                    |> Button.accessibleLabel ("revoke " ++ productLabel purchase.product ++ " purchase")
                    |> Button.toHtml

            else
                H.text ""
    in
    productRow details.player purchase.product (H.text status) action


deploymentRow : Details -> DeploymentRow -> Html Msg
deploymentRow details deployment =
    let
        unit : QueuedUnit
        unit =
            deployment.unit

        deploy : String -> Html Msg
        deploy status =
            let
                action : Button Msg
                action =
                    if details.editable && (deployment.status == Ready) then
                        Button.primary "deploy" (DeployClicked unit.id)

                    else
                        Button.disabled "deploy"
            in
            row
                details.player
                unit.kind
                (H.text status)
                (action
                    |> Button.withHtmlId (deployButtonHtmlId unit.id)
                    |> Button.accessibleLabel ("deploy " ++ UnitKind.label unit.kind)
                    |> Button.toHtml
                )
    in
    case deployment.status of
        Planned destination ->
            let
                square : String
                square =
                    case Direction.between unit.factory destination of
                        Just direction ->
                            Direction.label direction ++ " square"

                        Nothing ->
                            "factory square"

                action : Html Msg
                action =
                    if details.editable then
                        Button.secondary "revoke" (RevokeDeploymentClicked unit.id)
                            |> Button.accessibleLabel ("revoke " ++ UnitKind.label unit.kind ++ " deployment")
                            |> Button.toHtml

                    else
                        H.text ""

                status : String
                status =
                    if details.editable then
                        square ++ " planned"

                    else
                        square ++ " submitted"
            in
            row details.player unit.kind (H.text status) action

        Ready ->
            deploy ""

        NeedsFuel required ->
            deploy ("requires " ++ String.fromInt required ++ " fuel")

        SquaresBlocked ->
            deploy "deployment squares blocked"

        LoadingOntoTruck ->
            deploy "loading onto truck"


turns : Int -> String
turns count =
    if count == 1 then
        "1 turn"

    else
        String.fromInt count ++ " turns"


row : PlayerNumber -> UnitKind -> Html Msg -> Html Msg -> Html Msg
row player kind detail action =
    let
        appearance : UnitSprite.Appearance
        appearance =
            { kind = kind
            , playerNumber = player
            , spriteFacing =
                if player == PlayerNumber.Player1 then
                    SpriteFacing.Right

                else
                    SpriteFacing.Left
            , entrenchment = Entrenchment.Exposed
            }

        portrait : Html Msg
        portrait =
            Svg.svg
                [ SA.width "32"
                , SA.height "32"
                , SA.viewBox
                    ("0 0 " ++ String.fromFloat (UnitSprite.portraitWidth appearance) ++ " 16")
                , A.attribute "aria-hidden" "true"
                ]
                [ UnitSprite.portraitToSvg appearance ]
    in
    rowContent portrait (UnitKind.label kind) detail action


rowContent : Html Msg -> String -> Html Msg -> Html Msg -> Html Msg
rowContent portrait label detail action =
    H.li
        [ A.css
            [ S.grid
            , S.gridColumns "2rem minmax(0, 1fr) auto"
            , S.itemsCenter
            , S.g2
            , S.py1
            ]
        ]
        [ portrait
        , H.div
            [ A.css [ S.col, S.wrapAnywhere ] ]
            [ H.span [ A.css [ S.textGray5 ] ] [ H.text label ]
            , detail
            ]
        , action
        ]
