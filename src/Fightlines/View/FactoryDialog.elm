module Fightlines.View.FactoryDialog exposing
    ( DeploymentRow
    , Details
    , Focus(..)
    , Msg(..)
    , balanceHtmlId
    , dialog
    , focusHtmlId
    )

import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind exposing (UnitKind)
import Css
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory.Plan as Plan
import Game.Factory.Price as Price exposing (Price)
import Game.Factory.QueuedUnit exposing (QueuedUnit)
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
    | BuyClicked UnitKind
    | RevokePurchaseClicked Int
    | DeployClicked UnitId
    | RevokeDeploymentClicked UnitId


type Focus
    = DeployButton UnitId
    | PlannedExit UnitId


type alias DeploymentRow =
    { unit : QueuedUnit
    , square : Maybe String
    , canDeploy : Bool
    }


type alias Details =
    { player : PlayerNumber
    , cash : Dollars
    , buildTurns : Int
    , catalog : List Price
    , building : List QueuedUnit
    , purchases : List ( Int, Plan.Purchase )
    , ready : List DeploymentRow
    , editable : Bool
    }


balanceHtmlId : String
balanceHtmlId =
    "factory-available-cash"


focusHtmlId : Focus -> String
focusHtmlId focus =
    case focus of
        DeployButton id ->
            "factory-deploy-" ++ UnitId.toString id

        PlannedExit id ->
            "factory-exit-" ++ UnitId.toString id


dialog : Details -> Dialog Msg
dialog details =
    let
        purchases : List (Html Msg)
        purchases =
            List.map (purchaseRow details) details.purchases

        inProduction : List (Html Msg)
        inProduction =
            List.map (productionRow details.player) details.building
    in
    Dialog.make "factory-dialog"
        "factory"
        Closed
        [ H.div [ A.css [ S.row, S.g2, S.shrink0 ] ]
            [ H.span [] [ H.text "available cash" ]
            , H.output
                [ A.id balanceHtmlId
                , A.tabindex -1
                , A.attribute "aria-label" "available cash"
                , A.attribute "aria-live" "polite"
                , A.css [ S.textGray5 ]
                ]
                [ H.text (Dollars.label details.cash) ]
            ]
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
                "no units available"
                (List.map (catalogRow details) details.catalog)
            , column "production" "" "no units in production" (inProduction ++ purchases)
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
                , S.h64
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


catalogRow : Details -> Price -> Html Msg
catalogRow details price =
    let
        available : Bool
        available =
            details.editable && (Dollars.toInt price.cost <= Dollars.toInt details.cash)

        action : Button Msg
        action =
            if available then
                Button.secondary "buy" (BuyClicked price.kind)

            else
                Button.disabled "buy"
    in
    row details.player
        price.kind
        (H.span [ A.css [ S.textGray5 ] ] [ H.text (Dollars.label price.cost) ])
        (action
            |> Button.accessibleLabel ("buy " ++ UnitKind.label price.kind ++ " for " ++ Dollars.label price.cost)
            |> Button.toHtml
        )


productionRow : PlayerNumber -> QueuedUnit -> Html Msg
productionRow player unit =
    row player unit.kind (H.text (turns unit.turnsLeft ++ " left")) (H.text "")


purchaseRow : Details -> ( Int, Plan.Purchase ) -> Html Msg
purchaseRow details ( index, purchase ) =
    let
        status : String
        status =
            if details.editable then
                Price.costOf purchase.kind details.catalog
                    |> Maybe.map (\cost -> Dollars.label cost ++ " reserved")
                    |> Maybe.withDefault "draft"

            else
                "starting this turn"

        action : Html Msg
        action =
            if details.editable then
                Button.secondary "revoke" (RevokePurchaseClicked index)
                    |> Button.accessibleLabel ("revoke " ++ UnitKind.label purchase.kind ++ " purchase")
                    |> Button.toHtml

            else
                H.text ""
    in
    row details.player purchase.kind (H.text status) action


deploymentRow : Details -> DeploymentRow -> Html Msg
deploymentRow details deployment =
    let
        unit : QueuedUnit
        unit =
            deployment.unit

        baseAction : Button Msg
        baseAction =
            if details.editable && deployment.canDeploy then
                Button.primary "deploy" (DeployClicked unit.id)

            else
                Button.disabled "deploy"
    in
    case deployment.square of
        Just square ->
            let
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
            row
                details.player
                unit.kind
                (H.span
                    [ A.id (focusHtmlId (PlannedExit unit.id)), A.tabindex -1 ]
                    [ H.text status ]
                )
                action

        Nothing ->
            let
                status : Html Msg
                status =
                    if deployment.canDeploy then
                        H.text ""

                    else
                        H.text "deployment squares blocked"
            in
            row
                details.player
                unit.kind
                status
                (baseAction
                    |> Button.withHtmlId (focusHtmlId (DeployButton unit.id))
                    |> Button.accessibleLabel ("deploy " ++ UnitKind.label unit.kind)
                    |> Button.toHtml
                )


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
            [ H.span [ A.css [ S.textGray5 ] ] [ H.text (UnitKind.label kind) ]
            , detail
            ]
        , action
        ]
