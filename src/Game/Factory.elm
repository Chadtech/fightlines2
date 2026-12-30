module Game.Factory exposing
    ( Crates
    , Deployable(..)
    , DeploymentAction(..)
    , DeploymentTarget
    , ExitBlocker(..)
    , ExitReservations
    , Observation
    , Production
    , ProductionSlots
    , Reinforcement
    , ReservationSource(..)
    , Reservations
    , SlotAvailability(..)
    , Snapshot
    , Transport
    , availableCash
    , canDeployCrate
    , cratesAt
    , deployPreview
    , deployedCrates
    , deploymentExitBlocker
    , deploymentTargets
    , destinationReservationAt
    , exitReservations
    , isOwnedBy
    , loadCrate
    , owns
    , parkedTruck
    , preloadFreight
    , previewUnit
    , productCost
    , productionAt
    , reinforcement
    , reservations
    , selection
    , slotAvailability
    , transport
    )

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.Direction as Facing
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind exposing (ResourceKind)
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.Object
import Api.Object.FactoryCrateStock as CrateApi
import Api.Object.FactorySnapshot as FactoryApi
import Dict exposing (Dict)
import Game.Building as Building exposing (Building)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Dollars as Dollars exposing (Dollars)
import Game.Factory.DeploymentFuel as DeploymentFuel
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.Price as Price exposing (Price)
import Game.Factory.QueuedUnit as QueuedUnit exposing (QueuedUnit)
import Game.Map as Map exposing (Map)
import Game.Movement as Movement
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.PlannedTransport as PlannedTransport
import Game.Purse as Purse exposing (Purse)
import Game.SpriteFacing as UnitSpriteFacing
import Game.Supply as Supply
import Game.Terrain exposing (Terrain)
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Location as Location
import Game.UnitId exposing (UnitId)
import Game.UnitStats as UnitStats exposing (UnitStats)
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Util.List as ListUtil


type alias Snapshot =
    { buildTurns : Int
    , productionSlots : Int
    , catalog : List Price
    , units : List QueuedUnit
    , cratePrice : Dollars
    , crateStock : List CrateStock
    }


type alias CrateStock =
    { factory : Coordinate
    , count : Int
    }


type alias Crates =
    { available : Int
    , refundable : List Int
    , loading : Int
    , deployments : List Plan.CrateDeployment
    }


type alias Observation =
    { stock : Snapshot
    , submitted : Plan
    }


type Deployable
    = StoredUnit UnitId
    | StoredCrate


type alias DeploymentTarget =
    { position : Coordinate
    , action : DeploymentAction
    }


type DeploymentAction
    = ChooseOrder
    | BoardParkedTruck UnitId
    | WaitForTruck


type alias Production =
    { building : List QueuedUnit
    , ready : List QueuedUnit
    , purchases : List ( Int, UnitKind )
    , slots : ProductionSlots
    }


type alias ProductionSlots =
    { used : Int
    , total : Int
    }


type SlotAvailability
    = Available
    | LastSlot
    | SlotsFull


type alias Reinforcement =
    { unit : Unit
    , deployment : Plan.Deployment
    , queued : QueuedUnit
    }


{-| Project only the final positions needed for boarding. These
holds never become battlefield orders or go into the submission.
-}
type alias Transport =
    { units : List Unit
    , orders : List PlannedOrder
    , reserved : List Coordinate
    }


type alias Reservations =
    { exits : ExitReservations
    , routes : List Reservation
    }


type ExitReservations
    = ExitReservations
        { occupied : Dict Coordinate.Key UnitId
        , planned : List Reservation
        , projected : Transport
        , boarding : List UnitId
        }


type ExitBlocker
    = ExitOutsideMap
    | ExitNotBesideFactory
    | ExitOccupied UnitId
    | ExitReserved ReservationSource
    | ExitImpassable Terrain
    | ExitMovementRuleMissing


type ReservationSource
    = StationaryUnit UnitId
    | UnitArrival UnitId
    | PassengerUnload { truckId : UnitId, passengerId : UnitId }
    | FactoryExit UnitId
    | FactoryDestination UnitId


type alias Reservation =
    { position : Coordinate
    , source : ReservationSource
    }


selection : SelectionSet Observation Api.Object.FactorySnapshot
selection =
    let
        crateStock : SelectionSet CrateStock Api.Object.FactoryCrateStock
        crateStock =
            SS.succeed CrateStock
                |> SS.with (CrateApi.factory Coordinate.selection)
                |> SS.with CrateApi.count

        stock : SelectionSet Snapshot Api.Object.FactorySnapshot
        stock =
            SS.succeed Snapshot
                |> SS.with FactoryApi.buildTurns
                |> SS.with FactoryApi.productionSlots
                |> SS.with (FactoryApi.catalog Price.selection)
                |> SS.with (FactoryApi.units QueuedUnit.selection)
                |> SS.with (SS.map Dollars.fromInt FactoryApi.cratePrice)
                |> SS.with (FactoryApi.crateStock crateStock)
    in
    SS.succeed Observation
        |> SS.with stock
        |> SS.with (FactoryApi.submitted Plan.selection)


owns : PlayerNumber -> List Building -> Coordinate -> Bool
owns player buildings position =
    List.any
        (\building -> (building.position == position) && isOwnedBy player building)
        buildings


isOwnedBy : PlayerNumber -> Building -> Bool
isOwnedBy player building =
    (building.kind == BuildingKind.Factory)
        && (building.owner == Just player)
        && not (Building.isDestroyed building)


{-| Keep the original indices for revocation across all products and factories.
-}
purchasesAt : Coordinate -> Plan -> List ( Int, Plan.Purchase )
purchasesAt factory plan =
    Plan.purchases plan
        |> List.indexedMap Tuple.pair
        |> List.filter (\( _, purchase ) -> purchase.factory == factory)


{-| Stored and newly purchased crates are interchangeable. A purchase
can be refunded only while enough stock remains for every assignment.
-}
cratesAt :
    Coordinate
    -> Snapshot
    -> Plan
    -> List PlannedOrder
    -> Crates
cratesAt factory snapshot plan orders =
    let
        stock : Maybe CrateStock
        stock =
            ListUtil.find
                (\entry -> entry.factory == factory)
                snapshot.crateStock

        ready : Int
        ready =
            Maybe.map .count stock |> Maybe.withDefault 0

        purchased : List Int
        purchased =
            purchasesAt factory plan
                |> List.filter (\( _, purchase ) -> purchase.product == Plan.SupplyCrate)
                |> List.map Tuple.first

        deployments : List Plan.CrateDeployment
        deployments =
            Plan.crateDeployments plan
                |> List.filter (\entry -> entry.factory == factory)

        loading : Int
        loading =
            let
                crates : Plan.Deployment -> Int
                crates deployment =
                    case QueuedUnit.findReady factory deployment.unitId snapshot.units of
                        Just _ ->
                            deployment.preload |> Maybe.map .crates |> Maybe.withDefault 0

                        Nothing ->
                            0
            in
            (Plan.deployments plan |> List.map crates |> List.sum) + pickups

        pickups : Int
        pickups =
            orders
                |> List.filter (PlannedOrder.destination >> (==) factory)
                |> List.filterMap PlannedOrder.factoryCargo
                |> List.map .crates
                |> List.sum

        available : Int
        available =
            ready + List.length purchased - loading - List.length deployments
    in
    { available = available
    , refundable = List.take available purchased
    , loading = loading
    , deployments = deployments
    }


{-| Include draft or submitted purchases alongside unfinished units.
The ready list never holds a production slot.
-}
productionAt : Coordinate -> Snapshot -> Plan -> Production
productionAt position stock plan =
    let
        ( ready, building ) =
            stock.units
                |> List.filter (QueuedUnit.atFactory position)
                |> List.partition QueuedUnit.isReady

        unitPurchase : ( Int, Plan.Purchase ) -> Maybe ( Int, UnitKind )
        unitPurchase ( index, purchase ) =
            case purchase.product of
                Plan.UnitProduct kind ->
                    Just ( index, kind )

                Plan.SupplyCrate ->
                    Nothing

        purchases : List ( Int, UnitKind )
        purchases =
            purchasesAt position plan
                |> List.filterMap unitPurchase
    in
    { building = building
    , ready = ready
    , purchases = purchases
    , slots =
        { used = List.length building + List.length purchases
        , total = stock.productionSlots
        }
    }


slotAvailability :
    ProductionSlots
    -> Plan.Product
    -> SlotAvailability
slotAvailability slots product =
    if product == Plan.SupplyCrate then
        Available

    else if slots.used >= slots.total then
        SlotsFull

    else if slots.used + 1 == slots.total then
        LastSlot

    else
        Available


productCost : Snapshot -> Plan.Product -> Maybe Dollars
productCost snapshot product =
    case product of
        Plan.UnitProduct kind ->
            Price.costOf kind snapshot.catalog

        Plan.SupplyCrate ->
            Just snapshot.cratePrice


availableCash : Purse -> Snapshot -> Plan -> Dollars
availableCash purse stock plan =
    let
        reserved : Int
        reserved =
            Plan.purchases plan
                |> List.filterMap
                    (.product >> productCost stock)
                |> List.map Dollars.toInt
                |> List.sum
    in
    Dollars.fromInt (Dollars.toInt (Purse.dollars purse) - reserved)


deploymentTargets :
    Map
    -> List Movement.Rule
    -> ExitReservations
    -> QueuedUnit
    -> Unit
    -> List DeploymentTarget
deploymentTargets map rules ((ExitReservations exits) as reserved) queued preview =
    let
        projected : Transport
        projected =
            exits.projected

        pickup : Coordinate -> Maybe DeploymentTarget
        pickup position =
            let
                passenger : Unit
                passenger =
                    Unit.setOnMap position preview

                boarding : Transport
                boarding =
                    { projected | units = passenger :: projected.units }

                occupant : Maybe UnitId
                occupant =
                    Dict.get (Coordinate.key position) exits.occupied

                -- Only riders who start aboard can share an exit.
                blocksPickup : ReservationSource -> Bool
                blocksPickup source =
                    case source of
                        PassengerUnload _ ->
                            True

                        FactoryExit _ ->
                            occupant == Nothing

                        _ ->
                            False

                action : Unit -> Maybe DeploymentAction
                action truck =
                    case occupant of
                        Nothing ->
                            Just WaitForTruck

                        Just id ->
                            if (id == truck.id) && staysParked projected.orders id then
                                Just (BoardParkedTruck id)

                            else
                                Nothing
            in
            if
                (queued.kind == UnitKind.Infantry)
                    && (position /= queued.factory)
                    && (reservationAt blocksPickup exits.planned position == Nothing)
                    && validBoarding boarding position
            then
                PlannedTransport.loadingTarget
                    projected.units
                    passenger
                    position
                    projected.orders
                    |> Maybe.andThen action
                    |> Maybe.map (DeploymentTarget position)

            else
                Nothing

        option : Coordinate -> Maybe DeploymentTarget
        option position =
            case deploymentExitBlocker map rules reserved queued position of
                Nothing ->
                    Just { position = position, action = ChooseOrder }

                Just (ExitOccupied _) ->
                    pickup position

                Just (ExitReserved (UnitArrival _)) ->
                    pickup position

                Just (ExitReserved (FactoryDestination _)) ->
                    pickup position

                _ ->
                    Nothing
    in
    List.filterMap option (factorySquares queued.factory)


deploymentExitBlocker :
    Map
    -> List Movement.Rule
    -> ExitReservations
    -> QueuedUnit
    -> Coordinate
    -> Maybe ExitBlocker
deploymentExitBlocker map rules (ExitReservations exits) unit =
    let
        reservedAt : Coordinate -> Maybe ReservationSource
        reservedAt =
            reservationAt (reservedByOther unit.id) exits.planned

        squares : List Coordinate
        squares =
            factorySquares unit.factory

        rule : Maybe Movement.Rule
        rule =
            Movement.ruleFor unit.kind rules

        outsideMap : Coordinate -> Bool
        outsideMap position =
            (position.x < 0)
                || (position.y < 0)
                || (position.x >= map.width)
                || (position.y >= map.height)

        blocker : Coordinate -> Maybe ExitBlocker
        blocker position =
            if outsideMap position then
                Just ExitOutsideMap

            else if not (List.member position squares) then
                Just ExitNotBesideFactory

            else
                case exitTerrainBlocker rule (Map.terrainAt map position) of
                    Just reason ->
                        Just reason

                    Nothing ->
                        case
                            ( Dict.get (Coordinate.key position) exits.occupied
                            , List.member unit.id exits.boarding
                            )
                        of
                            ( Just id, False ) ->
                                Just (ExitOccupied id)

                            _ ->
                                Maybe.map ExitReserved (reservedAt position)
    in
    blocker


fullCrate : Supply.Rules -> Supply.CargoStock
fullCrate rules =
    { kind = ResourceKind.Supply
    , current = rules.crateCapacity
    , maximum = rules.crateCapacity
    }


deployedCrates : Supply.Rules -> Plan -> List Supply.GroundCrate
deployedCrates rules plan =
    let
        crate : Plan.CrateDeployment -> Supply.GroundCrate
        crate placement =
            { position = placement.destination
            , stock = fullCrate rules
            }
    in
    List.map crate (Plan.crateDeployments plan)


loadCrate : Supply.CargoStock -> Unit -> Unit
loadCrate stock =
    Unit.mapResources
        (\resources ->
            { resources | supplyCargo = resources.supplyCargo ++ [ stock ] }
        )


preloadFreight : Supply.Rules -> Maybe Plan.Preload -> Unit -> Unit
preloadFreight rules preload unit =
    case preload of
        Nothing ->
            unit

        Just cargo ->
            let
                drum : Int -> Supply.CargoStock
                drum amount =
                    { kind = ResourceKind.Fuel
                    , current = amount
                    , maximum = rules.fuelDrumCapacity
                    }

                freight : List Supply.CargoStock
                freight =
                    List.repeat cargo.crates (fullCrate rules) ++ List.map drum cargo.drums
            in
            List.foldl loadCrate unit freight


canDeployCrate :
    Supply.Rules
    -> Map
    -> List Movement.Rule
    -> List Unit
    -> List PlannedOrder
    -> List Reinforcement
    -> Coordinate
    -> Bool
canDeployCrate supplyRules map rules units orders deploying =
    let
        projected : Transport
        projected =
            transport deploying units orders

        trucks : List Unit
        trucks =
            (units ++ List.map .unit deploying)
                |> List.filter (\unit -> unit.kind == UnitKind.Truck)

        route : Unit -> List Coordinate
        route truck =
            case ListUtil.find (\entry -> entry.unit.id == truck.id) deploying of
                Just entry ->
                    Plan.path entry.deployment

                Nothing ->
                    orders
                        |> ListUtil.find (\order -> order.unitId == truck.id)
                        |> Maybe.map PlannedOrder.path
                        |> Maybe.withDefault []

        available : Coordinate -> Bool
        available position =
            case ListUtil.find (\unit -> Unit.mapPosition unit == Just position) trucks of
                Nothing ->
                    True

                Just truck ->
                    PlannedTransport.canLoadAtDeparture
                        projected.units
                        truck
                        projected.orders
                        && Movement.canAffordFuel
                            rules
                            map
                            units
                            (loadCrate (fullCrate supplyRules) truck)
                            (route truck)
    in
    available


factorySquares : Coordinate -> List Coordinate
factorySquares factory =
    Direction.all
        |> List.map (Direction.step factory)
        |> (::) factory


exitTerrainBlocker : Maybe Movement.Rule -> Terrain -> Maybe ExitBlocker
exitTerrainBlocker movementRule terrain =
    case movementRule of
        Just rule ->
            let
                passable : Bool
                passable =
                    List.any
                        (\entry ->
                            (entry.terrain == terrain)
                                && (entry.cost > 0)
                                && (entry.cost <= rule.budget)
                        )
                        rule.terrainCosts
            in
            if passable then
                Nothing

            else
                Just (ExitImpassable terrain)

        Nothing ->
            Just ExitMovementRuleMissing


{-| A saved deployment claims its exit and destination for
other units. Neither claim should block its own validation.
-}
reservedByOther : UnitId -> ReservationSource -> Bool
reservedByOther id source =
    case source of
        FactoryExit owner ->
            owner /= id

        FactoryDestination owner ->
            owner /= id

        UnitArrival owner ->
            owner /= id

        _ ->
            True


reservationAt :
    (ReservationSource -> Bool)
    -> List Reservation
    -> Coordinate
    -> Maybe ReservationSource
reservationAt blocks reserved position =
    let
        blocksSquare : Reservation -> Bool
        blocksSquare reservation =
            (reservation.position == position)
                && blocks reservation.source
    in
    ListUtil.find blocksSquare reserved
        |> Maybe.map .source


destinationReservationAt :
    Reservations
    -> QueuedUnit
    -> Coordinate
    -> Maybe ReservationSource
destinationReservationAt reserved unit =
    reservationAt (reservedByOther unit.id) reserved.routes


reinforcement :
    List QueuedUnit
    -> (QueuedUnit -> Maybe Unit)
    -> Plan.Deployment
    -> Maybe Reinforcement
reinforcement queue preview deployment =
    let
        place : QueuedUnit -> Maybe Reinforcement
        place queued =
            preview queued
                |> Maybe.map (deployPreview queued.factory deployment.destination)
                |> Maybe.map
                    (\unit ->
                        { unit = unit
                        , deployment = deployment
                        , queued = queued
                        }
                    )
    in
    ListUtil.find (\unit -> unit.id == deployment.unitId) queue
        |> Maybe.andThen place


{-| Keep a departing unit's exit clear. Project a truck's freight
too, so passengers can only board in its remaining berths.
-}
transport :
    List Reinforcement
    -> List Unit
    -> List PlannedOrder
    -> Transport
transport reinforcements units orders =
    let
        include : Reinforcement -> Transport -> Transport
        include { unit, deployment } projected =
            let
                destination : Coordinate
                destination =
                    Plan.finalPosition deployment

                reserved : List Coordinate
                reserved =
                    if deployment.destination == destination then
                        projected.reserved

                    else
                        deployment.destination :: projected.reserved

                arrival : PlannedOrder.Action -> PlannedOrder
                arrival action =
                    { unitId = unit.id
                    , action = action
                    }

                sameTruck : PlannedOrder -> Bool
                sameTruck order =
                    order.unitId == unit.id

                unloading : Maybe PlannedOrder
                unloading =
                    ListUtil.find sameTruck projected.orders

                place : PlannedOrder.Action -> Transport
                place action =
                    { units = Unit.setOnMap destination unit :: projected.units
                    , orders = arrival action :: List.filter (not << sameTruck) projected.orders
                    , reserved = reserved
                    }

                pickup : PlannedOrder.SupplyHandling -> Transport
                pickup handling =
                    place
                        (PlannedOrder.SupplyTransfer
                            { route = [ destination ]
                            , destination = destination
                            , passengers =
                                unloading
                                    |> Maybe.map PlannedOrder.unloads
                                    |> Maybe.withDefault []
                            , handling = handling
                            }
                        )

                loadAtBuilding : PlannedOrder.BuildingLoad -> Maybe ResourceKind -> Transport
                loadAtBuilding load ground =
                    let
                        exits : List PlannedOrder.CrateUnload
                        exits =
                            unloading
                                |> Maybe.map PlannedOrder.crateUnloads
                                |> Maybe.withDefault []
                    in
                    PlannedOrder.supplyHandling ground exits (Just load)
                        |> Maybe.map pickup
                        |> Maybe.withDefault keepUnloads

                keepUnloads : Transport
                keepUnloads =
                    unloading
                        |> Maybe.map .action
                        |> Maybe.withDefault (PlannedOrder.Hold destination)
                        |> place
            in
            case deployment.order of
                Plan.AttackMove _ _ ->
                    { projected | reserved = destination :: reserved }

                Plan.LoadDepot _ count ground ->
                    loadAtBuilding (PlannedOrder.LoadingCrates count) ground

                Plan.LoadDrums _ load ground ->
                    loadAtBuilding (PlannedOrder.LoadingRefineryFuel load) ground

                Plan.PickUpGroundFreight _ kind ->
                    pickup (PlannedOrder.PickingUpGroundFreight kind Nothing)

                _ ->
                    keepUnloads
    in
    List.foldr include
        { units = units, orders = orders, reserved = [] }
        reinforcements


exitReservations :
    PlayerNumber
    -> List Unit
    -> List PlannedOrder
    -> List Reinforcement
    -> ExitReservations
exitReservations player units orders reinforcements =
    let
        allies : List Unit
        allies =
            List.filter (\unit -> unit.playerNumber == player) units

        occupy :
            Unit
            -> Dict Coordinate.Key UnitId
            -> Dict Coordinate.Key UnitId
        occupy unit occupied =
            case Unit.mapPosition unit of
                Just position ->
                    Dict.insert (Coordinate.key position) unit.id occupied

                Nothing ->
                    occupied

        arrival : PlannedOrder -> Reservation
        arrival order =
            { position = PlannedOrder.destination order
            , source = UnitArrival order.unitId
            }

        arrivals : List Reservation
        arrivals =
            orders
                |> List.filter PlannedOrder.isMoving
                |> List.map arrival

        passengerReservations : PlannedOrder -> List Reservation
        passengerReservations order =
            PlannedOrder.unloads order
                |> List.map
                    (\unload ->
                        { position = unload.destination
                        , source =
                            PassengerUnload
                                { truckId = order.unitId
                                , passengerId = unload.unitId
                                }
                        }
                    )

        factoryReservations : Plan.Deployment -> List Reservation
        factoryReservations deployment =
            [ { position = deployment.destination
              , source = FactoryExit deployment.unitId
              }
            , { position = Plan.finalPosition deployment
              , source = FactoryDestination deployment.unitId
              }
            ]

        planned : List Reservation
        planned =
            List.concat
                [ arrivals
                , List.concatMap passengerReservations orders
                , List.concatMap (.deployment >> factoryReservations) reinforcements
                ]
    in
    ExitReservations
        { occupied = List.foldr occupy Dict.empty units
        , planned = planned
        , projected = transport reinforcements allies orders
        , boarding = []
        }


validBoarding : Transport -> Coordinate -> Bool
validBoarding projected destination =
    not (List.member destination projected.reserved)
        && PlannedTransport.validBoardingGroup
            projected.units
            projected.orders
            destination


{-| A stationary infantry deployment onto an adjacent truck
starts aboard. An empty pickup square still needs a map exit.
-}
parkedTruck :
    List Unit
    -> List PlannedOrder
    -> Reinforcement
    -> Maybe UnitId
parkedTruck units orders { unit, deployment, queued } =
    let
        square : Coordinate
        square =
            deployment.destination

        parked : Unit -> Bool
        parked truck =
            (truck.kind == UnitKind.Truck)
                && (truck.playerNumber == unit.playerNumber)
                && (Unit.mapPosition truck == Just square)
                && staysParked orders truck.id
    in
    if
        (unit.kind == UnitKind.Infantry)
            && (queued.factory /= square)
            && ((deployment.order == Plan.Hold) || (deployment.order == Plan.Move [ square ]))
    then
        ListUtil.find parked units |> Maybe.map .id

    else
        Nothing


staysParked : List PlannedOrder -> UnitId -> Bool
staysParked orders id =
    not (List.any (\order -> (order.unitId == id) && PlannedOrder.isMoving order) orders)


reservations :
    PlayerNumber
    -> List Unit
    -> List PlannedOrder
    -> List Reinforcement
    -> Reservations
reservations player units orders reinforcements =
    let
        (ExitReservations exits) =
            exitReservations player units orders reinforcements

        friendly : List Unit
        friendly =
            List.filter (\unit -> unit.playerNumber == player) units

        stationaryReservation : Unit -> Maybe Reservation
        stationaryReservation unit =
            let
                leaves : Coordinate -> Bool
                leaves position =
                    List.any
                        (\order ->
                            (order.unitId == unit.id)
                                && (PlannedOrder.destination order
                                        /= position
                                   )
                        )
                        orders
            in
            Unit.mapPosition unit
                |> Maybe.andThen
                    (\position ->
                        if leaves position then
                            Nothing

                        else
                            Just
                                { position = position
                                , source = StationaryUnit unit.id
                                }
                    )

        stationary : List Reservation
        stationary =
            List.filterMap stationaryReservation friendly

        shared : List Coordinate
        shared =
            reinforcements
                |> List.map (.deployment >> Plan.finalPosition)
                |> List.filter (validBoarding exits.projected)

        boardingParkedTruck : Reinforcement -> Bool
        boardingParkedTruck entry =
            List.member entry.deployment.destination shared
                && (parkedTruck friendly orders entry /= Nothing)

        aboard : List UnitId
        aboard =
            List.filter boardingParkedTruck reinforcements
                |> List.map (.unit >> .id)

        -- Direct riders reserve berths, not map exits.
        blocksExit : Reservation -> Bool
        blocksExit reservation =
            case reservation.source of
                FactoryExit id ->
                    not (List.member id aboard)

                _ ->
                    blocksRoute reservation

        blocksRoute : Reservation -> Bool
        blocksRoute reservation =
            case reservation.source of
                PassengerUnload _ ->
                    True

                _ ->
                    not (List.member reservation.position shared)
    in
    { exits =
        ExitReservations
            { exits
                | planned = List.filter blocksExit exits.planned
                , boarding = aboard
            }
    , routes = List.filter blocksRoute (stationary ++ exits.planned)
    }


previewUnit :
    PlayerNumber
    -> List UnitStats
    -> DeploymentFuel.Allocation
    -> QueuedUnit
    -> Maybe Unit
previewUnit player stats fuel queued =
    let
        makeUnit : UnitStats -> Unit
        makeUnit spec =
            { id = queued.id
            , combatFacing = Nothing
            , combatState = Nothing
            , playerNumber = player
            , kind = queued.kind
            , direction =
                if queued.kind == UnitKind.Truck then
                    Nothing

                else if player == PlayerNumber.Player1 then
                    Just Facing.East

                else
                    Just Facing.West
            , spriteFacing =
                if player == PlayerNumber.Player1 then
                    SpriteFacing.Right

                else
                    SpriteFacing.Left
            , resources =
                Just
                    { hitPoints = { current = spec.maximumHitPoints, maximum = spec.maximumHitPoints }
                    , supplies = spec.supplies
                    , fuel = Maybe.map (DeploymentFuel.forVehicle fuel queued) spec.fuel
                    , supplyCargo = []
                    , exhaustionTurnsRemaining = Nothing
                    }
            , cargoCapacity = spec.cargoCapacity
            , destroyed = False
            , combatRules = spec.combat
            , entrenchment = Entrenchment.Exposed
            , location = Location.OnMap queued.factory
            }
    in
    UnitStats.forKind queued.kind stats
        |> Maybe.map makeUnit


deployPreview : Coordinate -> Coordinate -> Unit -> Unit
deployPreview factory square unit =
    let
        deployed : Unit
        deployed =
            Unit.setOnMap square unit
    in
    case Direction.between factory square of
        Just direction ->
            if unit.kind == UnitKind.Truck then
                Unit.setSpriteFacing
                    (UnitSpriteFacing.turn (Just direction) unit.spriteFacing)
                    deployed

            else
                Unit.faceDirection (Just direction) deployed

        Nothing ->
            deployed
