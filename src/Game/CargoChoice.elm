module Game.CargoChoice exposing
    ( CargoChoice(..)
    , fits
    , stockIndices
    )

import Game.UnitId exposing (UnitId)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type CargoChoice
    = StockLoad Int
    | FactoryPassenger UnitId
    | FactoryDrum { index : Int, fuel : Int }
    | GroundLoad



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


{-| Ground freight, building stock and passengers each take one berth.
-}
fits : Int -> List CargoChoice -> Bool
fits room choices =
    List.length choices <= room


{-| Only stock cards draw from the building's supply.
-}
stockIndices : List CargoChoice -> List Int
stockIndices choices =
    let
        stockIndex : CargoChoice -> Maybe Int
        stockIndex choice =
            case choice of
                StockLoad index ->
                    Just index

                _ ->
                    Nothing
    in
    List.filterMap stockIndex choices
