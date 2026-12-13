module Game.View.UnitStatus exposing
    ( Action(..)
    , actionView
    , toHtml
    )

import Api.Enum.UnitKind exposing (UnitKind)
import Css
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Fuel exposing (Fuel)
import Game.Unit.HitPoints exposing (HitPoints)
import Game.Unit.Supplies exposing (Supplies)
import Game.UnitKind as UnitKindUtil
import Game.UnitResources as UnitResources exposing (UnitResources)
import Game.View.CombatReadiness as CombatReadiness
import Game.View.InspectionHelp as InspectionHelp exposing (Help(..), SupplyHelpSource(..))
import Game.View.UnitSprite as UnitSprite
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Lazy as Lazy
import Style as S
import Svg.Styled as Svg
import Svg.Styled.Attributes as SA
import View.Aria as Aria
import View.Button as Button
import View.Layout as Layout exposing (Layout)



-- Resource levels come from the authoritative Rust unit state.


type alias Level =
    { current : Int
    , maximum : Int
    }


type Resource
    = HitPoints HitPoints
    | Supply Supplies
    | Fuel Fuel


type Action msg
    = SavedOrder { label : String, onRevoke : Maybe msg }
    | CancelOrder msg


toHtml :
    Layout
    -> (Help -> msg)
    -> String
    -> Unit
    -> Maybe (Action msg)
    -> Html msg
toHtml =
    Lazy.lazy5 statusView


actionView : Action msg -> Html msg
actionView action =
    case action of
        SavedOrder order ->
            let
                revokeButton : List (Html msg)
                revokeButton =
                    case order.onRevoke of
                        Just onRevoke ->
                            [ Button.primary "revoke order" onRevoke
                                |> Button.fullWidth
                                |> Button.toHtml
                            ]

                        Nothing ->
                            []

                summary : Html msg
                summary =
                    H.h3
                        [ A.css [ S.textGray5 ] ]
                        [ H.text order.label ]

                content : List (Html msg)
                content =
                    summary :: revokeButton
            in
            H.div
                [ A.css
                    [ S.col
                    , S.g1
                    ]
                ]
                content

        CancelOrder onCancel ->
            Button.danger "cancel order (esc)" onCancel
                |> Button.fullWidth
                |> Button.toHtml


statusView :
    Layout
    -> (Help -> msg)
    -> String
    -> Unit
    -> Maybe (Action msg)
    -> Html msg
statusView layout onHelp playerName unit action =
    let
        actions : List (Html msg)
        actions =
            case action of
                Just portraitAction ->
                    [ actionView portraitAction ]

                Nothing ->
                    []

        identityContent : List (Html msg)
        identityContent =
            case layout of
                Layout.Desktop ->
                    [ unitHeader onHelp playerName unit
                    , portrait playerName unit
                    ]

                Layout.Mobile ->
                    [ unitHeader onHelp playerName unit ]

        gap : Css.Style
        gap =
            case layout of
                Layout.Desktop ->
                    S.g3

                Layout.Mobile ->
                    S.g1

        resourceContent : List (Html msg)
        resourceContent =
            [ CombatReadiness.toHtml unit.combatState
            , exhaustionStatus onHelp unit
            , resourcesView
                layout
                onHelp
                unit.kind
                unit.resources
            ]

        content : List (Html msg)
        content =
            identityContent ++ actions ++ resourceContent
    in
    H.div
        [ A.css
            [ S.col
            , gap
            , S.textGray5
            ]
        ]
        content


exhaustionStatus : (Help -> msg) -> Unit -> Html msg
exhaustionStatus onHelp unit =
    let
        remaining : Maybe Int
        remaining =
            if Unit.isDying unit then
                Nothing

            else
                unit.resources |> Maybe.andThen .exhaustionTurnsRemaining
    in
    case remaining of
        Just turns ->
            let
                timeLeft : String
                timeLeft =
                    if turns == 1 then
                        "1 turn"

                    else
                        String.fromInt turns ++ " turns"
            in
            H.p
                [ A.css
                    [ S.row
                    , S.itemsCenter
                    , S.g2
                    , S.textYellow5
                    ]
                ]
                [ H.span
                    []
                    [ H.text ("exhausted · resupply within " ++ timeLeft) ]
                , InspectionHelp.button
                    onHelp
                    "about exhaustion"
                    (SupplyHelp ExhaustionNotice)
                ]

        Nothing ->
            H.text ""


resourcesView :
    Layout
    -> (Help -> msg)
    -> UnitKind
    -> Maybe UnitResources
    -> Html msg
resourcesView layout onHelp kind maybeResources =
    let
        gaugeGap : Css.Style
        gaugeGap =
            case layout of
                Layout.Desktop ->
                    S.g3

                Layout.Mobile ->
                    S.g1

        visibleResources : UnitResources -> List Resource
        visibleResources details =
            let
                fuelResources : List Resource
                fuelResources =
                    details.fuel |> Maybe.map (\fuel -> [ Fuel fuel ]) |> Maybe.withDefault []
            in
            [ HitPoints details.hitPoints, Supply details.supplies ] ++ fuelResources

        resources : List Resource
        resources =
            maybeResources
                |> Maybe.map visibleResources
                |> Maybe.withDefault []
    in
    H.div
        [ A.css
            [ S.col
            , gaugeGap
            ]
        ]
        (List.map (gauge onHelp kind) resources)


portrait : String -> Unit -> Html msg
portrait playerName unit =
    H.div
        [ Aria.role Aria.Image
        , Aria.label (playerName ++ " " ++ Unit.name unit)
        , A.css
            [ S.bgNightwood3
            , S.indentStrong
            , S.p3
            , S.compactViewport
                [ S.p1
                ]
            ]
        ]
        [ Svg.svg
            [ SA.viewBox ("0 0 " ++ String.fromFloat (UnitSprite.portraitWidth (UnitSprite.appearance unit)) ++ " 16")
            , SA.width "100%"
            , SA.height "128"
            , SA.css
                [ S.block
                , S.compactViewport
                    [ S.h16
                    ]
                ]
            ]
            [ UnitSprite.portraitToSvg (UnitSprite.appearance unit)
            ]
        ]


unitHeader : (Help -> msg) -> String -> Unit -> Html msg
unitHeader onHelp playerName unit =
    H.div
        [ A.css
            [ S.row
            , S.itemsCenter
            , S.justifySpaceBetween
            , S.g2
            ]
        ]
        [ H.div
            [ A.css
                [ S.row
                , S.itemsCenter
                , S.g2
                ]
            ]
            [ H.h2
                [ A.css
                    [ S.textGray5
                    ]
                ]
                [ H.text (Unit.name unit)
                ]
            , InspectionHelp.button
                onHelp
                ("about " ++ UnitKindUtil.label unit.kind)
                (UnitHelp (UnitSprite.appearance unit))
            ]
        , H.span
            [ A.css
                [ S.textGray4
                , S.textAlignRight
                ]
            ]
            [ H.text playerName
            ]
        ]


gauge : (Help -> msg) -> UnitKind -> Resource -> Html msg
gauge onHelp kind resource =
    let
        label : String
        label =
            case resource of
                HitPoints _ ->
                    "hit points"

                Supply _ ->
                    "supply"

                Fuel _ ->
                    "fuel"

        level : Level
        level =
            case resource of
                HitPoints hitPoints ->
                    hitPoints

                Supply supplies ->
                    { current = supplies.current, maximum = supplies.maximum }

                Fuel fuel ->
                    { current = fuel.current
                    , maximum = fuel.maximum
                    }

        fraction : Float
        fraction =
            toFloat level.current / toFloat level.maximum

        fill : Css.Style
        fill =
            if fraction < 0.25 then
                S.bgRed1

            else if fraction > 0.75 then
                S.bgGreen1

            else
                S.bgYellow4

        labelChildren : List (Html msg)
        labelChildren =
            case resource of
                HitPoints _ ->
                    [ H.text label ]

                Supply _ ->
                    [ H.text label
                    , InspectionHelp.button
                        onHelp
                        "about supply"
                        (SupplyHelp SupplyGauge)
                    ]

                Fuel _ ->
                    [ H.text label
                    , InspectionHelp.button onHelp "about fuel" FuelHelp
                    ]

        header : Html msg
        header =
            H.div
                [ A.css
                    [ S.row
                    , S.itemsCenter
                    , S.justifySpaceBetween
                    , S.flexWrap
                    , S.g1
                    ]
                ]
                [ H.span
                    [ A.css
                        [ S.row
                        , S.itemsCenter
                        , S.g2
                        ]
                    ]
                    labelChildren
                , H.span
                    [ A.css
                        [ S.noWrap
                        , S.tabularNums
                        ]
                    ]
                    [ H.text (String.fromInt level.current ++ " / " ++ String.fromInt level.maximum)
                    ]
                ]
    in
    H.div
        [ A.css
            [ S.col
            , S.g1
            ]
        ]
        [ header
        , H.div
            [ Aria.role Aria.Meter
            , Aria.label label
            , Aria.valueMin 0
            , Aria.valueMax level.maximum
            , Aria.valueNow level.current
            , A.css
                [ S.bgGray0
                , S.h3
                ]
            ]
            [ H.div
                [ A.css
                    [ fill
                    , S.hFull
                    , S.widthPct (fraction * 100)
                    ]
                ]
                []
            ]
        ]
