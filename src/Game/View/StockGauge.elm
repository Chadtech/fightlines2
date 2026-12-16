module Game.View.StockGauge exposing (Help(..), building, hp, toHtml)

import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Css
import Game.Building as Building
import Game.Supply as Supply
import Game.View.DepotStock as DepotStock
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Style as S
import View.Aria as Aria
import View.InfoMarker as InfoMarker


type GaugeKind
    = ResourceStock
    | RefineryFuel
    | DepotHp


type Help msg
    = InlineHelp String
    | DialogButton (Html msg)


type alias Config msg =
    { label : String
    , accessibleLabel : String
    , help : Help msg
    }


summaryStyles : List Css.Style
summaryStyles =
    [ S.pointerCursor
    , S.listStyleNone
    , S.row
    , S.itemsCenter
    , S.g2
    , S.hideDetailsMarker
    ]


toHtml : Config msg -> Supply.Stock -> Html msg
toHtml =
    gauge ResourceStock


building : BuildingKind -> Config msg -> Supply.Stock -> Html msg
building kind =
    case kind of
        BuildingKind.Refinery ->
            gauge RefineryFuel

        _ ->
            toHtml


hp : { accessibleLabel : String, help : Help msg } -> Building.Hp -> Html msg
hp config =
    gauge DepotHp
        { label = "hp"
        , accessibleLabel = config.accessibleLabel
        , help = config.help
        }


gauge : GaugeKind -> Config msg -> { current : Int, maximum : Int } -> Html msg
gauge kind config stock =
    let
        fraction : Float
        fraction =
            toFloat stock.current / toFloat stock.maximum

        fill : Css.Style
        fill =
            if kind == RefineryFuel then
                Css.property "background-color" (DepotStock.refineryColor stock.current)

            else if fraction <= 0.25 then
                S.bgRed1

            else if fraction > 0.75 then
                S.bgGreen1

            else
                S.bgYellow4

        showNotice : Bool
        showNotice =
            case kind of
                ResourceStock ->
                    fraction <= 0.25

                RefineryFuel ->
                    stock.current == 0

                DepotHp ->
                    False

        notice : List (Html msg)
        notice =
            if showNotice then
                let
                    label : String
                    label =
                        if stock.current == 0 then
                            "empty"

                        else
                            "low"
                in
                [ H.p
                    [ A.css
                        [ S.textGray4
                        ]
                    ]
                    [ H.text label
                    ]
                ]

            else
                []

        amount : Html msg
        amount =
            H.span
                [ A.css
                    [ S.noWrap
                    , S.tabularNums
                    ]
                ]
                [ H.text
                    (String.fromInt stock.current
                        ++ " / "
                        ++ String.fromInt stock.maximum
                    )
                ]

        labelWithMarker : Html msg -> Html msg
        labelWithMarker marker =
            H.span
                [ A.css
                    [ S.row
                    , S.itemsCenter
                    , S.g2
                    ]
                ]
                [ H.text config.label
                , marker
                ]

        header : Html msg
        header =
            case config.help of
                InlineHelp description ->
                    H.details
                        []
                        [ H.summary
                            [ Aria.label ("about " ++ config.accessibleLabel)
                            , A.css (summaryStyles ++ headerStyles)
                            ]
                            [ labelWithMarker InfoMarker.toHtml
                            , amount
                            ]
                        , H.p
                            [ A.css
                                [ S.bgYellow2
                                , S.textGray5
                                , S.p2
                                , S.mt2
                                ]
                            ]
                            [ H.text description ]
                        ]

                DialogButton button ->
                    H.div
                        [ A.css (S.row :: S.itemsCenter :: headerStyles) ]
                        [ labelWithMarker button
                        , amount
                        ]

        contents : List (Html msg)
        contents =
            [ header
            , H.div
                [ Aria.role Aria.Meter
                , Aria.label config.accessibleLabel
                , Aria.valueMin 0
                , Aria.valueMax stock.maximum
                , Aria.valueNow stock.current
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
    in
    H.div
        [ A.css
            [ S.col
            , S.g1
            ]
        ]
        (contents ++ notice)


headerStyles : List Css.Style
headerStyles =
    [ S.justifySpaceBetween
    , S.flexWrap
    , S.g1
    ]
