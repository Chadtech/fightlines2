module Game.Purse exposing
    ( Purse
    , dollars
    , fromDollars
    , label
    )

import Game.Dollars as Dollars exposing (Dollars)


{-| A player's accumulated balance in dollars.
-}
type Purse
    = Purse Dollars


fromDollars : Dollars -> Purse
fromDollars =
    Purse


dollars : Purse -> Dollars
dollars (Purse amount) =
    amount


label : Purse -> String
label =
    dollars >> Dollars.label
