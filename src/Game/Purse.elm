module Game.Purse exposing (Purse, fromDollars, label)

{-| A player's accumulated balance in dollars.
-}


type Purse
    = Purse Int


fromDollars : Int -> Purse
fromDollars =
    Purse


label : Purse -> String
label (Purse dollars) =
    "$" ++ String.fromInt dollars
