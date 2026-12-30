module Fightlines.Page.GamePage.Menu exposing
    ( Menu(..)
    , ResignationDestination(..)
    , canNavigateFromMainMenu
    , cancelResignation
    , closeFactory
    , closeForSessionLoss
    , returnFocusHtmlId
    )

import Fightlines.View.FactoryDialog as FactoryDialog
import Fightlines.View.GameMenu as GameMenu
import Fightlines.View.MobileBattlefield as MobileBattlefield
import Fightlines.View.Settings as Settings
import Game.CargoChoice exposing (CargoChoice)
import Game.Coordinate exposing (Coordinate)
import Game.Factory.QueuedUnit exposing (QueuedUnit)
import Game.UnitId exposing (UnitId)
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
    | ChoosingFactoryTarget UnitId
    | FactoryOpen Coordinate FactoryDialog.Selection
    | LoadingTruck QueuedUnit (List CargoChoice)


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
        ChoosingFactoryTarget _ ->
            MenuClosed

        FactoryOpen _ _ ->
            MenuClosed

        LoadingTruck _ _ ->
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
