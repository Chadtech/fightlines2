module Fightlines.View.GameMenu exposing
    ( Msg(..)
    , buttonHtmlId
    , closeButtonHtmlId
    , dialog
    , dialogHtmlId
    , headerHtmlId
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
    }



----------------------------------------------------------------
-- VIEW --
----------------------------------------------------------------


buttonHtmlId : String
buttonHtmlId =
    "game-menu-button"


headerHtmlId : String
headerHtmlId =
    "game-header"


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

        layout : Css.Style
        layout =
            if config.mobile then
                mobileColumns config.finances

            else
                desktopColumns config.finances

        contents : List (Html Msg)
        contents =
            if config.mobile then
                [ menu
                , Matchup.mobileNames config.matchup
                , turnStatus
                , mobileCash config.finances
                , chat
                ]

            else
                let
                    standaloneLogo : Html Msg
                    standaloneLogo =
                        if config.finances == Nothing then
                            logo

                        else
                            H.text ""

                    status : Html Msg
                    status =
                        desktopStatus config.finances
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
        [ A.id headerHtmlId
        , Aria.label "game header"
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


mobileColumns : Maybe Finances.Status -> Css.Style
mobileColumns finances =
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
            case finances of
                Nothing ->
                    "2fr"

                Just _ ->
                    "1.5fr"
    in
    S.batch
        [ S.minW0
        , columns nameSpace
        , S.belowWidth 699 [ S.g1 ]
        , S.childButtons [ S.minH11 ]
        ]


desktopColumns : Maybe Finances.Status -> Css.Style
desktopColumns finances =
    let
        center : String
        center =
            case finances of
                Just _ ->
                    "minmax(0, max-content)"

                Nothing ->
                    "minmax(0, 6rem) 4.5rem"
    in
    S.batch
        [ S.bgGray1
        , S.outdent
        , S.borderT0
        , S.py1
        , S.px1p5
        , S.gridColumns
            ("minmax(0, 8rem) minmax(0, 4.5rem) "
                ++ center
                ++ " minmax(0, 4.5rem) minmax(0, 8rem)"
            )
        ]


desktopStatus :
    Maybe Finances.Status
    -> { turn : Html msg, logoAndTurn : Html msg }
    -> Html msg
desktopStatus finances center =
    case finances of
        Just cash ->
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
                [ desktopCash cash
                , center.logoAndTurn
                ]

        Nothing ->
            center.turn


cashTitle : Finances.Status -> String
cashTitle cash =
    "cash "
        ++ Purse.label cash.balance
        ++ " · estimated income "
        ++ Dollars.label cash.estimatedIncome
        ++ " per turn"


desktopCash : Finances.Status -> Html msg
desktopCash cash =
    H.span
        [ A.title (cashTitle cash)
        , A.css
            [ S.bgNightwood3
            , S.textGreen1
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
            [ H.text ("cash " ++ Purse.label cash.balance) ]
        ]


mobileCash : Maybe Finances.Status -> Html msg
mobileCash finances =
    case finances of
        Nothing ->
            H.div [] []

        Just cash ->
            H.span
                [ A.title (cashTitle cash)
                , A.css
                    [ S.row
                    , S.justifySelfCenter
                    , S.tabularNums
                    , S.noWrap
                    , S.bgNightwood3
                    , S.indentStrong
                    , mobileInset
                    , S.g2
                    , S.textGreen1
                    ]
                ]
                [ H.text "cash "
                , H.span
                    []
                    [ H.text (Purse.label cash.balance) ]
                ]


incomeSummary : Maybe Dollars -> Html msg
incomeSummary estimate =
    case estimate of
        Nothing ->
            H.text ""

        Just cash ->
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
                [ H.text "estimated per turn"
                , H.span
                    [ A.css [ S.textGreen1 ] ]
                    [ H.text (Dollars.label cash) ]
                ]


dialog :
    { surrender : TurnControls.SurrenderState
    , mobile : Bool
    , cashIncome : Maybe Dollars
    }
    -> Dialog Msg
dialog config =
    let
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
            [ incomeSummary config.cashIncome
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
        , Dialog.footer
            [ Button.primary "keep fighting" ResignationCanceled
                |> Button.withHtmlId resignationCancelButtonHtmlId
                |> Button.toHtml
            , Button.danger confirmLabel ResignationConfirmed
                |> Button.toHtml
            ]
        ]
