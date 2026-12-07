module Game.Finances exposing
    ( Finances
    , Status
    , estimatedCityIncome
    , selection
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Object
import Api.Object.GameSnapshot as SnapshotApi
import Api.Object.Scenario as ScenarioApi
import Game.Building as Building exposing (Building)
import Game.Dollars as Dollars exposing (Dollars)
import Game.Purse as Purse exposing (Purse)
import Graphql.SelectionSet as SS exposing (SelectionSet)


type alias Finances =
    { balance : Purse
    , incomePerCity : Dollars
    }


type alias Status =
    { balance : Maybe Purse
    , estimatedIncome : Dollars
    }


selection : SelectionSet Finances Api.Object.GameSnapshot
selection =
    SS.succeed Finances
        |> SS.with
            (SS.map
                (Dollars.fromInt >> Purse.fromDollars)
                SnapshotApi.purse
            )
        |> SS.with
            (SnapshotApi.scenario
                (SS.map Dollars.fromInt ScenarioApi.incomePerCity)
            )


estimatedCityIncome : PlayerNumber -> List Building -> Finances -> Maybe Dollars
estimatedCityIncome player buildings finances =
    let
        cities : List Building
        cities =
            List.filter (\building -> building.kind == BuildingKind.City) buildings

        earnsIncome : Building -> Bool
        earnsIncome city =
            (city.owner == Just player) && not (Building.isDestroyed city)
    in
    case cities of
        [] ->
            Nothing

        _ ->
            cities
                |> List.filter earnsIncome
                |> List.length
                |> (*) (Dollars.toInt finances.incomePerCity)
                |> Dollars.fromInt
                |> Just
