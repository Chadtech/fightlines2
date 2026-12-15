module Fightlines.View.FactoryDialog exposing
    ( CrateStatus(..)
    , DeploymentRow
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
import Game.Factory as Factory exposing (Deployable, ProductionSlots)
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
import Util.List as ListUtil
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.Dialog as Dialog exposing (Dialog)


type Msg
    = Closed
    | Opened
    | BuyClicked Plan.Product
    | RevokePurchaseClicked Int
    | DeployClicked Deployable
    | RevokeDeploymentClicked UnitId
    | RevokeCrateDeploymentClicked Coordinate


type alias DeploymentRow =
    { unit : QueuedUnit
    , status : DeploymentStatus
    }


type DeploymentStatus
    = Planned Coordinate
    | BoardingTruck Coordinate
    | Ready
    | NeedsFuel Int
    | SquaresBlocked
    | LoadingOntoTruck


type CrateStatus
    = CratePlanned Plan.CrateDeployment
    | CrateReady
    | CrateSquaresBlocked
    | CrateLoadingOntoTruck


type DeployAction
    = Available Msg
    | Blocked String


type alias Details =
    { player : PlayerNumber
    , cash : Dollars
    , fuel : Maybe FuelReserve.Reservations
    , buildTurns : Int
    , catalog : List Price
    , cratePrice : Dollars
    , slots : ProductionSlots
    , building : List QueuedUnit
    , buildingCrates : List Int
    , purchases : List ( Int, Plan.Purchase )
    , ready : List DeploymentRow
    , readyCrates : List CrateStatus
    , editable : Bool
    }


balanceHtmlId : String
balanceHtmlId =
    "factory-available-cash"


slotsHtmlId : String
slotsHtmlId =
    "factory-unit-slots"


deployButtonHtmlId : Deployable -> String
deployButtonHtmlId item =
    case item of
        Factory.StoredUnit id ->
            "factory-deploy-" ++ UnitId.toString id

        Factory.StoredCrate ->
            "factory-crate-deploy"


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

        buildingUnit : QueuedUnit -> Html Msg
        buildingUnit unit =
            productionRow details.player
                (Plan.UnitProduct unit.kind)
                unit.turnsLeft

        buildingCrate : Int -> Html Msg
        buildingCrate =
            productionRow details.player Plan.SupplyCrate

        production : List (Html Msg)
        production =
            List.map buildingUnit details.building
                ++ List.map buildingCrate details.buildingCrates
                ++ purchases

        deployments : List (Html Msg)
        deployments =
            List.map (deploymentRow details) details.ready
                ++ crateDeploymentRows details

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
                (turns details.buildTurns ++ " to build")
                "no products available"
                catalog
            , column "production" "" "nothing in production" production
            , column "deploy" "" "nothing ready" deployments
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
        (H.span
            [ A.css [ S.textGray5 ] ]
            [ H.text (Dollars.label cost) ]
        )
        (action
            |> Button.accessibleLabel ("buy " ++ productLabel product ++ " for " ++ Dollars.label cost)
            |> Button.toHtml
        )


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


productionRow : PlayerNumber -> Plan.Product -> Int -> Html Msg
productionRow player product turnsLeft =
    productRow player
        product
        (H.text (turns turnsLeft ++ " left"))
        (H.text "")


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

        product : Plan.Product
        product =
            Plan.UnitProduct unit.kind

        item : Deployable
        item =
            Factory.StoredUnit unit.id

        deploy : DeployAction -> Html Msg
        deploy =
            deployRow details
                product
                (Just (deployButtonHtmlId item))
    in
    case deployment.status of
        Planned destination ->
            plannedRow details
                product
                (squareLabel unit.factory destination)
                (RevokeDeploymentClicked unit.id)

        BoardingTruck destination ->
            plannedRow details
                product
                ("truck on " ++ squareLabel unit.factory destination)
                (RevokeDeploymentClicked unit.id)

        Ready ->
            deploy (Available (DeployClicked item))

        NeedsFuel required ->
            deploy
                (Blocked
                    ("requires " ++ String.fromInt required ++ " fuel")
                )

        SquaresBlocked ->
            deploy (Blocked "deployment squares blocked")

        LoadingOntoTruck ->
            deploy (Blocked "loading onto truck")


crateDeploymentRows : Details -> List (Html Msg)
crateDeploymentRows details =
    let
        indexed : List ( Int, CrateStatus )
        indexed =
            List.indexedMap Tuple.pair details.readyCrates

        -- Crates are interchangeable. Return focus to the first available one.
        firstReady : Maybe Int
        firstReady =
            indexed
                |> ListUtil.find (Tuple.second >> (==) CrateReady)
                |> Maybe.map Tuple.first

        crateRow : ( Int, CrateStatus ) -> Html Msg
        crateRow ( index, status ) =
            let
                focusHtmlId : Maybe String
                focusHtmlId =
                    if firstReady == Just index then
                        Just (deployButtonHtmlId Factory.StoredCrate)

                    else
                        Nothing

                deploy : DeployAction -> Html Msg
                deploy =
                    deployRow details Plan.SupplyCrate focusHtmlId
            in
            case status of
                CratePlanned placement ->
                    plannedRow details
                        Plan.SupplyCrate
                        (squareLabel placement.factory placement.destination)
                        (RevokeCrateDeploymentClicked placement.destination)

                CrateReady ->
                    deploy (Available (DeployClicked Factory.StoredCrate))

                CrateSquaresBlocked ->
                    deploy (Blocked "deployment squares blocked")

                CrateLoadingOntoTruck ->
                    deploy (Blocked "loading onto truck")
    in
    List.map crateRow indexed


deployRow :
    Details
    -> Plan.Product
    -> Maybe String
    -> DeployAction
    -> Html Msg
deployRow details product focusHtmlId action =
    let
        ( status, button ) =
            case action of
                Available msg ->
                    if details.editable then
                        ( ""
                        , Button.primary "deploy" msg
                        )

                    else
                        ( ""
                        , Button.disabled "deploy"
                        )

                Blocked reason ->
                    ( reason
                    , Button.disabled "deploy"
                    )

        withFocusTarget : Button Msg
        withFocusTarget =
            case focusHtmlId of
                Just htmlId ->
                    Button.withHtmlId htmlId button

                Nothing ->
                    button
    in
    productRow details.player
        product
        (H.text status)
        (withFocusTarget
            |> Button.accessibleLabel ("deploy " ++ productLabel product)
            |> Button.toHtml
        )


squareLabel : Coordinate -> Coordinate -> String
squareLabel factory destination =
    case Direction.between factory destination of
        Just direction ->
            Direction.label direction ++ " square"

        Nothing ->
            "factory square"


plannedRow :
    Details
    -> Plan.Product
    -> String
    -> Msg
    -> Html Msg
plannedRow details product square revoke =
    let
        action : Html Msg
        action =
            if details.editable then
                Button.secondary "revoke" revoke
                    |> Button.accessibleLabel
                        ("revoke " ++ productLabel product ++ " deployment")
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
    productRow details.player product (H.text status) action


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
