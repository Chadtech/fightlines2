module Fightlines.View.FactoryDialog exposing
    ( CrateStatus(..)
    , DeploymentRow
    , DeploymentStatus(..)
    , Details
    , Msg(..)
    , Selection(..)
    , Tab
    , balanceHtmlId
    , deployButtonHtmlId
    , dialog
    , isReady
    , slotsHtmlId
    , tabHtmlId
    , targetDialog
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind as Kind exposing (UnitKind)
import Css
import Game.Building as Building
import Game.Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory as Factory exposing (Deployable, ProductionSlots)
import Game.Factory.Plan as Plan
import Game.Factory.Price exposing (Price)
import Game.Factory.QueuedUnit exposing (QueuedUnit)
import Game.Supply as Supply
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Fuel exposing (Fuel)
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitKind as UnitKind
import Game.View.UnitSprite as UnitSprite
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import NonEmptyList
import ScreenSize exposing (ScreenSize)
import Style as S
import Svg.Styled as Svg
import Svg.Styled.Attributes as SA
import Util.List as ListUtil
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.DescribedButton as DescribedButton
import View.Dialog as Dialog exposing (Dialog)
import View.Tabs as Tabs


type Layout
    = Columns
    | Tabbed


type ReadoutLabels
    = ShortLabels
    | FullLabels


type Tab
    = Purchase
    | Production
    | Storage


type Selection
    = Opening (Maybe Deployable)
    | Viewing Tab


type Msg
    = Closed
    | Opened Tab
    | TabClicked Tab
    | TabNavigationPressed Tab
    | BuyClicked Plan.Product
    | RevokePurchaseClicked Int
    | DeployClicked Deployable
    | LoadTruckClicked UnitId
    | RevokeDeploymentClicked UnitId
    | RevokeCrateDeploymentClicked Coordinate


type alias DeploymentRow =
    { unit : QueuedUnit
    , status : DeploymentStatus
    }


type DeploymentStatus
    = Planned Coordinate
    | BoardingTruck Coordinate
    | Ready (Maybe Fuel)
    | SquaresBlocked
    | LoadingOntoTruck


{-| A free crate may carry a purchase index for a refund, even
when all of the deployment squares are blocked.
-}
type CrateStatus
    = CratePlanned Plan.CrateDeployment
    | CrateOnTruck Plan.CrateDeployment
    | CrateReady (Maybe Int)
    | CrateSquaresBlocked (Maybe Int)
    | CrateLoadingOntoTruck


type DeployAction
    = Available Msg
    | Blocked String


type alias Details =
    { player : PlayerNumber
    , cash : Dollars
    , estimatedIncome : Maybe Dollars
    , fuel : Int
    , buildTurns : Int
    , catalog : List Price
    , cratePrice : Dollars
    , slots : ProductionSlots
    , building : List QueuedUnit
    , purchases : List ( Int, UnitKind )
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


targetDialogHtmlId : String
targetDialogHtmlId =
    "factory-target-dialog"


portraitChoice :
    DescribedButton.Details msg
    -> Html msg
    -> Html msg
portraitChoice details portrait =
    let
        layout : H.Attribute msg
        layout =
            A.css
                [ S.col
                , S.itemsCenter
                , S.justifyCenter
                , S.g2
                , S.p3
                , S.textAlignCenter
                , S.minW0
                , S.focusVisible
                    [ S.outlineYellow5
                    , S.outlineOffsetNeg1
                    ]
                , DescribedButton.style details.action
                ]
    in
    H.button
        (layout :: DescribedButton.attributes details)
        [ portrait
        , DescribedButton.caption details
        ]


readyCount : Details -> Int
readyCount details =
    List.length (List.filter (.status >> isReady) details.ready)
        + List.length (List.filter isCrateReady details.readyCrates)


isCrateReady : CrateStatus -> Bool
isCrateReady status =
    case status of
        CrateReady _ ->
            True

        _ ->
            False


isReady : DeploymentStatus -> Bool
isReady status =
    case status of
        Ready _ ->
            True

        _ ->
            False


targetDialog :
    { unit : Unit
    , description : String
    , onUnit : msg
    , onFactory : msg
    , onClose : msg
    }
    -> Details
    -> Dialog msg
targetDialog choice details =
    let
        portraitSize : List S.Style
        portraitSize =
            [ S.w24
            , S.h24
            , S.belowHeight 300
                [ S.w16
                , S.h16
                ]
            ]

        appearance : UnitSprite.Appearance
        appearance =
            UnitSprite.appearance choice.unit

        unitPortrait : Html msg
        unitPortrait =
            Svg.svg
                [ SA.viewBox
                    ("0 0 " ++ String.fromFloat (UnitSprite.portraitWidth appearance) ++ " 16")
                , SA.css portraitSize
                , Aria.hidden True
                ]
                [ UnitSprite.portraitToSvg appearance ]

        factoryImage : String
        factoryImage =
            Building.intactImage
                { kind = BuildingKind.Factory
                , owner = Just details.player
                }

        factoryPortrait : Html msg
        factoryPortrait =
            H.img
                [ A.src factoryImage
                , A.alt ""
                , A.css portraitSize
                ]
                []

        ready : Int
        ready =
            readyCount details

        factoryAction : String
        factoryAction =
            if details.editable && ready > 0 then
                String.fromInt ready ++ " ready to deploy"

            else
                "open factory"
    in
    Dialog.make targetDialogHtmlId
        "select"
        choice.onClose
        [ H.div
            [ A.css
                [ S.grid
                , S.gridCols2
                , S.g2
                , S.wFull
                , S.maxW96
                , S.mAuto
                ]
            ]
            [ portraitChoice
                { label = Unit.name choice.unit
                , description = choice.description
                , descriptionHtmlId = targetDialogHtmlId ++ "-unit"
                , htmlId = Nothing
                , action = DescribedButton.Click choice.onUnit
                }
                unitPortrait
            , portraitChoice
                { label = "factory"
                , description = factoryAction
                , descriptionHtmlId = targetDialogHtmlId ++ "-factory"
                , htmlId = Nothing
                , action = DescribedButton.OpenDialog choice.onFactory
                }
                factoryPortrait
            ]
        ]
        |> Dialog.withCloseButton


deployButtonHtmlId : Deployable -> String
deployButtonHtmlId item =
    case item of
        Factory.StoredUnit id ->
            "factory-deploy-" ++ UnitId.toString id

        Factory.StoredCrate ->
            "factory-crate-deploy"


readout :
    ReadoutLabels
    ->
        { label : String
        , shortLabel : String
        , value : String
        , valueColor : S.Style
        , htmlId : String
        }
    -> Html Msg
readout labels field =
    let
        caption : String
        caption =
            case labels of
                ShortLabels ->
                    field.shortLabel

                FullLabels ->
                    field.label
    in
    H.div
        [ A.css
            [ S.row
            , S.g2
            ]
        ]
        [ H.span
            []
            [ H.text caption ]
        , H.output
            [ A.id field.htmlId
            , A.tabindex -1
            , Aria.label field.label
            , A.attribute "aria-live" "polite"
            , A.css [ field.valueColor ]
            ]
            [ H.text field.value ]
        ]


readouts : ReadoutLabels -> Details -> Html Msg
readouts labels details =
    let
        cash : Html Msg
        cash =
            readout labels
                { label = "available cash"
                , shortLabel = "cash"
                , value = Dollars.label details.cash
                , valueColor = S.textGreen1
                , htmlId = balanceHtmlId
                }

        income : Html Msg
        income =
            case details.estimatedIncome of
                Just amount ->
                    readout labels
                        { label = "estimated income"
                        , shortLabel = "income"
                        , value = Dollars.label amount ++ " per turn"
                        , valueColor = S.textGreen1
                        , htmlId = "factory-estimated-income"
                        }

                Nothing ->
                    H.text ""

        fuel : Html Msg
        fuel =
            readout labels
                { label = "available fuel"
                , shortLabel = "fuel"
                , value = String.fromInt details.fuel
                , valueColor = S.textGray5
                , htmlId = "factory-available-fuel"
                }

        slots : Html Msg
        slots =
            readout labels
                { label = "unit slots used"
                , shortLabel = "slots"
                , value =
                    String.fromInt details.slots.used
                        ++ "/"
                        ++ String.fromInt details.slots.total
                , valueColor = S.textGray5
                , htmlId = slotsHtmlId
                }

        readoutGroup : List (Html Msg) -> Html Msg
        readoutGroup =
            H.div
                [ A.css
                    [ S.row
                    , S.flexWrap
                    , S.columnGap6
                    , S.shrink0
                    , S.maxWFull
                    ]
                ]
    in
    readoutGroup
        [ readoutGroup
            [ cash
            , income
            ]
        , readoutGroup
            [ slots
            , fuel
            ]
        ]


tabName : Tab -> String
tabName tab =
    case tab of
        Purchase ->
            "purchase"

        Production ->
            "production"

        Storage ->
            "storage"


tabHtmlId : Tab -> String
tabHtmlId tab =
    "factory-" ++ tabName tab ++ "-tab"


selectedTab : Selection -> Int -> Tab
selectedTab selection ready =
    case selection of
        Opening Nothing ->
            if ready > 0 then
                Storage

            else
                Purchase

        Opening (Just _) ->
            Storage

        Viewing tab ->
            tab


dialog : ScreenSize -> Selection -> Details -> Dialog Msg
dialog screen selection details =
    let
        layout : Layout
        layout =
            if screen.width < 768 then
                Tabbed

            else
                Columns

        labels : ReadoutLabels
        labels =
            if (layout == Tabbed) || (screen.height <= 500) then
                ShortLabels

            else
                FullLabels

        ready : Int
        ready =
            readyCount details

        selected : Tab
        selected =
            selectedTab selection ready

        production : List (Html Msg)
        production =
            productionSlots details

        deployments : List (Html Msg)
        deployments =
            List.map (deploymentRow details) details.ready
                ++ crateDeploymentRows details

        catalog : List (Html Msg)
        catalog =
            catalogRow layout details Plan.SupplyCrate details.cratePrice
                :: List.map unitPrice details.catalog

        unitPrice : Price -> Html Msg
        unitPrice price =
            catalogRow layout details (Plan.UnitProduct price.kind) price.cost

        buildTime : String
        buildTime =
            "units in " ++ turns details.buildTurns

        buildHint : Html Msg
        buildHint =
            if (layout == Tabbed) && (selected == Purchase) then
                H.span
                    [ A.css [ S.selfCenter ] ]
                    [ H.text (buildTime ++ ", crates now") ]

            else
                H.text ""

        sections : Html Msg
        sections =
            case layout of
                Tabbed ->
                    tabbedLists selected
                        { ready = ready
                        , catalog = catalog
                        , production = production
                        , slotsUsed = details.slots.used
                        , deployments = deployments
                        }

                Columns ->
                    H.div
                        [ A.css
                            [ S.minH0
                            , S.grid
                            , S.gridColumns "minmax(12.25rem, 1fr) minmax(0, 1.12fr) minmax(18.75rem, 1fr)"
                            , S.gridRows "auto minmax(0, 1fr)"
                            , S.g4
                            , S.belowWidth 863 [ S.g1 ]
                            , S.shortLandscape [ S.g1 ]
                            ]
                        ]
                        [ column Purchase buildTime catalog
                        , column Production "" production
                        , column Storage "" deployments
                        ]
    in
    Dialog.make "factory-dialog"
        "factory"
        Closed
        [ readouts labels details
        , sections
        , Dialog.footer
            [ Button.primary "done" Closed
                |> Button.toHtml
            , buildHint
            ]
        ]
        |> Dialog.wideWorkspace
        -- Reusing the open cargo picker would skip the native open
        -- event that restores focus to the truck on return.
        |> Dialog.priorityOverlay
        |> Dialog.onOpened (Opened selected)


tabbedLists :
    Tab
    ->
        { ready : Int
        , catalog : List (Html Msg)
        , production : List (Html Msg)
        , slotsUsed : Int
        , deployments : List (Html Msg)
        }
    -> Html Msg
tabbedLists selected lists =
    let
        counted : Tab -> Int -> String
        counted tab count =
            tabName tab ++ " (" ++ String.fromInt count ++ ")"

        tabs : Tabs.Tabs Tab Msg
        tabs =
            Tabs.new
                { label = "factory sections"
                , selected = selected
                , options =
                    NonEmptyList.fromCons
                        { value = Purchase
                        , label = tabName Purchase
                        }
                        [ { value = Production
                          , label =
                                counted Production lists.slotsUsed
                          }
                        , { value = Storage
                          , label = counted Storage lists.ready
                          }
                        ]
                , htmlId = tabHtmlId
                , onClick = TabClicked
                , onNavigate = TabNavigationPressed
                }
                |> Tabs.horizontal

        panel : Tab -> List (Html Msg) -> Html Msg
        panel tab rows =
            Tabs.panel tabs tab [ productList Tabbed tab rows ]
    in
    H.div
        [ A.css
            [ S.grid
            , S.gridRows "minmax(2.75rem, auto) minmax(0, 1fr)"
            , S.flex1
            , S.minH0
            , S.g2
            , S.belowHeight 359 [ S.g1 ]
            ]
        ]
        [ Tabs.toHtml tabs
        , panel Purchase lists.catalog
        , panel Production lists.production
        , panel Storage lists.deployments
        ]


column : Tab -> String -> List (Html Msg) -> Html Msg
column tab detail rows =
    let
        name : String
        name =
            tabName tab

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
    in
    H.section
        [ Aria.labelledBy title
        , A.css
            [ S.grid
            , S.gridRows "subgrid"
            , Css.property "grid-row" "span 2"
            , S.minH0
            , S.minW0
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
        , productList Columns tab rows
        ]


productList : Layout -> Tab -> List (Html Msg) -> Html Msg
productList layout tab rows =
    let
        empty : String
        empty =
            case tab of
                Purchase ->
                    "no products available"

                Production ->
                    "nothing in production"

                Storage ->
                    "nothing ready"

        listLayout : S.Style
        listLayout =
            case tab of
                Purchase ->
                    S.when (layout == Tabbed)
                        [ S.grid
                        , S.gridCols2
                        , S.columnGap6
                        , S.belowWidth 535 [ S.gridCols1 ]
                        ]

                Production ->
                    S.batch
                        [ S.grid
                        , S.g2
                        , S.shortLandscape [ S.g0p5 ]
                        , S.when (layout == Columns) [ S.hFull ]
                        ]

                Storage ->
                    S.none

        content : Html Msg
        content =
            if List.isEmpty rows then
                H.p
                    [ A.css [ S.py1 ] ]
                    [ H.text empty ]

            else
                H.ul
                    [ A.css
                        [ S.listNone
                        , S.p0
                        , S.m0
                        , listLayout
                        ]
                    ]
                    rows
    in
    H.div
        [ A.css
            [ S.overflowAuto
            , S.minH0
            , S.h80
            , S.maxHFull
            , S.when (layout == Tabbed) [ S.hFull ]
            , S.when (tab /= Production)
                [ S.bgNightwood3
                , S.indentStrong
                , S.p2
                , Css.property "scrollbar-gutter" "stable"
                , S.when (layout == Tabbed)
                    [ S.belowHeight 359 [ S.py0p5 ] ]
                ]
            ]
        ]
        [ content ]


catalogRow :
    Layout
    -> Details
    -> Plan.Product
    -> Dollars
    -> Html Msg
catalogRow layout details product cost =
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

        priceText : String
        priceText =
            if (layout == Columns) && (product == Plan.SupplyCrate) then
                Dollars.label cost ++ " · now"

            else
                Dollars.label cost

        price : Html Msg
        price =
            H.span
                [ A.css [ S.textGray5 ] ]
                [ H.text priceText ]

        buy : Html Msg
        buy =
            action
                |> Button.accessibleLabel ("buy " ++ productLabel product ++ " for " ++ Dollars.label cost)
                |> Button.toHtml
    in
    case layout of
        Tabbed ->
            productRow details.player
                product
                (H.text "")
                (H.div
                    [ A.css
                        [ S.row
                        , S.itemsCenter
                        , S.g2
                        ]
                    ]
                    [ price
                    , buy
                    ]
                )

        Columns ->
            productRow details.player product price buy


productLabel : Plan.Product -> String
productLabel product =
    case product of
        Plan.UnitProduct kind ->
            UnitKind.label kind

        Plan.SupplyCrate ->
            Supply.cargoLabel ResourceKind.Supply


productRow : PlayerNumber -> Plan.Product -> Html Msg -> Html Msg -> Html Msg
productRow player product detail action =
    let
        portrait : Html Msg
        portrait =
            case product of
                Plan.UnitProduct kind ->
                    queuedUnitPortrait player kind

                Plan.SupplyCrate ->
                    cratePortrait
    in
    rowContent portrait (productLabel product) detail action Nothing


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


productionSlots : Details -> List (Html Msg)
productionSlots details =
    let
        building : QueuedUnit -> Html Msg
        building unit =
            productionSlot details.player
                unit.kind
                unit.turnsLeft
                (H.text "")

        revoke : Int -> UnitKind -> Html Msg
        revoke index kind =
            let
                label : String
                label =
                    "revoke " ++ UnitKind.label kind ++ " purchase"
            in
            if details.editable then
                Button.secondary "revoke"
                    (RevokePurchaseClicked index)
                    |> Button.accessibleLabel label
                    |> Button.toHtml

            else
                H.text ""

        purchased : ( Int, UnitKind ) -> Html Msg
        purchased ( index, kind ) =
            productionSlot details.player
                kind
                details.buildTurns
                (revoke index kind)

        openings : Int
        openings =
            details.slots.total - details.slots.used
    in
    List.map building details.building
        ++ List.map purchased details.purchases
        ++ List.repeat openings openSlot


productionSlot :
    PlayerNumber
    -> UnitKind
    -> Int
    -> Html Msg
    -> Html Msg
productionSlot player kind turnsRemaining action =
    H.li
        [ A.css
            [ S.indentStrong
            , S.bgNightwood3
            , S.minH16
            , S.grid
            , S.gridColumns "2.75rem minmax(0, 1fr) auto"
            , S.itemsCenter
            , S.g2
            , S.px2
            , S.py1
            , S.belowWidth 863
                [ S.gridColumns "2rem minmax(0, 1fr) auto"
                , S.g1
                , S.px1
                ]
            , S.shortLandscape
                [ S.minH11
                , S.lineHeight1
                , S.pt0
                , S.pb0
                ]
            ]
        ]
        [ queuedUnitPortrait player kind
        , H.div
            [ A.css
                [ S.col
                , S.wrapAnywhere
                ]
            ]
            [ H.span
                [ A.css [ S.textGray5 ] ]
                [ H.text (UnitKind.label kind) ]
            , H.text (turns turnsRemaining ++ " remaining")
            ]
        , H.div
            [ A.css [ S.row ] ]
            [ action ]
        ]


openSlot : Html Msg
openSlot =
    let
        marking : Html Msg
        marking =
            H.span
                [ Aria.hidden True
                , A.css [ S.textGray3 ]
                ]
                [ H.text "---" ]
    in
    H.li
        [ A.css
            [ S.indentStrong
            , S.bgNightwood1
            , S.minH16
            , S.row
            , S.itemsCenter
            , S.justifyCenter
            , S.g3
            , S.shortLandscape [ S.minH11 ]
            ]
        ]
        [ marking
        , H.span
            []
            [ H.text "open slot" ]
        , marking
        ]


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

        Ready fuel ->
            readyUnitRow details unit fuel

        SquaresBlocked ->
            deploy (Blocked "deployment squares blocked")

        LoadingOntoTruck ->
            deploy (Blocked "loading onto truck")


readyUnitRow : Details -> QueuedUnit -> Maybe Fuel -> Html Msg
readyUnitRow details unit fuel =
    let
        item : Deployable
        item =
            Factory.StoredUnit unit.id

        buttonHtmlId : String
        buttonHtmlId =
            deployButtonHtmlId item

        fuelHtmlId : String
        fuelHtmlId =
            buttonHtmlId ++ "-fuel"

        describeFuel : Button Msg -> Button Msg
        describeFuel button =
            if fuel /= Nothing then
                Button.describedBy fuelHtmlId button

            else
                button

        deploy : Html Msg
        deploy =
            deployButton details.editable
                (Plan.UnitProduct unit.kind)
                (Just buttonHtmlId)
                (Available (DeployClicked item))
                |> describeFuel
                |> Button.toHtml

        actions : Html Msg
        actions =
            if (unit.kind == Kind.Truck) && details.editable then
                H.div
                    [ A.css [ S.row, S.g1 ] ]
                    [ Button.secondary "load" (LoadTruckClicked unit.id)
                        |> Button.accessibleLabel "load truck"
                        |> Button.opensDialog
                        |> describeFuel
                        |> Button.toHtml
                    , deploy
                    ]

            else
                deploy
    in
    rowContent
        (queuedUnitPortrait details.player unit.kind)
        (UnitKind.label unit.kind)
        (H.text "")
        actions
        (Maybe.map (startingFuel fuelHtmlId) fuel)


startingFuel : String -> Fuel -> Html Msg
startingFuel htmlId fuel =
    let
        warning : Html Msg
        warning =
            if fuel.current == 0 then
                H.div
                    [ A.css [ S.textRed1Light ] ]
                    [ H.text "can deploy, but can't move until refueled" ]

            else
                H.text ""
    in
    H.div
        [ A.id htmlId
        , A.css [ S.col ]
        ]
        [ H.div
            []
            [ H.text "starting fuel "
            , H.span
                [ A.css [ S.textGray5 ] ]
                [ H.text (String.fromInt fuel.current ++ "/" ++ String.fromInt fuel.maximum) ]
            ]
        , warning
        ]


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
                |> ListUtil.find (Tuple.second >> isCrateReady)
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

                deploy : Maybe Int -> DeployAction -> Html Msg
                deploy refundable action =
                    case ( details.editable, refundable ) of
                        ( True, Just purchaseIndex ) ->
                            purchasedCrateRow purchaseIndex
                                focusHtmlId
                                action

                        _ ->
                            deployRow details
                                Plan.SupplyCrate
                                focusHtmlId
                                action
            in
            case status of
                CratePlanned placement ->
                    plannedRow details
                        Plan.SupplyCrate
                        (squareLabel placement.factory placement.destination)
                        (RevokeCrateDeploymentClicked placement.destination)

                CrateOnTruck placement ->
                    plannedRow details
                        Plan.SupplyCrate
                        ("truck on " ++ squareLabel placement.factory placement.destination)
                        (RevokeCrateDeploymentClicked placement.destination)

                CrateReady refundable ->
                    deploy refundable
                        (Available (DeployClicked Factory.StoredCrate))

                CrateSquaresBlocked refundable ->
                    deploy refundable
                        (Blocked "deployment squares blocked")

                CrateLoadingOntoTruck ->
                    deploy Nothing (Blocked "loading onto truck")
    in
    List.map crateRow indexed


purchasedCrateRow :
    Int
    -> Maybe String
    -> DeployAction
    -> Html Msg
purchasedCrateRow index focusHtmlId action =
    let
        refund : Html Msg
        refund =
            Button.secondary "refund" (RevokePurchaseClicked index)
                |> Button.accessibleLabel
                    "refund supply crate purchase"
                |> Button.toHtml

        deploy : Html Msg
        deploy =
            deployButton True Plan.SupplyCrate focusHtmlId action
                |> Button.toHtml

        controls : Html Msg
        controls =
            H.div
                [ A.css
                    [ S.row
                    , S.g1
                    ]
                ]
                [ refund
                , deploy
                ]

        reason : Maybe (Html Msg)
        reason =
            case action of
                Available _ ->
                    Nothing

                Blocked message ->
                    Just (H.text message)
    in
    rowContent cratePortrait
        (productLabel Plan.SupplyCrate)
        (H.text "")
        controls
        reason


deployRow :
    Details
    -> Plan.Product
    -> Maybe String
    -> DeployAction
    -> Html Msg
deployRow details product focusHtmlId action =
    let
        status : String
        status =
            case action of
                Available _ ->
                    ""

                Blocked reason ->
                    reason
    in
    productRow details.player
        product
        (H.text status)
        (deployButton details.editable product focusHtmlId action
            |> Button.toHtml
        )


deployButton :
    Bool
    -> Plan.Product
    -> Maybe String
    -> DeployAction
    -> Button Msg
deployButton editable product focusHtmlId action =
    let
        button : Button Msg
        button =
            case action of
                Available msg ->
                    if editable then
                        Button.primary "deploy" msg

                    else
                        Button.disabled "deploy"

                Blocked _ ->
                    Button.disabled "deploy"

        withFocusTarget : Button Msg
        withFocusTarget =
            case focusHtmlId of
                Just htmlId ->
                    Button.withHtmlId htmlId button

                Nothing ->
                    button
    in
    withFocusTarget
        |> Button.accessibleLabel ("deploy " ++ productLabel product)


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


queuedUnitPortrait : PlayerNumber -> UnitKind -> Html Msg
queuedUnitPortrait player kind =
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
    in
    Svg.svg
        [ SA.width "100%"
        , SA.css [ S.aspectRatio { width = 1, height = 1 } ]
        , SA.viewBox
            ("0 0 " ++ String.fromFloat (UnitSprite.portraitWidth appearance) ++ " 16")
        , A.attribute "aria-hidden" "true"
        ]
        [ UnitSprite.portraitToSvg appearance ]


rowContent :
    Html Msg
    -> String
    -> Html Msg
    -> Html Msg
    -> Maybe (Html Msg)
    -> Html Msg
rowContent portrait label detail action wideDetail =
    let
        extraDetail : Html Msg
        extraDetail =
            case wideDetail of
                Just content ->
                    H.div
                        [ A.css
                            [ Css.property "grid-column" "2 / -1"
                            , S.wrapAnywhere
                            ]
                        ]
                        [ content ]

                Nothing ->
                    H.text ""
    in
    H.li
        [ A.css
            [ S.grid
            , S.gridColumns "2rem minmax(0, 1fr) auto"
            , S.itemsCenter
            , S.g2
            , Css.property "row-gap" "0"
            , S.py1
            , S.belowWidth 767 [ S.belowHeight 359 [ S.py0p5 ] ]
            ]
        ]
        [ portrait
        , H.div
            [ A.css [ S.col, S.wrapAnywhere ] ]
            [ H.span [ A.css [ S.textGray5 ] ] [ H.text label ]
            , detail
            ]
        , action
        , extraDetail
        ]
