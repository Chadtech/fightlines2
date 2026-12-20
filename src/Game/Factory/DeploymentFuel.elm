module Game.Factory.DeploymentFuel exposing
    ( Allocation
    , allocate
    , available
    , empty
    , forLoading
    , forVehicle
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Dict exposing (Dict)
import Game.Building as Building exposing (Building)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.QueuedUnit exposing (QueuedUnit)
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.Supply as Supply
import Game.Unit exposing (Unit)
import Game.Unit.Fuel as Fuel exposing (Fuel)
import Game.UnitId exposing (UnitId)
import Game.UnitStats as UnitStats exposing (UnitStats)
import Util.List as ListUtil


type alias Stock =
    Dict Coordinate.Key Int


type alias Transfer =
    { amount : Int
    , remaining : Stock
    }


type Allocation
    = Allocation
        { remaining : Stock
        , vehicles : List Delivery
        }


type alias Delivery =
    { id : UnitId
    , amount : Int
    }


empty : Allocation
empty =
    Allocation { remaining = Dict.empty, vehicles = [] }


{-| Reserve the exact drum orders first. Vehicles then draw from
friendly refineries in saved order. Include a truck being placed
so its cargo picker can only offer fuel left after filling it.
-}
allocate :
    { player : PlayerNumber
    , buildings : List Building
    , orders : List PlannedOrder
    , plan : Plan
    , queue : List QueuedUnit
    , stats : List UnitStats
    , active : Maybe { a | unit : Unit, preload : Maybe Plan.Preload }
    }
    -> Allocation
allocate context =
    let
        opening : Building -> Maybe ( Coordinate.Key, Int )
        opening building =
            if
                (building.kind == BuildingKind.Refinery)
                    && (building.owner == Just context.player)
                    && not (Building.isDestroyed building)
            then
                Maybe.map
                    (\stock ->
                        ( Coordinate.key building.position
                        , stock.current
                        )
                    )
                    building.stock

            else
                Nothing

        reserve : Coordinate -> Int -> Stock -> Stock
        reserve position amount =
            Dict.update (Coordinate.key position)
                (Maybe.map (\stock -> max 0 (stock - amount)))

        reserveOrder : PlannedOrder -> Stock -> Stock
        reserveOrder order stock =
            case PlannedOrder.refineryFuel order of
                Just amount ->
                    reserve (PlannedOrder.destination order) amount stock

                Nothing ->
                    stock

        reserveDeployment : Plan.Deployment -> Stock -> Stock
        reserveDeployment deployment stock =
            case deployment.order of
                Plan.LoadDrums _ load _ ->
                    reserve (Plan.finalPosition deployment) load.fuel stock

                _ ->
                    stock

        deployments : List Plan.Deployment
        deployments =
            Plan.deployments context.plan

        openingStock : Stock
        openingStock =
            List.filterMap opening context.buildings
                |> Dict.fromList

        unreserved : Stock
        unreserved =
            List.foldl reserveDeployment
                (List.foldl reserveOrder openingStock context.orders)
                deployments

        fill : UnitId -> Maybe Plan.Preload -> Allocation -> Allocation
        fill id preload allocation =
            case ListUtil.find (\unit -> unit.id == id) context.queue of
                Just unit ->
                    case
                        UnitStats.forKind unit.kind context.stats
                            |> Maybe.andThen .fuel
                    of
                        Just fuel ->
                            draw unit fuel.maximum (Plan.drumFuel preload) allocation

                        Nothing ->
                            allocation

                Nothing ->
                    allocation

        saved : Allocation
        saved =
            List.foldl (\entry -> fill entry.unitId entry.preload)
                (Allocation { remaining = unreserved, vehicles = [] })
                deployments
    in
    case context.active of
        Just draft ->
            fill draft.unit.id draft.preload saved

        Nothing ->
            saved


linked : Coordinate -> Coordinate.Key -> Bool
linked factory ( x, y ) =
    (abs (factory.x - x) <= 1) && (abs (factory.y - y) <= 1)


draw : QueuedUnit -> Int -> Int -> Allocation -> Allocation
draw unit capacity drums (Allocation allocation) =
    let
        takeFuel : Coordinate.Key -> Int -> Transfer -> Transfer
        takeFuel key stock transfer =
            let
                amount : Int
                amount =
                    min stock (capacity + drums - transfer.amount)
            in
            if (amount > 0) && linked unit.factory key then
                { amount = transfer.amount + amount
                , remaining = Dict.insert key (stock - amount) transfer.remaining
                }

            else
                transfer

        -- Dict.foldl visits the same (x, y) order as the server.
        delivery : Transfer
        delivery =
            Dict.foldl takeFuel
                (Transfer 0 allocation.remaining)
                allocation.remaining
    in
    Allocation
        { remaining = delivery.remaining
        , vehicles = Delivery unit.id (min capacity delivery.amount) :: allocation.vehicles
        }


available : Coordinate -> Allocation -> Int
available factory (Allocation allocation) =
    let
        include : Coordinate.Key -> Int -> Int -> Int
        include key stock total =
            if linked factory key then
                total + stock

            else
                total
    in
    Dict.foldl include 0 allocation.remaining


forVehicle : Allocation -> QueuedUnit -> Fuel -> Fuel
forVehicle ((Allocation allocation) as supply) unit fuel =
    case
        ListUtil.find
            (\delivery -> delivery.id == unit.id)
            allocation.vehicles
    of
        Just delivery ->
            Fuel.setCurrent delivery.amount fuel

        Nothing ->
            Fuel.setCurrent
                (min fuel.maximum (available unit.factory supply))
                fuel


forLoading : Allocation -> List Building -> List Building
forLoading (Allocation allocation) =
    let
        adjust : Building -> Building
        adjust building =
            case Dict.get (Coordinate.key building.position) allocation.remaining of
                Just current ->
                    let
                        remaining : Supply.Stock -> Supply.Stock
                        remaining stock =
                            { stock | current = current }
                    in
                    { building | stock = Maybe.map remaining building.stock }

                Nothing ->
                    building
    in
    List.map adjust
