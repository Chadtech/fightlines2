module Fightlines.View.WelcomeBriefing exposing
    ( Msg(..)
    , Topic
    , buttonHtmlId
    , dialog
    , helpHtmlId
    )

import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind
import Api.Enum.UnitKind as UnitKind
import Fightlines.View.WelcomeBriefing.Illustration as Art exposing (Icon)
import Game.Building as Building exposing (Building)
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory as Factory
import Game.Factory.Price as Price
import Game.Map exposing (Map)
import Game.Unit exposing (Unit)
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Style as S
import View.Aria as Aria
import View.Button as Button
import View.Dialog as Dialog exposing (Dialog)
import View.InfoMarker as InfoMarker



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type Msg
    = HelpToggled Topic
    | Dismissed


type alias Details =
    { mapName : String
    , map : Map
    , player : PlayerNumber
    , buildings : List Building
    , units : List Unit
    , factory : Factory.Snapshot
    , cash : Dollars
    , turn : Int
    , help : Maybe Topic
    }


type Topic
    = Source
    | Loading
    | Delivery
    | Refueling
    | Depots
    | Exhaustion


type alias Tip =
    { topic : Topic
    , icon : Icon
    , title : String
    , text : String
    }


type alias Step =
    { title : String
    , description : String
    , tip : Tip
    }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


dialogHtmlId : String
dialogHtmlId =
    "welcome-briefing"


topicName : Topic -> String
topicName topic =
    case topic of
        Source ->
            "source"

        Loading ->
            "loading"

        Delivery ->
            "delivery"

        Refueling ->
            "refueling"

        Depots ->
            "depots"

        Exhaustion ->
            "exhaustion"


welcome : Html Msg
welcome =
    H.div
        [ A.css
            [ S.row
            , S.itemsCenter
            , S.g8
            , S.pb2
            , S.belowWidth 640 [ S.g4 ]
            , S.shortLandscape [ S.pb0 ]
            ]
        ]
        [ H.img
            [ A.src "assets/fightlines-logo-v1.png"
            , A.alt "fightlines"
            , A.css
                [ S.w40
                , S.hAuto
                , S.belowWidth 640 [ S.w32 ]
                , S.belowWidth 420 [ S.displayNone ]
                , S.shortLandscape [ S.displayNone ]
                ]
            ]
            []
        , H.p
            [ A.css [ S.textGray5 ] ]
            [ H.text "give orders, then choose "
            , H.span
                [ A.css [ S.textYellow5 ] ]
                [ H.text "submit turn" ]
            , H.text ". "
            , H.span
                [ A.css
                    [ S.block
                    , S.shortLandscape [ S.inlineBlock ]
                    ]
                ]
                [ H.text "both armies act at the same time." ]
            ]
        ]


helpButton :
    Details
    -> Topic
    -> String
    -> List (Html Msg)
    -> Html Msg
helpButton details topic label content =
    let
        selected : Bool
        selected =
            details.help == Just topic

        expanded : String
        expanded =
            if selected then
                "true"

            else
                "false"

        marker : Html Msg
        marker =
            H.span
                [ A.css
                    [ S.row
                    , S.roundedFull
                    , S.textGray4
                    , S.when selected
                        [ S.bgYellow4
                        , S.textGray0
                        ]
                    ]
                ]
                [ InfoMarker.toHtml ]

        children : List (Html Msg)
        children =
            content ++ [ marker ]
    in
    H.button
        [ A.id (buttonHtmlId topic)
        , A.type_ "button"
        , Aria.label label
        , A.attribute "aria-expanded" expanded
        , A.attribute "aria-controls" (helpHtmlId topic)
        , Ev.onClick (HelpToggled topic)
        , A.css
            [ S.row
            , S.itemsCenter
            , S.justifyCenter
            , S.g2
            , S.p0
            , S.border0
            , S.bgTransparent
            , S.textInherit
            , S.textLeft
            , S.minH7p5
            , S.minW11
            , S.pointerCursor
            , S.hover [ S.textYellow6 ]
            , S.focusVisible [ S.outlineYellow5 ]
            , S.coarsePointer [ S.minH11 ]
            , S.belowWidth 640 [ S.g1 ]
            ]
        ]
        children


helpPanel : Details -> Tip -> Html Msg
helpPanel details tip =
    let
        contents : List (Html Msg)
        contents =
            if details.help == Just tip.topic then
                [ H.div
                    [ A.css
                        [ S.row
                        , S.itemsCenter
                        , S.g3
                        , S.bgNightwood3
                        , S.indentStrong
                        , S.p3
                        , S.belowHeight 420 [ S.p2 ]
                        ]
                    ]
                    [ H.div
                        [ A.css
                            [ S.w16
                            , S.h16
                            , S.shrink0
                            ]
                        ]
                        [ Art.portrait details.player tip.icon ]
                    , H.p
                        [ A.css [ S.textGray5 ] ]
                        [ H.span
                            [ A.css
                                [ S.block
                                , S.textYellow5
                                ]
                            ]
                            [ H.text tip.title ]
                        , H.text tip.text
                        ]
                    ]
                ]

            else
                []
    in
    H.div
        [ A.id (helpHtmlId tip.topic)
        , A.tabindex -1
        , A.hidden (List.isEmpty contents)
        , A.css
            [ S.outlineNone
            , S.pb2
            ]
        ]
        contents


step : Details -> Int -> Step -> Html Msg
step details index item =
    let
        heading : List (Html Msg)
        heading =
            [ H.span
                []
                [ H.span
                    [ A.css [ S.textYellow5 ] ]
                    [ H.text (String.fromInt (index + 1) ++ ". ") ]
                , H.text item.title
                ]
            ]
    in
    H.section
        [ A.css [ S.minW0 ] ]
        [ H.h2
            [ A.css [ S.textGray5 ] ]
            [ helpButton details item.tip.topic item.title heading ]
        , H.p
            [ A.css [ S.textBalance ] ]
            [ H.text item.description ]
        ]


factoryStep : Int -> Step
factoryStep buildTurns =
    let
        duration : String
        duration =
            case buildTurns of
                1 ->
                    "one turn"

                2 ->
                    "two turns"

                _ ->
                    String.fromInt buildTurns ++ " turns"
    in
    { title = "use your factory"
    , description = "factories can make units and supplies."
    , tip =
        { topic = Source
        , icon = Art.Building BuildingKind.City
        , title = "each city earns $512 per turn."
        , text = "purchase a unit in the factory menu and it will be ready to deploy in " ++ duration ++ "."
        }
    }


depotStep : Step
depotStep =
    { title = "use a supply depot"
    , description = "supply depots hold crates for your units."
    , tip =
        { topic = Source
        , icon = Art.Building BuildingKind.Supply
        , title = "depots resupply nearby units at turn end."
        , text = "end on the depot or one square north, east, south or west of it. use a truck to take supplies farther."
        }
    }


loadingStep : { instruction : String, pickup : String } -> Step
loadingStep truck =
    { title = "load a truck"
    , description = truck.instruction
    , tip =
        { topic = Loading
        , icon = Art.Unit UnitKind.Truck
        , title = "trucks can carry up to two pieces of cargo."
        , text = truck.pickup
        }
    }


deliveryStep : Step
deliveryStep =
    { title = "unload cargo"
    , description = "trucks can transport troops and deliver critical supplies to the front line."
    , tip =
        { topic = Delivery
        , icon = Art.Cargo ResourceKind.Supply
        , title = "trucks can resupply nearby allies without unloading."
        , text = "at turn end, units draw supplies from crates and vehicles draw fuel from drums. either team can use crates and drums you drop beside your truck."
        }
    }


hasFactory : Details -> Bool
hasFactory details =
    List.any (Factory.isOwnedBy details.player) details.buildings


factoryLine : Details -> Bool -> Html Msg
factoryLine details hasTruck =
    let
        showTruck : Maybe Int -> String -> Html Msg
        showTruck readyOn instruction =
            steps details
                { source = BuildingKind.Factory
                , readyOn = readyOn
                , first = factoryStep details.factory.buildTurns
                , loading =
                    loadingStep
                        { instruction = instruction
                        , pickup = "they can pick up cargo from factories or from anywhere on the map."
                        }
                }

        queuedTruck : Maybe Int
        queuedTruck =
            details.factory.units
                |> List.filter (\unit -> unit.kind == UnitKind.Truck)
                |> List.map .turnsLeft
                |> List.minimum

        truckPrice : Maybe Dollars
        truckPrice =
            Price.costOf UnitKind.Truck details.factory.catalog

        earnsIncome : Building -> Bool
        earnsIncome building =
            isStanding BuildingKind.City building
                && (building.owner == Just details.player)
    in
    if hasTruck then
        showTruck Nothing
            "move a truck onto your factory to pick up units and supplies."

    else
        case ( queuedTruck, truckPrice ) of
            ( Just remaining, _ ) ->
                showTruck
                    (Just (details.turn + remaining))
                    "when your truck is ready, load units and supplies before deploying it."

            ( Nothing, Just price ) ->
                let
                    canBuy : Bool
                    canBuy =
                        Dollars.toInt details.cash >= Dollars.toInt price
                in
                if canBuy then
                    showTruck
                        (Just (details.turn + details.factory.buildTurns))
                        "buy a truck to transport units and supplies from your factory."

                else if List.any earnsIncome details.buildings then
                    showTruck Nothing
                        "save up for a truck, then load units and supplies at your factory."

                else
                    H.text ""

            ( Nothing, Nothing ) ->
                H.text ""


supplyLine : Details -> Html Msg
supplyLine details =
    let
        friendlyTruck : Unit -> Bool
        friendlyTruck unit =
            (unit.playerNumber == details.player)
                && (unit.kind == UnitKind.Truck)
                && not unit.destroyed

        hasTruck : Bool
        hasTruck =
            List.any friendlyTruck details.units

        hasDepot : Bool
        hasDepot =
            List.any (isStanding BuildingKind.Supply) details.buildings
    in
    if hasFactory details then
        factoryLine details hasTruck

    else if hasTruck && hasDepot then
        steps details
            { source = BuildingKind.Supply
            , readyOn = Nothing
            , first = depotStep
            , loading =
                loadingStep
                    { instruction = "move a truck onto a supply depot to load crates."
                    , pickup = "they can pick up crates at depots and carry troops or supplies from the battlefield."
                    }
            }

    else
        H.text ""


steps :
    Details
    ->
        { source : BuildingKind
        , readyOn : Maybe Int
        , first : Step
        , loading : Step
        }
    -> Html Msg
steps details line =
    let
        items : List Step
        items =
            [ line.first
            , line.loading
            , deliveryStep
            ]

        tips : List (Html Msg)
        tips =
            List.map (.tip >> helpPanel details) items
    in
    H.div
        []
        [ Art.supplyLine
            { player = details.player
            , theme = details.map.theme
            , source = line.source
            , readyOn = line.readyOn
            }
        , H.div
            [ A.css
                [ S.grid
                , S.gridColumns "repeat(3, minmax(0, 1fr))"
                , S.g4
                , S.pt1
                , S.pb2
                , S.belowWidth 640 [ S.g2 ]
                , S.belowWidth 540 [ S.gridCols1 ]
                ]
            ]
            (List.indexedMap (step details) items)
        , H.div
            []
            tips
        ]


isStanding : BuildingKind -> Building -> Bool
isStanding kind building =
    (building.kind == kind) && not (Building.isDestroyed building)


sourceRow :
    Details
    ->
        { building : BuildingKind
        , foreground : Icon
        , title : String
        , description : List (Html Msg)
        , tip : Tip
        }
    -> Html Msg
sourceRow details row =
    H.section
        []
        [ H.div
            [ A.css
                [ S.row
                , S.itemsCenter
                , S.g3
                , S.borderT
                , S.borderGray2
                , S.py2
                ]
            ]
            [ Art.pair details.player row.building row.foreground
            , H.div
                []
                [ H.h2
                    [ A.css [ S.textYellow5 ] ]
                    [ helpButton details
                        row.tip.topic
                        row.title
                        [ H.text row.title ]
                    ]
                , H.p
                    []
                    row.description
                ]
            ]
        , helpPanel details row.tip
        ]


refineries : Details -> Html Msg
refineries details =
    let
        friendly : Building -> Bool
        friendly building =
            isStanding BuildingKind.Refinery building
                && (building.owner == Just details.player)

        count : Int
        count =
            List.length (List.filter friendly details.buildings)

        production : String
        production =
            if count == 1 then
                "your refinery produces 64 fuel per turn"

            else
                "your " ++ String.fromInt count ++ " refineries each produce 64 fuel per turn"

        deployment : String
        deployment =
            if hasFactory details then
                "new vehicles draw fuel from refineries next to their factory. check available fuel before deploying. "

            else
                ""
    in
    if count == 0 then
        H.text ""

    else
        sourceRow details
            { building = BuildingKind.Refinery
            , foreground = Art.Cargo ResourceKind.Fuel
            , title = "refineries make fuel each turn"
            , description =
                [ H.text "tanks and trucks need fuel to move. park on or beside your refinery to refuel. stop a truck on its square to "
                , H.span
                    [ A.css [ S.textGray5 ] ]
                    [ H.text "load drums" ]
                , H.text "."
                ]
            , tip =
                { topic = Refueling
                , icon = Art.Unit UnitKind.Tank
                , title = production
                , text = deployment ++ "drums aboard a truck refuel it and friendly vehicles beside it at turn end."
                }
            }


depots : Details -> Html Msg
depots details =
    let
        supplies : List Building
        supplies =
            List.filter (isStanding BuildingKind.Supply) details.buildings

        fuel : Bool
        fuel =
            List.any (isStanding BuildingKind.Fuel) details.buildings

        centered : Bool
        centered =
            case supplies of
                [ depot ] ->
                    (depot.position.x * 2 + 1 == details.map.width)
                        && (depot.position.y * 2 + 1 == details.map.height)

                _ ->
                    False

        row :
            { resources : String
            , building : BuildingKind
            , foreground : Icon
            , tip : String
            }
            -> Html Msg
        row depot =
            let
                ( title, text ) =
                    if centered && not fuel then
                        ( "the supply depot is in the center of the map."
                        , "end your turn on or beside the depot to resupply. move a truck onto it to load crates."
                        )

                    else
                        ( "end your turn on or beside a depot to draw from it."
                        , depot.tip
                        )

                cargo : Icon
                cargo =
                    if List.isEmpty supplies then
                        Art.Cargo ResourceKind.Fuel

                    else
                        Art.Cargo ResourceKind.Supply
            in
            sourceRow details
                { building = depot.building
                , foreground = depot.foreground
                , title = "shared depots"
                , description =
                    [ H.text ("either team can use " ++ depot.resources ++ " depots. each depot has limited stock.") ]
                , tip =
                    { topic = Depots
                    , icon = cargo
                    , title = title
                    , text = text
                    }
                }
    in
    case ( supplies, fuel ) of
        ( [], False ) ->
            H.text ""

        ( [], True ) ->
            row
                { resources = "fuel"
                , building = BuildingKind.Fuel
                , foreground = Art.Cargo ResourceKind.Fuel
                , tip = "fuel depots refuel vehicles. move a truck onto a depot to load drums."
                }

        ( _ :: _, False ) ->
            row
                { resources = "supply"
                , building = BuildingKind.Supply
                , foreground = Art.Cargo ResourceKind.Supply
                , tip = "supply depots replenish nearby units. move a truck onto a depot to load crates."
                }

        ( _ :: _, True ) ->
            row
                { resources = "supply and fuel"
                , building = BuildingKind.Supply
                , foreground = Art.Building BuildingKind.Fuel
                , tip = "supply depots replenish units. fuel depots refuel vehicles. move a truck onto the matching depot to load crates or drums."
                }


warning : Details -> Html Msg
warning details =
    H.aside
        []
        [ H.div
            [ A.css
                [ S.row
                , S.itemsCenter
                , S.g3
                , S.borderT
                , S.borderGray2
                , S.pt3
                , S.textGray5
                ]
            ]
            [ H.div
                [ A.css
                    [ S.w11
                    , S.h11
                    , S.shrink0
                    ]
                ]
                [ Art.portrait details.player Art.Skull ]
            , H.p
                [ A.css [ S.flex1 ] ]
                [ H.text "every unit uses supplies each turn, even when holding."
                , H.span
                    [ A.css
                        [ S.block
                        , S.textBalance
                        ]
                    ]
                    [ H.span
                        [ A.css [ S.textYellow6 ] ]
                        [ H.text "at zero, it can't fight," ]
                    , H.text " and you must resupply it quickly or it will perish."
                    ]
                ]
            , helpButton details
                Exhaustion
                "how long do I have to resupply an exhausted unit?"
                []
            ]
        , helpPanel details
            { topic = Exhaustion
            , icon = Art.Skull
            , title = "you have two full turns to resupply an exhausted unit."
            , text = "select the unit to see how many turns remain. it recovers if it still has supplies after upkeep."
            }
        ]



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


helpHtmlId : Topic -> String
helpHtmlId topic =
    dialogHtmlId ++ "-help-" ++ topicName topic


buttonHtmlId : Topic -> String
buttonHtmlId topic =
    dialogHtmlId ++ "-button-" ++ topicName topic


dialog : Details -> Dialog Msg
dialog details =
    let
        cancelHelp : Dialog Msg -> Dialog Msg
        cancelHelp =
            case details.help of
                Just topic ->
                    Dialog.onCancel (HelpToggled topic)

                Nothing ->
                    identity
    in
    Dialog.make dialogHtmlId
        "before your first turn"
        Dismissed
        [ H.div
            [ A.css
                [ S.col
                , S.minH0
                , S.g3
                , S.p3
                , S.shortLandscape
                    [ S.g1
                    , S.px2
                    , S.py1
                    ]
                ]
            ]
            [ H.div
                [ Aria.label "game basics"
                , A.tabindex 0
                , A.css
                    [ S.minH0
                    , S.overflowAuto
                    , S.pr1
                    , S.lineHeight1p25
                    ]
                ]
                [ welcome
                , supplyLine details
                , refineries details
                , depots details
                , warning details
                ]
            , H.div
                [ A.css
                    [ S.shrink0
                    , S.borderT
                    , S.borderGray2
                    , S.pt3
                    , S.shortLandscape [ S.pt1 ]
                    ]
                ]
                [ Button.primary "got it — let's play" Dismissed
                    |> Button.toHtml
                ]
            ]
        ]
        |> Dialog.article { widthRem = 45.5 }
        |> Dialog.withCaption details.mapName
        |> cancelHelp
