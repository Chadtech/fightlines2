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
import Css.Media
import Fightlines.View.Matchup as Matchup
import Game.Dollars as Dollars
import Game.Finances as Finances
import Game.Matchup
    exposing
        ( Matchup
        )
import Game.Purse as Purse exposing (Purse)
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
    | HomeClicked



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


panel :
    { enabled : Bool
    , turnNumber : Int
    , mobile : Bool
    , matchup : Matchup
    , finances : Maybe Finances.Status
    }
    -> Html Msg
panel config =
    let
        headerButton : String -> Msg -> Button Msg
        headerButton label onClick =
            if config.enabled then
                Button.secondary label onClick

            else
                Button.disabled label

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
                    , S.py0p5
                    , S.px1
                    , S.minH7p5
                    , S.when hasMobileFinances
                        [ S.shrink0
                        , S.grid
                        , S.alignContentCenter
                        ]
                    ]
                ]
                [ H.text turnLabel ]

        status : Html Msg
        status =
            case config.finances of
                Just finances ->
                    H.div
                        [ A.css
                            [ S.row
                            , S.when config.mobile [ S.itemsStretch ]
                            , S.when (not config.mobile)
                                [ S.flexWrap
                                , S.itemsCenter
                                ]
                            , S.justifyCenter
                            , S.g1
                            , S.minW0
                            ]
                        ]
                        [ turnStatus
                        , financialStatus config.mobile finances
                        ]

                Nothing ->
                    turnStatus

        desktopStatusColumn : String
        desktopStatusColumn =
            case config.finances of
                Just _ ->
                    "minmax(0, max-content)"

                Nothing ->
                    "4.5rem"

        hasMobileFinances : Bool
        hasMobileFinances =
            config.mobile && (config.finances /= Nothing)

        desktopPanel : Css.Style
        desktopPanel =
            S.batch
                [ S.bgGray1
                , S.outdent
                , S.borderT0
                , S.py1
                ]

        columns : Css.Style
        columns =
            if hasMobileFinances then
                mobileFinancesColumns

            else if config.mobile then
                Css.Media.withMediaQuery
                    [ "(min-width: 660px)" ]
                    [ S.gridColumns "minmax(0, 1fr) minmax(0, 4rem) minmax(0, 5rem) 4.5rem minmax(0, 4rem) minmax(0, 1fr)" ]

            else
                S.gridColumns
                    ("minmax(0, 8rem) minmax(0, 4.5rem) minmax(0, 6rem) "
                        ++ desktopStatusColumn
                        ++ " minmax(0, 4.5rem) minmax(0, 8rem)"
                    )

        contents : List (Html Msg)
        contents =
            [ Matchup.headerName
                config.mobile
                Matchup.Yours
                config.matchup.you
            , headerButton "menu" OpenClicked
                |> Button.small
                |> Button.fullWidth
                |> Button.withHtmlId buttonHtmlId
                |> Button.toHtml
            , H.img
                [ A.src "assets/fightlines-logo-v1.png"
                , A.alt "fightlines"
                , A.css
                    [ S.block
                    , S.w16
                    , S.maxWFull
                    , S.hAuto
                    , S.justifySelfCenter
                    , S.when hasMobileFinances
                        [ S.displayNone
                        , wideFinancesHeader [ S.block ]
                        ]
                    ]
                ]
                []
            , status
            , headerButton "chat" ChatClicked
                |> Button.small
                |> Button.fullWidth
                |> Button.withHtmlId chatButtonHtmlId
                |> Button.toHtml
            , Matchup.headerName
                config.mobile
                Matchup.Opposing
                config.matchup.opponent
            ]
    in
    H.section
        [ Aria.label "game header"
        , A.css
            [ S.when (not config.mobile) [ desktopPanel ]
            , S.grid
            , S.gridColumns "minmax(0, 4.5rem) minmax(0, 6rem) minmax(0, 4.5rem) minmax(0, 4.5rem)"
            , columns
            , S.itemsCenter
            , S.justifyCenter
            , S.g2
            , S.px1p5
            , S.when hasMobileFinances [ S.g1, S.px1 ]
            , S.maxWFull
            , S.childButtons
                [ S.disabled
                    [ S.outdentStrong
                    ]
                ]
            ]
        ]
        contents


wideFinancesHeader : List Css.Style -> Css.Style
wideFinancesHeader =
    Css.Media.withMediaQuery [ "(min-width: 800px)" ]


mobileFinancesColumns : Css.Style
mobileFinancesColumns =
    let
        buttonColumn : String
        buttonColumn =
            "clamp(2.75rem, 9vw, 3.5rem)"

        statusAndChat : String
        statusAndChat =
            " minmax(0, max-content) " ++ buttonColumn

        playerColumn : String
        playerColumn =
            "minmax(0, 1fr)"

        withPlayers : String -> String
        withPlayers center =
            playerColumn ++ " " ++ center ++ " " ++ playerColumn
    in
    S.batch
        [ S.gridColumns (buttonColumn ++ statusAndChat)
        , Css.Media.withMediaQuery
            [ "(min-width: 660px) and (width < 800px)" ]
            [ S.gridColumns (withPlayers (buttonColumn ++ statusAndChat)) ]
        , wideFinancesHeader
            [ S.gridColumns
                (withPlayers
                    (buttonColumn ++ " 4rem" ++ statusAndChat)
                )
            ]
        ]


financialStatus : Bool -> Finances.Status -> Html msg
financialStatus mobile finances =
    let
        incomePerTurn : String
        incomePerTurn =
            Dollars.label finances.estimatedIncome ++ "/turn"

        layoutStyle : Css.Style
        layoutStyle =
            case mobile of
                True ->
                    S.batch
                        [ S.col
                        , S.lineHeight1
                        , S.minW0
                        ]

                False ->
                    S.batch
                        [ S.row
                        , S.flexWrap
                        ]

        lineStyle : Css.Style
        lineStyle =
            if mobile then
                S.batch [ S.maxWFull, S.textEllipsis ]

            else
                S.wrapAnywhere

        balanceLine : Purse -> Html msg
        balanceLine purse =
            let
                label : String
                label =
                    "cash " ++ Purse.label purse
            in
            H.span
                [ A.title label
                , A.css [ lineStyle ]
                ]
                [ H.text label ]

        incomeLine : Html msg
        incomeLine =
            H.span
                [ A.title ("estimated income " ++ incomePerTurn)
                , A.css
                    [ S.textGreen1
                    , lineStyle
                    ]
                ]
                [ H.text incomePerTurn ]

        lines : List (Html msg)
        lines =
            case finances.balance of
                Just purse ->
                    [ balanceLine purse, incomeLine ]

                Nothing ->
                    [ incomeLine ]
    in
    H.span
        [ A.css
            [ S.bgNightwood3
            , S.textGray5
            , S.indentStrong
            , S.tabularNums
            , layoutStyle
            , S.itemsCenter
            , S.justifyCenter
            , S.textAlignCenter
            , S.maxWFull
            , Css.property "column-gap" "0.5rem"
            , S.py0p5
            , S.px1
            , S.minH7p5
            ]
        ]
        lines


dialog : { resigning : Bool, mobile : Bool } -> Dialog Msg
dialog config =
    let
        homeButton : Button Msg
        homeButton =
            if config.resigning then
                Button.disabled "home"

            else
                Button.secondary "home" HomeClicked

        layoutStyles : List Css.Style
        layoutStyles =
            if config.mobile then
                [ S.grid
                , S.gridColumns "repeat(4, minmax(0, 1fr))"
                , S.maxW96
                , S.mAuto
                , S.shrink0
                , S.childButtons
                    [ Css.property "min-height" "clamp(2.75rem, 15dvh, 5rem)"
                    , S.fontSizeRem 1.25
                    , Css.property "grid-column" "span 2"
                    , Css.lastChild
                        [ Css.property "grid-column" "2 / 4"
                        ]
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
            [ Button.secondary "settings" SettingsClicked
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
