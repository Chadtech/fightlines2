module Game.Dollars exposing
    ( Dollars
    , fromInt
    , incomeLabel
    , label
    , toInt
    )

{-| An amount in whole dollars.
-}


type Dollars
    = Dollars Int


fromInt : Int -> Dollars
fromInt =
    Dollars


toInt : Dollars -> Int
toInt (Dollars amount) =
    amount


label : Dollars -> String
label (Dollars amount) =
    "$" ++ groupDigits (String.fromInt amount)


incomeLabel : Dollars -> String
incomeLabel ((Dollars amount) as dollars) =
    if amount > 0 then
        "+" ++ label dollars

    else
        label dollars


groupDigits : String -> String
groupDigits digits =
    if String.length digits <= 3 then
        digits

    else
        groupDigits (String.dropRight 3 digits)
            ++ ","
            ++ String.right 3 digits
