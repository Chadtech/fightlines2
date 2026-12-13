module Game.Finances exposing
    ( Finances
    , Status
    , openingSelection
    , selection
    , status
    )

import Api.Object
import Api.Object.GameSnapshot as SnapshotApi
import Api.Object.OpeningResources as OpeningApi
import Game.Dollars as Dollars exposing (Dollars)
import Game.Purse as Purse exposing (Purse)
import Graphql.SelectionSet as SS exposing (SelectionSet)


type alias Finances =
    { balance : Purse
    , estimatedIncome : Maybe Dollars
    }


type alias Status =
    { balance : Purse
    , estimatedIncome : Dollars
    }


selection : SelectionSet Finances Api.Object.GameSnapshot
selection =
    fromFields SnapshotApi.purse SnapshotApi.cityIncomeEstimate


openingSelection : SelectionSet Finances Api.Object.OpeningResources
openingSelection =
    fromFields OpeningApi.purse OpeningApi.cashIncomeEstimate


fromFields :
    SelectionSet Int scope
    -> SelectionSet (Maybe Int) scope
    -> SelectionSet Finances scope
fromFields purse income =
    SS.succeed Finances
        |> SS.with
            (SS.map
                (Dollars.fromInt >> Purse.fromDollars)
                purse
            )
        |> SS.with (SS.map (Maybe.map Dollars.fromInt) income)


status : Finances -> Maybe Status
status finances =
    Maybe.map (Status finances.balance) finances.estimatedIncome
