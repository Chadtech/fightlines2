module Game.FuelReserve exposing
    ( FuelReserve
    , Reservations
    , Status
    , openingSelection
    , reservationLabel
    , reservations
    , selection
    , status
    , usesRefineries
    )

import Api.Object
import Api.Object.GameSnapshot as SnapshotApi
import Api.Object.OpeningResources as OpeningApi
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Graphql.SelectionSet as SS exposing (SelectionSet)



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias FuelReserve =
    { balance : Int
    , incomePerTurn : Maybe Int
    }


type alias Status =
    { balance : Int
    , incomePerTurn : Int
    }


type alias Reservations =
    { available : Int
    , deployments : Int
    , truckLoads : Int
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


selection : SelectionSet FuelReserve Api.Object.GameSnapshot
selection =
    fromFields
        { balance = SnapshotApi.fuelReserve
        , income = SnapshotApi.refineryIncomeEstimate
        }


openingSelection : SelectionSet FuelReserve Api.Object.OpeningResources
openingSelection =
    fromFields
        { balance = OpeningApi.fuelReserve
        , income = OpeningApi.refineryIncomeEstimate
        }


fromFields :
    { balance : SelectionSet (Maybe Int) scope
    , income : SelectionSet (Maybe Int) scope
    }
    -> SelectionSet FuelReserve scope
fromFields fields =
    SS.succeed FuelReserve
        |> SS.with (SS.map (Maybe.withDefault 0) fields.balance)
        |> SS.with fields.income


status : FuelReserve -> Maybe Status
status reserve =
    Maybe.map (Status reserve.balance) reserve.incomePerTurn


{-| Recompute from saved orders so revoking a deployment or load
frees exactly its own fuel, even alongside a partially filled drum.
-}
reservations : FuelReserve -> Int -> List PlannedOrder -> Reservations
reservations reserve deployments orders =
    let
        truckLoads : Int
        truckLoads =
            orders
                |> List.filterMap PlannedOrder.refineryFuel
                |> List.sum
    in
    { available = max 0 (reserve.balance - deployments - truckLoads)
    , deployments = deployments
    , truckLoads = truckLoads
    }


reservationLabel : Reservations -> Maybe String
reservationLabel reserved =
    let
        deployment : String
        deployment =
            String.fromInt reserved.deployments ++ " fuel reserved for deployment"

        loading : String
        loading =
            String.fromInt reserved.truckLoads ++ " fuel reserved for truck loading"
    in
    case ( reserved.deployments, reserved.truckLoads ) of
        ( 0, 0 ) ->
            Nothing

        ( 0, _ ) ->
            Just loading

        ( _, 0 ) ->
            Just deployment

        _ ->
            Just (deployment ++ " · " ++ loading)


{-| A refinery scenario still reports income when production is zero.
-}
usesRefineries : FuelReserve -> Bool
usesRefineries reserve =
    reserve.incomePerTurn /= Nothing
