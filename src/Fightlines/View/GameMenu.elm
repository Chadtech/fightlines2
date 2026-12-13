module Fightlines.View.GameMenu exposing
    ( Msg(..)
    , buttonHtmlId
    , closeButtonHtmlId
    , dialog
    , dialogHtmlId
    , panel
    , resignationCancelButtonHtmlId
    , resignationDialog
    , resignationDialogHtmlId
    )

import Browser.Dom
import Css
import Fightlines.View.Matchup as Matchup
import Game.Dollars as Dollars exposing (Dollars)
import Game.Finances as Finances
import Game.FuelReserve as FuelReserve
import Game.Matchup
    exposing
        ( Matchup
        )
import Game.Purse as Purse
import Game.View.TurnControls as TurnControls
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Style as S
import View.Aria as Aria
import View.Button as Button exposing (Button)
import View.Dialog as Dialog exposing (Dialog)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type Msg
    = OpenClicked
    | ChatClicked
    | SettingsClicked
    | DevPanelClicked
    | FeedbackClicked
    | AboutClicked
    | CloseClicked
    | FocusReturned (Result Browser.Dom.Error ())
    | ResignationConfirmed
    | ResignationCanceled
    | SurrenderClicked
    | HomeClicked


type alias Panel =
    { enabled : Bool
    , turnNumber : Int
    , mobile : Bool
    , matchup : Matchup
    , finances : Maybe Finances.Status
    , fuelReserve : Maybe FuelReserve.Status
    }


type alias Resources =
    { cash : Maybe Resource
    , fuel : Maybe Resource
    }


type alias Resource =
    { label : String
    , balance : String
    , estimate : String
    , color : Css.Style
    }



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


buttonHtmlId : String
buttonHtmlId =
    "game-menu-button"


chatButtonHtmlId : String
chatButtonHtmlId =
    "game-chat-button"


dialogHtmlId : String
dialogHtmlId =
    "game-menu"


closeButtonHtmlId : String
closeButtonHtmlId =
    dialogHtmlId ++ "-close"


resignationCancelButtonHtmlId : String
resignationCancelButtonHtmlId =
    resignationDialogHtmlId ++ "-cancel"


panel : Panel -> Html Msg
panel config =
    let
        headerButton : String -> Msg -> String -> Html Msg
        headerButton label onClick htmlId =
            let
                button : Button Msg
                button =
                    if config.enabled then
                        Button.secondary label onClick

                    else
                        Button.disabled label
            in
            button
                |> Button.small
                |> Button.fullWidth
                |> Button.withHtmlId htmlId
                |> Button.toHtml

        menu : Html Msg
        menu =
            headerButton "menu" OpenClicked buttonHtmlId

        chat : Html Msg
        chat =
            headerButton "chat" ChatClicked chatButtonHtmlId

        turnLabel : String
        turnLabel =
            "turn " ++ String.fromInt config.turnNumber

        turnStatus : Html Msg
        turnStatus =
            H.span
                [ Aria.role Aria.Status
                , A.title turnLabel
                , A.css
                    [ S.bgNightwood3
                    , S.textGray5
                    , S.indentStrong
                    , S.tabularNums
                    , S.textAlignCenter
                    , S.textEllipsis
                    , S.when config.mobile [ mobileInset ]
                    , S.when (not config.mobile)
                        [ S.py0p5
                        , S.px1
                        , S.minH7p5
                        ]
                    ]
                ]
                [ H.text turnLabel ]

        logo : Html Msg
        logo =
            H.img
                [ A.src "assets/fightlines-logo-v1.png"
                , A.alt "fightlines"
                , A.css
                    [ S.block
                    , S.w16
                    , S.maxWFull
                    , S.hAuto
                    , S.justifySelfCenter
                    ]
                ]
                []

        logoAndTurn : Html Msg
        logoAndTurn =
            H.div
                [ A.css
                    [ S.row
                    , S.shrink0
                    , S.itemsCenter
                    , S.justifyCenter
                    , S.g1
                    ]
                ]
                [ logo, turnStatus ]

        resources : Resources
        resources =
            { cash = Maybe.map financialStatus config.finances
            , fuel = Maybe.map fuelStatus config.fuelReserve
            }

        layout : Css.Style
        layout =
            if config.mobile then
                mobileColumns resources

            else
                desktopColumns resources

        contents : List (Html Msg)
        contents =
            if config.mobile then
                [ menu
                , Matchup.mobileNames config.matchup
                , turnStatus
                , mobileResources resources
                , chat
                ]

            else
                let
                    standaloneLogo : Html Msg
                    standaloneLogo =
                        if resources.cash == Nothing then
                            logo

                        else
                            H.text ""

                    status : Html Msg
                    status =
                        desktopStatus resources
                            { turn = turnStatus
                            , logoAndTurn = logoAndTurn
                            }
                in
                [ Matchup.headerName
                    Matchup.Yours
                    config.matchup.you
                , menu
                , standaloneLogo
                , status
                , chat
                , Matchup.headerName
                    Matchup.Opposing
                    config.matchup.opponent
                ]
    in
    H.section
        [ Aria.label "game header"
        , A.css
            [ S.grid
            , S.itemsCenter
            , S.justifyCenter
            , S.g2
            , S.maxWFull
            , layout
            , S.childButtons
                [ S.disabled [ S.outdentStrong ] ]
            ]
        ]
        contents


mobileInset : Css.Style
mobileInset =
    S.batch
        [ S.lineHeight1
        , S.py1
        , S.px1p5
        , S.belowWidth 699 [ S.px1 ]
        ]


stackBalances : Resources -> List Css.Style -> Css.Style
stackBalances resources styles =
    S.when
        ((resources.cash /= Nothing) && (resources.fuel /= Nothing))
        [ S.belowWidth 639 styles ]


mobileColumns : Resources -> Css.Style
mobileColumns resources =
    let
        button : String
        button =
            "clamp(2.75rem, 7vw, 3.5rem)"

        columns : String -> Css.Style
        columns names =
            S.gridColumns
                (button
                    ++ " minmax(0, "
                    ++ names
                    ++ ") max-content minmax(max-content, 1fr) "
                    ++ button
                )

        nameSpace : String
        nameSpace =
            case ( resources.cash, resources.fuel ) of
                ( Just _, Just _ ) ->
                    "1fr"

                ( Nothing, Nothing ) ->
                    "2fr"

                _ ->
                    "1.5fr"
    in
    S.batch
        [ S.minW0
        , columns nameSpace
        , stackBalances resources [ columns "1.5fr" ]
        , S.belowWidth 699 [ S.g1 ]
        , S.childButtons [ S.minH11 ]
        ]


desktopColumns : Resources -> Css.Style
desktopColumns resources =
    let
        statusColumn : String
        statusColumn =
            if (resources.cash /= Nothing) || (resources.fuel /= Nothing) then
                "minmax(0, max-content)"

            else
                "4.5rem"

        logoColumn : String
        logoColumn =
            if resources.cash == Nothing then
                "minmax(0, 6rem) "

            else
                ""
    in
    S.batch
        [ S.bgGray1
        , S.outdent
        , S.borderT0
        , S.py1
        , S.px1p5
        , S.gridColumns
            ("minmax(0, 8rem) minmax(0, 4.5rem) "
                ++ logoColumn
                ++ statusColumn
                ++ " minmax(0, 4.5rem) minmax(0, 8rem)"
            )
        ]


desktopStatus :
    Resources
    -> { turn : Html msg, logoAndTurn : Html msg }
    -> Html msg
desktopStatus resources center =
    let
        readouts : List (Html msg) -> Html msg
        readouts =
            H.div
                [ A.css
                    [ S.row
                    , S.flexWrap
                    , S.itemsCenter
                    , S.justifyCenter
                    , S.g1
                    , S.minW0
                    ]
                ]
    in
    case ( resources.cash, resources.fuel ) of
        ( Just cash, Just fuel ) ->
            readouts
                [ resourceStatus cash
                , center.logoAndTurn
                , resourceStatus fuel
                ]

        ( Nothing, Just fuel ) ->
            readouts
                [ center.turn
                , resourceStatus fuel
                ]

        ( Just cash, Nothing ) ->
            readouts
                [ resourceStatus cash
                , center.logoAndTurn
                ]

        ( Nothing, Nothing ) ->
            center.turn


financialStatus : Finances.Status -> Resource
financialStatus finances =
    { label = "cash"
    , balance = Purse.label finances.balance
    , estimate = Dollars.label finances.estimatedIncome
    , color = S.textGreen1
    }


fuelStatus : FuelReserve.Status -> Resource
fuelStatus reserve =
    { label = "fuel"
    , balance = String.fromInt reserve.balance
    , estimate = fuelLabel reserve.incomePerTurn
    , color = S.textRed1Light
    }


fuelLabel : Int -> String
fuelLabel amount =
    String.fromInt amount ++ " fuel"


resourceTitle : Resource -> String
resourceTitle resource =
    resource.label
        ++ " "
        ++ resource.balance
        ++ " · estimated income "
        ++ resource.estimate
        ++ " per turn"


resourceStatus : Resource -> Html msg
resourceStatus resource =
    H.span
        [ A.title (resourceTitle resource)
        , A.css
            [ S.bgNightwood3
            , resource.color
            , S.indentStrong
            , S.tabularNums
            , S.col
            , S.justifyCenter
            , S.textAlignCenter
            , S.minW0
            , S.maxWFull
            , S.py0p5
            , S.px1
            , S.minH7p5
            ]
        ]
        [ H.span
            [ A.css [ S.wrapAnywhere ] ]
            [ H.text (resource.label ++ " " ++ resource.balance) ]
        ]


mobileResources : Resources -> Html msg
mobileResources resources =
    let
        balances : List Resource
        balances =
            List.filterMap identity [ resources.cash, resources.fuel ]

        inset : Resource -> Html msg
        inset resource =
            H.span
                [ A.title (resourceTitle resource)
                , A.css
                    [ S.row
                    , S.justifySpaceBetween
                    , S.bgNightwood3
                    , S.indentStrong
                    , mobileInset
                    , S.g2
                    , resource.color
                    , stackBalances resources
                        [ S.p0
                        , S.px1
                        ]
                    ]
                ]
                [ H.text (resource.label ++ " ")
                , H.span
                    []
                    [ H.text resource.balance ]
                ]
    in
    H.div
        [ A.css
            [ S.row
            , S.justifySelfCenter
            , S.tabularNums
            , S.noWrap
            , S.g2
            , S.belowWidth 699 [ S.g1 ]
            , stackBalances resources
                [ S.col
                , S.g1
                ]
            ]
        ]
        (List.map inset balances)


incomeEstimates : Maybe Dollars -> Maybe Int -> List (Html msg)
incomeEstimates cash fuel =
    let
        amount : Css.Style -> String -> Html msg
        amount color label =
            H.span
                [ A.css [ color ] ]
                [ H.text label ]
    in
    List.filterMap identity
        [ Maybe.map (Dollars.label >> amount S.textGreen1) cash
        , Maybe.map (fuelLabel >> amount S.textRed1Light) fuel
        ]


incomeSummary : List (Html msg) -> Html msg
incomeSummary estimates =
    if List.isEmpty estimates then
        H.text ""

    else
        H.div
            [ A.css
                [ Css.property "grid-column" "1 / -1"
                , S.row
                , S.flexWrap
                , S.justifyCenter
                , S.g3
                , S.p1
                , S.bgNightwood3
                , S.indentStrong
                , S.textGray5
                , S.tabularNums
                ]
            ]
            (H.text "estimated per turn" :: estimates)


dialog :
    { surrender : TurnControls.SurrenderState
    , mobile : Bool
    , cashIncome : Maybe Dollars
    , fuelProduction : Maybe Int
    }
    -> Dialog Msg
dialog config =
    let
        estimates : List (Html Msg)
        estimates =
            incomeEstimates config.cashIncome config.fuelProduction

        homeButton : Button Msg
        homeButton =
            if config.surrender == TurnControls.SurrenderPending then
                Button.disabled "home"

            else
                Button.secondary "home" HomeClicked

        surrender : Html Msg
        surrender =
            if config.mobile then
                TurnControls.menuSurrender
                    SurrenderClicked
                    config.surrender

            else
                H.text ""

        layoutStyles : List Css.Style
        layoutStyles =
            if config.mobile then
                [ S.grid
                , S.gridColumns "repeat(3, minmax(0, 1fr))"
                , S.maxW128
                , S.mAuto
                , S.shrink0
                , S.g2
                , S.childButtons
                    [ Css.property "min-height" "clamp(2.75rem, 15dvh, 5rem)"
                    , Css.lastChild
                        [ Css.property "grid-column" "1 / -1" ]
                    ]
                ]

            else
                []
    in
    Dialog.make dialogHtmlId
        "menu"
        CloseClicked
        [ H.div
            [ A.css
                [ S.col
                , S.g3
                , S.wFull
                , S.selfCenter
                , S.batch layoutStyles
                ]
            ]
            [ incomeSummary estimates
            , Button.secondary "settings" SettingsClicked
                |> Button.fullWidth
                |> Button.toHtml
            , Button.secondary "dev panel" DevPanelClicked
                |> Button.fullWidth
                |> Button.toHtml
            , Button.secondary "feedback" FeedbackClicked
                |> Button.fullWidth
                |> Button.toHtml
            , Button.secondary "about" AboutClicked
                |> Button.fullWidth
                |> Button.toHtml
            , homeButton
                |> Button.fullWidth
                |> Button.toHtml
            , surrender
            , Button.primary "close" CloseClicked
                |> Button.withHtmlId closeButtonHtmlId
                |> Button.fullWidth
                |> Button.toHtml
            ]
        ]


resignationDialogHtmlId : String
resignationDialogHtmlId =
    "confirm-resignation"


resignationDialog : { goingHome : Bool } -> Dialog Msg
resignationDialog config =
    let
        explanation : String
        explanation =
            if config.goingHome then
                "going home will surrender this game. your opponent will win, and this cannot be undone."

            else
                "your opponent will win, and this cannot be undone."

        confirmLabel : String
        confirmLabel =
            if config.goingHome then
                "surrender and go home"

            else
                "surrender"
    in
    Dialog.make resignationDialogHtmlId
        "surrender?"
        ResignationCanceled
        [ H.p
            []
            [ H.text explanation ]
        , Button.primary "keep fighting" ResignationCanceled
            |> Button.fullWidth
            |> Button.withHtmlId resignationCancelButtonHtmlId
            |> Button.toHtml
        , Button.danger confirmLabel ResignationConfirmed
            |> Button.fullWidth
            |> Button.toHtml
        ]
