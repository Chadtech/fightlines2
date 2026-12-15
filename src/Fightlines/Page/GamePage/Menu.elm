module Fightlines.Page.GamePage.Menu exposing
    ( Menu(..)
    , ResignationDestination(..)
    , canNavigateFromMainMenu
    , cancelResignation
    , closeFactory
    , closeForSessionLoss
    , returnFocusHtmlId
    )

import Fightlines.View.GameMenu as GameMenu
import Fightlines.View.MobileBattlefield as MobileBattlefield
import Fightlines.View.Settings as Settings
import Game.Coordinate exposing (Coordinate)
import Game.Factory exposing (Deployable)
import Game.View.TurnControls as TurnControls



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type Menu
    = MenuClosed
    | MainMenu
    | MobileOrdersHelp
    | ConfirmingResignation ResignationDestination
    | FeedbackMenu
    | AboutMenu
    | SettingsMenu Settings.Tab
    | FactoryOpen Coordinate (Maybe Deployable)


type ResignationDestination
    = RemainInGame
    | GoHome


type alias ResignationCancellation =
    { menu : Menu
    , focusHtmlId : String
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


canNavigateFromMainMenu :
    Maybe ResignationDestination
    -> Menu
    -> Bool
canNavigateFromMainMenu pendingResignation menu =
    (menu == MainMenu) && (pendingResignation == Nothing)


cancelResignation : Bool -> Menu -> Maybe ResignationCancellation
cancelResignation mobile menu =
    case menu of
        ConfirmingResignation RemainInGame ->
            let
                previous : Menu
                previous =
                    if mobile then
                        MainMenu

                    else
                        MenuClosed
            in
            Just
                { menu = previous
                , focusHtmlId = TurnControls.surrenderButtonHtmlId
                }

        ConfirmingResignation GoHome ->
            Just
                { menu = MainMenu
                , focusHtmlId = GameMenu.closeButtonHtmlId
                }

        _ ->
            Nothing


closeFactory : Menu -> Menu
closeFactory menu =
    case menu of
        FactoryOpen _ _ ->
            MenuClosed

        _ ->
            menu


closeForSessionLoss : Menu -> Menu
closeForSessionLoss menu =
    case menu of
        ConfirmingResignation _ ->
            MenuClosed

        _ ->
            closeFactory menu


returnFocusHtmlId : Menu -> String
returnFocusHtmlId menu =
    case menu of
        MobileOrdersHelp ->
            MobileBattlefield.ordersHelpButtonHtmlId

        _ ->
            GameMenu.buttonHtmlId
