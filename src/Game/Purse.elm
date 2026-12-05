module Game.Purse exposing
    ( Purse
    , Status
    , fromDollars
    , label
    , status
    )

import Game.Dollars as Dollars exposing (Dollars)


{-| A player's accumulated balance in dollars.
-}
type Purse
    = Purse Dollars


type alias Status =
    { balance : Purse
    , estimatedIncome : Dollars
    }


fromDollars : Dollars -> Purse
fromDollars =
    Purse


status : Purse -> Maybe Dollars -> Maybe Status
status balance =
    Maybe.map (Status balance)


label : Purse -> String
label (Purse dollars) =
    Dollars.label dollars
