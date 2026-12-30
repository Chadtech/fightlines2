port module Game.Checks.OrderPlanning exposing (main)

import Api.Enum.AmbushShape as AmbushShape
import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Api.Enum.Direction as DirectionEnum
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.ExitCrate as ExitCrate exposing (ExitCrate)
import Api.Enum.MapTheme as Theme
import Api.Enum.PlayerNumber as PlayerNumber
import Api.Enum.ResourceKind as ResourceKind exposing (ResourceKind)
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.Terrain as TerrainApi
import Api.Enum.UnitKind as Kind exposing (UnitKind)
import Api.InputObject as InputObject
import Error
import Game.Building as Building exposing (Building)
import Game.CargoChoice as CargoChoice exposing (CargoChoice(..))
import Game.CombatRules as CombatRules exposing (CombatRules)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.CurrentTurn as CurrentTurn
import Game.DestinationFeedback exposing (DestinationFeedback(..))
import Game.Direction as Direction
import Game.DirectionPlanning as DirectionPlanning exposing (DirectionPlanning)
import Game.Dollars as Dollars
import Game.Factory as Factory
import Game.Factory.DeploymentFuel as DeploymentFuel
import Game.Factory.Plan as Plan
import Game.Factory.QueuedUnit exposing (QueuedUnit)
import Game.IndirectFirePlanning as IndirectFirePlanning exposing (IndirectFirePlanning)
import Game.Inspection as Inspection exposing (Inspection(..))
import Game.Map as Map exposing (Map)
import Game.MovePlanning as MovePlanning
import Game.Movement as Movement
import Game.OrderDependencies as OrderDependencies
import Game.OrderPlanning as OrderPlanning
import Game.PlannedOrder as PlannedOrder
import Game.PlannedTransport as PlannedTransport
import Game.Road as Road
import Game.Selection as Selection exposing (Selection(..), UnitInteraction(..))
import Game.Supply as Supply exposing (CargoStock)
import Game.Terrain as Terrain exposing (Terrain)
import Game.TurnLifecycle as TurnLifecycle
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Fuel as Fuel exposing (Fuel)
import Game.Unit.Location as Location exposing (Location)
import Game.Unit.Supplies
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitOrder as UnitOrder
import Game.UnitResources as UnitResources exposing (UnitResources)
import Game.UnitStats exposing (UnitStats)
import Game.UnloadCargo as UnloadCargo
import Graphql.OptionalArgument as OptionalArgument
import InvariantCheck as IC exposing (InvariantCheck)
import Platform


port results : List String -> Cmd msg


setResourcesSupplyCargo : List CargoStock -> UnitResources -> UnitResources
setResourcesSupplyCargo supplyCargo model =
    { model | supplyCargo = supplyCargo }


setBuildingKind : BuildingKind -> Building -> Building
setBuildingKind kind model =
    { model | kind = kind }


setBuildingHp : Building.Hp -> Building -> Building
setBuildingHp hp model =
    { model | hp = hp }


setBoardUnits : List Unit -> BoardFixture -> BoardFixture
setBoardUnits units model =
    { model | units = units }


setBoardSupplyCrates : List Supply.GroundCrate -> BoardFixture -> BoardFixture
setBoardSupplyCrates supplyCrates model =
    { model | supplyCrates = supplyCrates }


setBoardBuildings : List Building -> BoardFixture -> BoardFixture
setBoardBuildings buildings model =
    { model | buildings = buildings }


setBoardMap : Map -> BoardFixture -> BoardFixture
setBoardMap map model =
    { model | map = map }


main : Program () () Never
main =
    Platform.worker
        { init = \_ -> ( (), results checks )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


checks : List String
checks =
    case ( UnitId.parse "1", UnitId.parse "2", UnitId.parse "3" ) of
        ( Ok infantryId, Ok truckId, Ok passengerId ) ->
            planningChecks infantryId truckId passengerId
                ++ factoryPlacementChecks infantryId truckId passengerId
                ++ factoryPickupChecks infantryId truckId passengerId
                ++ deployingTruckChecks truckId passengerId infantryId
                ++ factoryBoardingChecks infantryId truckId passengerId
                ++ factorySubmissionChecks infantryId truckId passengerId
                ++ factoryFuelChecks truckId infantryId passengerId
                ++ vehicleMoveChecks truckId passengerId
                ++ factoryCrateChecks truckId
                ++ factoryUnloadReservationChecks infantryId truckId passengerId
                ++ reservedFactoryDestinationChecks infantryId passengerId
                ++ cargoLoadingChecks infantryId truckId passengerId
                ++ groundPickupChecks infantryId truckId
                ++ mutualPickupChecks infantryId truckId passengerId
                ++ attackDestinationChecks infantryId truckId passengerId
                ++ transportInvariantChecks infantryId truckId passengerId
                ++ missingPlanningDataChecks infantryId truckId passengerId
                ++ dependencyInvariantChecks infantryId truckId passengerId
                ++ directionPlanningChecks infantryId truckId
                ++ indirectPlanningChecks infantryId truckId
                ++ sabotagePlanningChecks infantryId truckId
                ++ diggingTerrainChecks infantryId
                ++ interruptedDismountChecks infantryId truckId passengerId

        _ ->
            [ "could not construct planning fixture IDs" ]


factoryFuelChecks : UnitId -> UnitId -> UnitId -> List String
factoryFuelChecks id otherId secondId =
    let
        factory : Coordinate
        factory =
            { x = 1, y = 1 }

        fixture : BoardFixture
        fixture =
            board []

        enabled : Unit -> UnitOrder.Order -> Bool
        enabled candidate order =
            OrderPlanning.orderChoices []
                fixture.map
                [ candidate ]
                [ movementRule candidate.kind ]
                []
                candidate
                OrderPlanning.init
                |> fixtureValue
                |> UnitOrder.enabledOptions
                |> List.member (UnitOrder.OrderOption order)

        fullFuel : Fuel
        fullFuel =
            { current = 64
            , maximum = 64
            , movementPerTile = 1
            , movementPerCargoSlot = 0
            }

        -- After the west refinery's drum reservation, the first
        -- vehicle uses its remaining 40 and takes 24 from the east.
        west : Building
        west =
            { kind = BuildingKind.Refinery
            , owner = Just fixture.ownPlayer
            , position = { x = 0, y = 2 }
            , stock = Just { current = 56, maximum = 4096 }
            , hp = { current = 1, maximum = 2 }
            }

        east : Building
        east =
            { west
                | position = { x = 2, y = 1 }
                , stock = Just { current = 52, maximum = 4096 }
            }

        refineries : List Building
        refineries =
            [ east
            , west
            , { west | position = { x = 0, y = 0 }, owner = Just PlayerNumber.Player2 }
            , { west | position = { x = 0, y = 1 }, hp = { current = 0, maximum = 2 } }
            , { west | position = { x = 3, y = 1 } }
            ]

        load : PlannedOrder.PlannedOrder
        load =
            { unitId = otherId
            , action =
                PlannedOrder.SupplyTransfer
                    { route = [ west.position ]
                    , destination = west.position
                    , passengers = []
                    , handling =
                        PlannedOrder.Loading
                            (PlannedOrder.LoadingRefineryFuel
                                { drums = 1, fuel = 16 }
                            )
                    }
            }

        checkVehicle : UnitKind -> List String
        checkVehicle kind =
            let
                vehicle : Unit
                vehicle =
                    unit id kind (Location.OnMap factory)

                queued : QueuedUnit
                queued =
                    { id = id
                    , kind = kind
                    , factory = factory
                    , turnsLeft = 0
                    }

                stats : UnitResources -> UnitStats
                stats resources =
                    { movement = movementRule kind
                    , supplies = resources.supplies
                    , fuel = Just fullFuel
                    , combat = vehicle.combatRules
                    , maximumHitPoints = resources.hitPoints.maximum
                    , cargoCapacity = vehicle.cargoCapacity
                    }

                specs : List UnitStats
                specs =
                    case vehicle.resources of
                        Just resources ->
                            [ stats resources ]

                        Nothing ->
                            []

                preview : DeploymentFuel.Allocation -> Maybe Unit
                preview fuel =
                    Factory.previewUnit
                        PlayerNumber.Player1
                        specs
                        fuel
                        queued

                second : QueuedUnit
                second =
                    { queued | id = secondId }

                allocate :
                    Plan.Plan
                    -> Maybe OrderPlanning.PlacedDeployment
                    -> DeploymentFuel.Allocation
                allocate plan active =
                    DeploymentFuel.allocate
                        { player = fixture.ownPlayer
                        , buildings = refineries
                        , orders = [ load ]
                        , plan = plan
                        , queue = [ second, queued ]
                        , stats = specs
                        , active = active
                        }

                placing : DeploymentFuel.Allocation
                placing =
                    allocate Plan.empty (Just (OrderPlanning.PlacedDeployment vehicle Nothing Nothing))

                placed : Plan.Plan
                placed =
                    Plan.empty
                        |> Plan.addDeployment
                            { unitId = id
                            , destination = east.position
                            , exitCrate = Nothing
                            , preload = Nothing
                            , order = Plan.Hold
                            }
                        |> Plan.addDeployment
                            { unitId = secondId
                            , destination = { x = 1, y = 0 }
                            , exitCrate = Nothing
                            , preload = Nothing
                            , order = Plan.Hold
                            }

                savedFuel : DeploymentFuel.Allocation
                savedFuel =
                    allocate placed Nothing

                revoked : DeploymentFuel.Allocation
                revoked =
                    allocate (Plan.revokeDeployment id placed) Nothing

                drumChecks : List String
                drumChecks =
                    if kind == Kind.Truck then
                        let
                            deployment : Plan.Deployment
                            deployment =
                                { unitId = id
                                , destination = east.position
                                , exitCrate = Nothing
                                , preload = Nothing
                                , order = Plan.LoadDrums [] { drums = 1, fuel = 28 } Nothing
                                }

                            preload : Maybe Plan.Preload
                            preload =
                                Just (Plan.Preload 0 [] [ 28 ])

                            preloaded : DeploymentFuel.Allocation
                            preloaded =
                                allocate Plan.empty
                                    (Just (OrderPlanning.PlacedDeployment vehicle preload Nothing))

                            savedPreload : DeploymentFuel.Allocation
                            savedPreload =
                                allocate
                                    (Plan.addDeployment
                                        { deployment | preload = preload, order = Plan.Hold }
                                        Plan.empty
                                    )
                                    Nothing

                            afterLoading : DeploymentFuel.Allocation
                            afterLoading =
                                allocate (Plan.addDeployment deployment Plan.empty) Nothing
                        in
                        expect "a newly deployed truck can reserve the rest for a drum"
                            ((received afterLoading queued == 64)
                                && (received afterLoading second == 0)
                            )
                            ++ expect "the tank and selected drum claim the same fuel before and after saving"
                                ((received preloaded queued == 64)
                                    && (DeploymentFuel.available factory preloaded == 0)
                                    && (preloaded == savedPreload)
                                )

                    else
                        []

                received : DeploymentFuel.Allocation -> QueuedUnit -> Int
                received fuel candidate =
                    (DeploymentFuel.forVehicle fuel candidate fullFuel).current
            in
            case ( preview DeploymentFuel.empty, preview (allocate Plan.empty Nothing) ) of
                ( Just empty, Just refueled ) ->
                    let
                        select : Unit -> OrderPlanning.Model
                        select candidate =
                            OrderPlanning.selectNextUnorderedUnit
                                fixture.map
                                [ candidate ]
                                fixture.ownPlayer
                                OrderPlanning.init

                        pick : Unit -> UnitOrder.Order -> OrderPlanning.Model
                        pick candidate order =
                            OrderPlanning.applyOrder []
                                fixture.map
                                [ candidate ]
                                fixture.ownPlayer
                                [ movementRule kind ]
                                []
                                []
                                order
                                (select candidate)
                                |> fixtureValue

                        attacking : OrderPlanning.Model
                        attacking =
                            pick empty UnitOrder.AttackMove

                        attackChecks : List String
                        attackChecks =
                            if kind == Kind.Tank then
                                let
                                    partial : Fuel
                                    partial =
                                        { fullFuel
                                            | current = 8
                                            , movementPerTile = 21
                                        }

                                    lowFuel : Unit
                                    lowFuel =
                                        Unit.mapResources
                                            (UnitResources.setFuel (Just partial))
                                            refueled

                                    saved : OrderPlanning.Model
                                    saved =
                                        OrderPlanning.saveDirection
                                            fixture.map
                                            [ empty ]
                                            fixture.ownPlayer
                                            DirectionEnum.East
                                            attacking
                                            |> fixtureValue
                                in
                                expect "a tank without fuel chooses a facing directly and attacks in place"
                                    (enabled empty UnitOrder.AttackMove
                                        && OrderPlanning.choosingDirection attacking
                                        && (OrderPlanning.orders saved == [ attackInPlace id factory ])
                                    )
                                    ++ expect "a tank with 8 fuel ignores a stale move but can attack in place"
                                        (not (enabled lowFuel UnitOrder.Move)
                                            && (pick lowFuel UnitOrder.Move == select lowFuel)
                                            && enabled lowFuel UnitOrder.AttackMove
                                            && OrderPlanning.choosingDirection (pick lowFuel UnitOrder.AttackMove)
                                        )
                                    ++ expect "a refueled tank can also choose to advance"
                                        (pick refueled UnitOrder.AttackMove
                                            |> OrderPlanning.moveOptions
                                            |> List.any (\option -> option.cost > 0)
                                        )

                            else
                                expect "trucks cannot attack in place"
                                    (not (enabled empty UnitOrder.AttackMove)
                                        && (attacking == select empty)
                                    )
                    in
                    List.concat
                        [ expect "a factory vehicle without a refinery starts empty and retains its fuel capacity"
                            (Maybe.andThen .fuel empty.resources
                                == Just (Fuel.setCurrent 0 fullFuel)
                            )
                        , expect "empty vehicles can hold but cannot move"
                            (enabled empty UnitOrder.HoldPosition
                                && not (enabled empty UnitOrder.Move)
                                && (pick empty UnitOrder.Move == select empty)
                            )
                        , expect "new vehicles draw from linked refineries before choosing a route"
                            (enabled refueled UnitOrder.Move
                                && (Maybe.andThen .fuel refueled.resources == Just fullFuel)
                            )
                        , expect "drums reserve fuel before deployments and cargo sees the balance in coordinate order"
                            (DeploymentFuel.forLoading placing [ east, west ]
                                |> List.filterMap .stock
                                |> List.map .current
                                |> (==) [ 28, 0 ]
                            )
                        , expect "saved order allocates scarce deployment fuel and revocation releases it"
                            ((received savedFuel queued == 64)
                                && (received savedFuel second == 28)
                                && (DeploymentFuel.available factory savedFuel == 0)
                                && (received revoked second == 64)
                                && (DeploymentFuel.available factory revoked == 28)
                            )
                        , drumChecks
                        , attackChecks
                        , refineryDeploymentChecks otherId queued refueled
                        ]

                _ ->
                    [ "could not preview factory " ++ Unit.name vehicle ]

        infantry : Unit
        infantry =
            unit id Kind.Infantry (Location.OnMap factory)

        gun : Unit
        gun =
            unit id Kind.FieldGun (Location.OnMap factory)
    in
    checkVehicle Kind.Truck
        ++ checkVehicle Kind.Tank
        ++ expect "units that do not use fuel retain their movement orders"
            (enabled infantry UnitOrder.Move
                && enabled infantry UnitOrder.AttackMove
                && enabled gun UnitOrder.Move
            )


vehicleMoveChecks : UnitId -> UnitId -> List String
vehicleMoveChecks vehicleId passengerId =
    let
        origin : Coordinate
        origin =
            { x = 0, y = 0 }

        road : Terrain
        road =
            Terrain.Road Road.EastWest

        lane : Terrain -> Map
        lane terrain =
            Map.fromFeatures
                { width = 2
                , height = 1
                , baseTile = Terrain.Plain
                , theme = Theme.GreenForest
                , features =
                    [ { position = { x = 1, y = 0 }
                      , terrain = terrain
                      }
                    ]
                }

        canMove :
            Movement.Rule
            -> Fuel
            -> Terrain
            -> List Unit
            -> Bool
        canMove movement fuel terrain riders =
            let
                vehicle : Unit
                vehicle =
                    unit vehicleId movement.kind (Location.OnMap origin)
                        |> Unit.mapResources (UnitResources.setFuel (Just fuel))
            in
            OrderPlanning.orderChoices []
                (lane terrain)
                (vehicle :: riders)
                [ movement ]
                []
                vehicle
                OrderPlanning.init
                |> fixtureValue
                |> UnitOrder.enabledOrders
                |> List.member UnitOrder.Move

        rule : Movement.Rule
        rule =
            { kind = Kind.Tank
            , budget = 12
            , terrainCosts =
                [ { terrain = Terrain.Plain, cost = 2 }
                , { terrain = road, cost = 1 }
                ]
            , roadFuelPerTile = 15
            , roadFuelPerCargoSlot = 0
            }

        tank : Int -> Terrain -> Bool
        tank amount terrain =
            canMove rule
                { current = amount
                , maximum = 512
                , movementPerTile = 21
                , movementPerCargoSlot = 0
                }
                terrain
                []

        truck : List Unit -> Bool
        truck riders =
            canMove
                { rule
                    | kind = Kind.Truck
                    , roadFuelPerTile = 4
                    , roadFuelPerCargoSlot = 1
                }
                { current = 4
                , maximum = 256
                , movementPerTile = 8
                , movementPerCargoSlot = 2
                }
                road
                riders

        passenger : Unit
        passenger =
            unit passengerId Kind.Infantry (Location.Aboard vehicleId)
    in
    expect "move uses the destination's road or plain fuel cost"
        (not (tank 14 road)
            && tank 15 road
            && not (tank 20 Terrain.Plain)
            && tank 21 Terrain.Plain
        )
        ++ expect "a passenger can put a truck's only road step out of reach"
            (truck [] && not (truck [ passenger ]))


refineryDeploymentChecks :
    UnitId
    -> QueuedUnit
    -> Unit
    -> List String
refineryDeploymentChecks infantryId queued vehicle =
    let
        exit : Coordinate
        exit =
            { x = 2, y = 1 }

        start : Coordinate
        start =
            { x = 3, y = 1 }

        fixture : BoardFixture
        fixture =
            board
                [ unit infantryId Kind.Infantry (Location.OnMap start) ]

        rules : List Movement.Rule
        rules =
            [ movementRule queued.kind, movementRule Kind.Infantry ]

        -- Only the 28 left at the east exit are available as cargo.
        stock : Supply.Stock
        stock =
            { current = 28, maximum = 4096 }

        refinery : Building
        refinery =
            { kind = BuildingKind.Refinery
            , owner = Just fixture.ownPlayer
            , position = exit
            , stock = Just stock
            , hp = { current = 1, maximum = 2 }
            }

        crate : Supply.GroundCrate
        crate =
            { position = exit
            , stock =
                { kind = ResourceKind.Supply
                , current = 64
                , maximum = 256
                }
            }

        begin : Maybe OrderPlanning.Model
        begin =
            OrderPlanning.startFactoryDeployment
                fixture.map
                fixture.units
                rules
                []
                queued
                vehicle
                Nothing
                OrderPlanning.init

        deployment : Plan.DeploymentOrder -> Plan.Deployment
        deployment order =
            { unitId = queued.id
            , destination = exit
            , exitCrate = Nothing
            , preload = Nothing
            , order = order
            }

        saved : Plan.DeploymentOrder -> OrderPlanning.Model
        saved order =
            OrderPlanning.FactoryDeploymentOrdered
                (OrderPlanning.UnitDeployment (deployment order))
                []

        canBoard : Plan.DeploymentOrder -> Bool
        canBoard order =
            let
                projected : Factory.Transport
                projected =
                    Factory.transport
                        (List.filterMap
                            (fixtureReinforcement [ queued ])
                            [ deployment order ]
                        )
                        fixture.units
                        [ fixtureMove infantryId start exit ]
            in
            PlannedTransport.validBoardingGroup
                projected.units
                projected.orders
                exit
    in
    case begin of
        Nothing ->
            [ "could not deploy a factory vehicle onto a refinery" ]

        Just placing ->
            let
                placed : OrderPlanning.Model
                placed =
                    OrderPlanning.selectTile
                        fixture.map
                        fixture.units
                        fixture.ownPlayer
                        rules
                        [ crate ]
                        [ refinery ]
                        exit
                        placing
                        |> fixtureValue

                hold : Building -> OrderPlanning.Model -> OrderPlanning.Model
                hold building planning =
                    OrderPlanning.applyOrder []
                        fixture.map
                        fixture.units
                        fixture.ownPlayer
                        rules
                        [ crate ]
                        [ building ]
                        UnitOrder.HoldPosition
                        planning
                        |> fixtureValue

                pending : OrderPlanning.Model
                pending =
                    placed
                        |> confirmPickup [ GroundLoad ]
                        |> hold refinery

                skipped : OrderPlanning.Model
                skipped =
                    OrderPlanning.dismissDialog placed

                offersDrums : Bool
                offersDrums =
                    case pending of
                        OrderPlanning.ChoosingDeploymentCargo pickup ->
                            (pickup.target == OrderPlanning.RefineryLoading stock)
                                && (pickup.ground == Nothing)
                                && (Unit.freightCount pickup.unit == 1)
                                && (pickup.unit.id == queued.id)

                        _ ->
                            False

                load : Maybe ResourceKind -> Plan.DeploymentOrder
                load =
                    Plan.LoadDrums []
                        { drums = 1
                        , fuel = stock.current
                        }

                withChoice :
                    ExitCrate
                    -> Plan.DeploymentOrder
                    -> OrderPlanning.Model
                withChoice choice order =
                    let
                        truck : Plan.Deployment
                        truck =
                            deployment order
                    in
                    OrderPlanning.FactoryDeploymentOrdered
                        (OrderPlanning.UnitDeployment { truck | exitCrate = Just choice })
                        []

                enemy : Building
                enemy =
                    { refinery | owner = Just PlayerNumber.Player2 }
            in
            if queued.kind == Kind.Tank then
                expect "a tank deployed onto a refinery holds without a cargo prompt"
                    (hold refinery placed == saved Plan.Hold)

            else
                List.concat
                    [ expect "a truck can load a crate before ordering and cannot pick it up twice"
                        (offersDrums
                            && (OrderPlanning.submissionDrafts pending == Nothing)
                        )
                    , expect "skipping refinery drums keeps the crate loaded"
                        (OrderPlanning.dismissDialog pending == withChoice ExitCrate.Load Plan.Hold)
                    , expect "a deployment saves the crate and refinery choices independently"
                        ((confirmPickup [ StockLoad 1 ] pending == withChoice ExitCrate.Load (load Nothing))
                            && (confirmPickup [ StockLoad 1 ] (hold refinery skipped)
                                    == withChoice ExitCrate.Leave (load Nothing)
                               )
                        )
                    , expect "each load on a deploying truck reserves a berth before passenger moves"
                        (canBoard (load Nothing) && not (canBoard (load (Just ResourceKind.Supply))))
                    , expect "a truck deployed onto an enemy refinery can leave the crate there"
                        (hold enemy skipped == withChoice ExitCrate.Leave Plan.Hold)
                    ]


attackInPlace : UnitId -> Coordinate -> PlannedOrder.PlannedOrder
attackInPlace id origin =
    { unitId = id
    , action =
        PlannedOrder.AttackMove
            { move = Movement.start origin
            , direction = DirectionEnum.East
            }
    }


factoryCrateChecks : UnitId -> List String
factoryCrateChecks truckId =
    let
        factory : Coordinate
        factory =
            { x = 2, y = 1 }

        placement : Plan.CrateDeployment
        placement =
            { factory = factory
            , destination = { x = 2, y = 2 }
            }

        stock : Factory.Snapshot
        stock =
            { buildTurns = 2
            , productionSlots = 4
            , catalog = []
            , units = []
            , cratePrice = Dollars.fromInt 64
            , crateStock = []
            }

        load : PlannedOrder.PlannedOrder
        load =
            { unitId = truckId
            , action =
                PlannedOrder.SupplyTransfer
                    { route = [ factory ]
                    , destination = factory
                    , passengers = []
                    , handling =
                        PlannedOrder.Loading
                            (PlannedOrder.LoadingFactoryCargo
                                { crates = 1, passengers = [] }
                            )
                    }
            }

        other : Coordinate
        other =
            { x = 4, y = 1 }

        purchases : Plan.Plan
        purchases =
            Plan.empty
                |> Plan.addPurchase (Plan.Purchase other Plan.SupplyCrate)
                |> Plan.addPurchase (Plan.Purchase factory Plan.SupplyCrate)
                |> Plan.addPurchase (Plan.Purchase factory (Plan.UnitProduct Kind.Tank))
                |> Plan.addPurchase (Plan.Purchase factory Plan.SupplyCrate)

        plan : Plan.Plan
        plan =
            Plan.addCrateDeployment placement purchases

        assigned : Factory.Crates
        assigned =
            Factory.cratesAt factory stock plan [ load ]

        revoked : Plan.Plan
        revoked =
            Plan.revokeCrateDeployment placement plan

        refund : Plan.Plan -> Plan.Plan
        refund draft =
            Plan.revokePurchase
                { factory = factory
                , index = 1
                , refundableCrates = (Factory.cratesAt factory stock draft [ load ]).refundable
                }
                draft

        production : Factory.Production
        production =
            Factory.productionAt factory stock plan

        withStored : Factory.Snapshot
        withStored =
            { stock | crateStock = [ { factory = factory, count = 1 } ] }
    in
    List.concat
        [ expect "only unit purchases use production slots and keep their original indices"
            ((production.purchases == [ ( 2, Kind.Tank ) ])
                && (production.slots.used == 1)
            )
        , expect "crates are immediately available only at the purchasing factory"
            (((Factory.cratesAt factory stock purchases []).refundable == [ 1, 3 ])
                && ((Factory.cratesAt other stock purchases []).available == 1)
            )
        , expect "truck and placement reservations prevent refunding the last assigned crate"
            ((assigned.available == 0)
                && (assigned.loading == 1)
                && (assigned.deployments == [ placement ])
                && List.isEmpty assigned.refundable
                && (refund plan == plan)
            )
        , expect "releasing a reservation allows one refund without disturbing other purchases"
            (((Factory.cratesAt factory stock plan []).refundable == [ 1 ])
                && ((Factory.cratesAt factory stock revoked [ load ]).refundable == [ 1 ])
                && ((Factory.cratesAt factory stock (refund revoked) [ load ]).available == 0)
                && (Plan.purchases (refund revoked)
                        == [ Plan.Purchase other Plan.SupplyCrate
                           , Plan.Purchase factory (Plan.UnitProduct Kind.Tank)
                           , Plan.Purchase factory Plan.SupplyCrate
                           ]
                   )
            )
        , expect "previously stored crates cover assignments but cannot be refunded"
            (((Factory.cratesAt factory withStored plan [ load ]).refundable == [ 1 ])
                && ((Factory.cratesAt factory withStored purchases []).refundable == [ 1, 3 ])
            )
        ]


factoryPlacementChecks : UnitId -> UnitId -> UnitId -> List String
factoryPlacementChecks factoryUnitId truckId enemyId =
    let
        factory : Coordinate
        factory =
            { x = 2, y = 1 }

        readyUnit : Unit
        readyUnit =
            unit factoryUnitId Kind.Infantry (Location.OnMap factory)

        queued : QueuedUnit
        queued =
            { id = factoryUnitId, kind = Kind.Infantry, factory = factory, turnsLeft = 0 }

        truckPosition : Coordinate
        truckPosition =
            { x = 1, y = 1 }

        orders : List PlannedOrder.PlannedOrder
        orders =
            [ { unitId = truckId, action = PlannedOrder.Hold truckPosition } ]

        planning : OrderPlanning.Model
        planning =
            OrderPlanning.OrdinaryPlanning { orders = orders, selection = Nothing }

        unloading : OrderPlanning.Model
        unloading =
            OrderPlanning.startStationaryUnload truckId truckPosition planning

        exit : Coordinate
        exit =
            { x = 2, y = 2 }

        destination : Coordinate
        destination =
            { x = 3, y = 2 }

        context : BoardFixture
        context =
            let
                enemy : Unit
                enemy =
                    unit enemyId Kind.Tank (Location.OnMap destination)
            in
            board
                [ unit truckId Kind.Truck (Location.OnMap truckPosition)
                , { enemy | playerNumber = PlayerNumber.Player2 }
                ]

        begin : OrderPlanning.Model -> Maybe OrderPlanning.Model
        begin =
            OrderPlanning.startFactoryDeployment
                context.map
                context.units
                context.movementRules
                []
                queued
                readyUnit
                Nothing

        pick : Coordinate -> OrderPlanning.Model -> OrderPlanning.Model
        pick position model =
            OrderPlanning.selectTile context.map context.units context.ownPlayer context.movementRules [] [] position model
                |> fixtureValue

        order : UnitOrder.Order -> OrderPlanning.Model -> OrderPlanning.Model
        order option model =
            OrderPlanning.applyOrder [] context.map context.units context.ownPlayer context.movementRules [] [] option model
                |> fixtureValue
    in
    case begin planning of
        Just pickingSquare ->
            let
                phase : TurnLifecycle.Phase
                phase =
                    TurnLifecycle.beginPlanning pickingSquare

                picked : OrderPlanning.Model
                picked =
                    pick exit pickingSquare

                pickMove : OrderPlanning.Model
                pickMove =
                    order UnitOrder.Move picked

                boarding : OrderPlanning.Model
                boarding =
                    pickingSquare
                        |> pick factory
                        |> order UnitOrder.Move
                        |> pick truckPosition

                ordered : OrderPlanning.Model
                ordered =
                    pick destination pickMove

                committed : TurnLifecycle.Phase
                committed =
                    TurnLifecycle.applyPlanningEdit
                        context.units
                        { unitPlanning = pickMove, factoryPlan = Plan.empty }
                        ordered

                saved : Maybe Plan.Deployment
                saved =
                    TurnLifecycle.draftFactoryPlan committed
                        |> Plan.deploymentFor factoryUnitId

                holding : OrderPlanning.Model
                holding =
                    pickingSquare
                        |> pick factory
                        |> order UnitOrder.HoldPosition

                attackingAtExit : OrderPlanning.Model
                attackingAtExit =
                    picked
                        |> order UnitOrder.AttackMove
                        |> pick exit
                        |> OrderPlanning.saveDirection
                            context.map
                            context.units
                            context.ownPlayer
                            DirectionEnum.North
                        |> fixtureValue
            in
            expect "factory deployment requires a valid square before opening the order menu"
                (OrderPlanning.orderMenuUnit context.map context.units pickingSquare
                    == Nothing
                    && (pick destination pickingSquare == pickingSquare)
                    && ((OrderPlanning.orderMenuUnit context.map context.units picked
                            |> Maybe.andThen Unit.mapPosition
                        )
                            == Just exit
                       )
                )
                ++ expect "deployed infantry can board a waiting truck and preserve its order"
                    (List.member truckPosition (List.map .destination (OrderPlanning.moveOptions pickMove))
                        && (OrderPlanning.orders boarding == orders)
                        && (OrderPlanning.completedFactoryDeployment boarding
                                == Just
                                    (OrderPlanning.UnitDeployment
                                        { unitId = factoryUnitId
                                        , destination = factory
                                        , exitCrate = Nothing
                                        , preload = Nothing
                                        , order =
                                            Plan.Move
                                                [ factory, truckPosition ]
                                        }
                                    )
                           )
                    )
                ++ expect "deployment routes start at the selected square and keep other orders separate"
                    ((OrderPlanning.orders ordered == orders)
                        && (saved
                                == Just
                                    { unitId = factoryUnitId
                                    , destination = exit
                                    , exitCrate = Nothing
                                    , preload = Nothing
                                    , order =
                                        Plan.Move [ exit, destination ]
                                    }
                           )
                    )
                ++ expect "a reinforcement can aim for a visible enemy's starting square"
                    (List.any (\option -> option.destination == destination) (OrderPlanning.moveOptions pickMove))
                ++ expect "saving a deployment returns to ordinary planning with the other orders intact"
                    ((TurnLifecycle.planning committed == Just planning)
                        && (Maybe.map OrderPlanning.UnitDeployment saved
                                == OrderPlanning.completedFactoryDeployment ordered
                           )
                    )
                ++ expect "a deployment ending on an enemy start survives submission preparation"
                    (let
                        initial : OrderPlanning.SubmissionContext
                        initial =
                            submissionContext context
                     in
                     OrderPlanning.submissionOrders
                        { initial | reinforcement = fixtureReinforcement [ queued ] }
                        orders
                        (TurnLifecycle.draftFactoryPlan committed)
                        == Ok orders
                    )
                ++ expect "holding saves a deployment on the factory without movement"
                    (OrderPlanning.completedFactoryDeployment holding
                        == Just
                            (OrderPlanning.UnitDeployment
                                { unitId = factoryUnitId
                                , destination = factory
                                , exitCrate = Nothing
                                , preload = Nothing
                                , order = Plan.Hold
                                }
                            )
                    )
                ++ expect "an attack in place keeps the exit as its only square and can face the factory"
                    (OrderPlanning.completedFactoryDeployment attackingAtExit
                        == Just
                            (OrderPlanning.UnitDeployment
                                { unitId = factoryUnitId
                                , destination = exit
                                , exitCrate = Nothing
                                , preload = Nothing
                                , order =
                                    Plan.AttackMove
                                        [ exit ]
                                        DirectionEnum.North
                                }
                            )
                    )
                ++ expect "canceling factory deployment preserves battlefield orders"
                    (OrderPlanning.setSelection Nothing pickingSquare
                        == planning
                        && (OrderPlanning.setSelection Nothing picked == planning)
                    )
                ++ expect "a pending factory exit blocks local submission"
                    (TurnLifecycle.startSubmission 1 phase == phase)
                ++ expect "a confirmed submission leaves factory exit selection"
                    (TurnLifecycle.observeSubmission (Just { orders = orders, factoryPlan = Plan.empty }) phase
                        == TurnLifecycle.WaitingForOpponent
                            { acceptedPlan = { orders = orders, factoryPlan = Plan.empty }
                            , inspection = Nothing
                            }
                    )
                ++ expect "a truck unload blocks entry into factory exit selection"
                    (begin unloading == Nothing)

        Nothing ->
            [ "ordinary planning could not enter factory exit selection" ]


factoryPickupChecks : UnitId -> UnitId -> UnitId -> List String
factoryPickupChecks infantryId truckId otherId =
    let
        factory : Coordinate
        factory =
            { x = 2, y = 2 }

        pickup : Coordinate
        pickup =
            { x = 1, y = 2 }

        start : Coordinate
        start =
            { x = 1, y = 1 }

        truck : Unit
        truck =
            unit truckId Kind.Truck (Location.OnMap pickup)

        infantry : QueuedUnit
        infantry =
            { id = infantryId
            , factory = factory
            , kind = Kind.Infantry
            , turnsLeft = 0
            }

        waiting : Plan.Deployment
        waiting =
            { unitId = infantryId
            , destination = pickup
            , exitCrate = Nothing
            , preload = Nothing
            , order = Plan.Hold
            }

        hold : PlannedOrder.PlannedOrder
        hold =
            { unitId = truckId, action = PlannedOrder.Hold pickup }

        begin :
            BoardFixture
            -> List PlannedOrder.PlannedOrder
            -> List Factory.Reinforcement
            -> QueuedUnit
            -> Maybe OrderPlanning.Model
        begin fixture orders reinforcements queued =
            OrderPlanning.startFactoryDeployment
                fixture.map
                fixture.units
                fixture.movementRules
                reinforcements
                queued
                (unit queued.id queued.kind (Location.OnMap factory))
                Nothing
                (OrderPlanning.setOrders orders OrderPlanning.init)

        savesPickup :
            BoardFixture
            -> List PlannedOrder.PlannedOrder
            -> PlannedOrder.PlannedOrder
            -> Bool
        savesPickup fixture orders expected =
            let
                context : OrderPlanning.SubmissionContext
                context =
                    submissionContext fixture

                result : OrderPlanning.Model
                result =
                    OrderPlanning.FactoryDeploymentOrdered
                        (OrderPlanning.UnitDeployment waiting)
                        [ expected ]

                submitted :
                    Result
                        OrderPlanning.InvariantViolation
                        (List PlannedOrder.PlannedOrder)
                submitted =
                    OrderPlanning.submissionOrders
                        { context | reinforcement = fixtureReinforcement [ infantry ] }
                        [ expected ]
                        (Plan.addDeployment waiting Plan.empty)
            in
            case begin fixture orders [] infantry of
                Just placing ->
                    (OrderPlanning.selectTile
                        fixture.map
                        fixture.units
                        fixture.ownPlayer
                        fixture.movementRules
                        []
                        []
                        pickup
                        placing
                        == IC.happy result
                    )
                        && (submitted == Ok [ expected ])

                Nothing ->
                    False

        offered : Maybe OrderPlanning.Model -> Bool
        offered =
            Maybe.andThen OrderPlanning.factoryDeploymentSquares
                >> Maybe.map (List.member pickup)
                >> Maybe.withDefault False

        parked : BoardFixture
        parked =
            board [ truck ]

        arriving : BoardFixture
        arriving =
            board [ Unit.setOnMap start truck ]

        arrival : PlannedOrder.PlannedOrder
        arrival =
            fixtureMove truckId start pickup

        departure : PlannedOrder.PlannedOrder
        departure =
            fixtureMove truckId pickup start

        enemy : BoardFixture
        enemy =
            board [ { truck | playerNumber = PlayerNumber.Player2 } ]

        gun : QueuedUnit
        gun =
            { infantry | kind = Kind.FieldGun }

        lastBerth : Unit
        lastBerth =
            Unit.setCargoCapacity 1 truck

        full : BoardFixture
        full =
            board
                [ lastBerth
                , unit otherId Kind.Infantry (Location.Aboard truckId)
                ]

        reserved : List Factory.Reinforcement
        reserved =
            List.filterMap
                (fixtureReinforcement [ { infantry | id = otherId } ])
                [ { waiting | unitId = otherId } ]

        anotherRider :
            BoardFixture
            -> List PlannedOrder.PlannedOrder
            -> Bool
        anotherRider fixture orders =
            offered (begin fixture orders reserved infantry)
    in
    List.concat
        [ expect "direct deployment gives an unordered truck a hold"
            (savesPickup parked [] hold)
        , expect "direct deployment preserves a parked truck's hold"
            (savesPickup parked [ hold ] hold)
        , expect "ordering the truck first preserves its pickup route"
            (savesPickup arriving [ arrival ] arrival)
        , expect "revoking the parked truck cancels its direct deployment"
            (OrderDependencies.revokeDependentDeployments
                parked.units
                { before = [ hold ], after = [] }
                (Plan.addDeployment waiting Plan.empty)
                == Plan.empty
            )
        , expect "only infantry can deploy directly into a friendly parked truck"
            (not (offered (begin parked [] [] gun))
                && not (offered (begin enemy [] [] infantry))
                && not (offered (begin parked [ departure ] [] infantry))
            )
        , expect "existing and newly reserved riders both use a berth"
            (anotherRider parked [ hold ]
                && not (anotherRider (board [ lastBerth ]) [ hold ])
                && not (offered (begin full [] [] infantry))
            )
        , expect "only one infantry can deploy on an arriving truck's empty pickup square"
            (not (anotherRider arriving [ arrival ]))
        ]


{-| Exercise route dependencies with a supplied truck fixture.
-}
deployingTruckChecks : UnitId -> UnitId -> UnitId -> List String
deployingTruckChecks truckId gunId tankId =
    let
        factory : Coordinate
        factory =
            { x = 2, y = 2 }

        exit : Coordinate
        exit =
            { x = 2, y = 1 }

        pickup : Coordinate
        pickup =
            { x = 1, y = 2 }

        blocked : Coordinate
        blocked =
            { x = 3, y = 2 }

        queued : QueuedUnit
        queued =
            { id = truckId
            , kind = Kind.Truck
            , factory = factory
            , turnsLeft = 0
            }

        fixture : BoardFixture
        fixture =
            board
                [ unit gunId Kind.FieldGun (Location.OnMap pickup)
                , unit tankId Kind.Tank (Location.OnMap blocked)
                ]

        pickWithBuildings :
            List Building
            -> Coordinate
            -> OrderPlanning.Model
            -> OrderPlanning.Model
        pickWithBuildings buildings position planning =
            OrderPlanning.selectTile
                fixture.map
                fixture.units
                fixture.ownPlayer
                fixture.movementRules
                []
                buildings
                position
                planning
                |> fixtureValue

        pick : Coordinate -> OrderPlanning.Model -> OrderPlanning.Model
        pick =
            pickWithBuildings []

        begin : Maybe OrderPlanning.Model
        begin =
            OrderPlanning.startFactoryDeployment
                fixture.map
                fixture.units
                fixture.movementRules
                []
                queued
                (unit truckId Kind.Truck (Location.OnMap factory))
                Nothing
                OrderPlanning.init
    in
    case begin of
        Nothing ->
            [ "could not start truck deployment" ]

        Just placing ->
            let
                moving : OrderPlanning.Model
                moving =
                    pick exit placing
                        |> OrderPlanning.applyOrder []
                            fixture.map
                            fixture.units
                            fixture.ownPlayer
                            fixture.movementRules
                            []
                            []
                            UnitOrder.Move
                        |> fixtureValue

                highlighted : Coordinate -> Bool
                highlighted position =
                    OrderPlanning.moveOptions moving
                        |> List.map .destination
                        |> List.member position

                rejected : DestinationFeedback
                rejected =
                    pick blocked moving
                        |> OrderPlanning.destinationFeedback

                saved : TurnLifecycle.Phase
                saved =
                    TurnLifecycle.applyPlanningEdit
                        fixture.units
                        { unitPlanning = moving
                        , factoryPlan = Plan.empty
                        }
                        (pick pickup moving)

                plan : Plan.Plan
                plan =
                    TurnLifecycle.draftFactoryPlan saved

                submission : OrderPlanning.SubmissionContext
                submission =
                    submissionContext fixture

                wait : PlannedOrder.PlannedOrder
                wait =
                    { unitId = gunId
                    , action = PlannedOrder.Hold pickup
                    }

                refinery : Building
                refinery =
                    { kind = BuildingKind.Refinery
                    , position = pickup
                    , owner = Just fixture.ownPlayer
                    , stock = Just { current = 28, maximum = 4096 }
                    , hp = { current = 2, maximum = 2 }
                    }

                loaded : OrderPlanning.Model
                loaded =
                    pickWithBuildings [ refinery ] pickup moving
                        |> confirmPickup [ StockLoad 1 ]

                depotPickup : OrderPlanning.Model
                depotPickup =
                    pickWithBuildings
                        [ { refinery | kind = BuildingKind.Supply, owner = Nothing, stock = Nothing } ]
                        pickup
                        moving

                depotLoad : OrderPlanning.Model
                depotLoad =
                    confirmPickup [ StockLoad 1 ] depotPickup

                withSupplies : Plan.Deployment -> OrderPlanning.CompletedDeployment
                withSupplies deployment =
                    OrderPlanning.UnitDeployment
                        { deployment | order = Plan.LoadDepot (Plan.path deployment) 1 Nothing }

                withDrum : Plan.Deployment -> OrderPlanning.CompletedDeployment
                withDrum deployment =
                    let
                        order : Plan.DeploymentOrder
                        order =
                            Plan.LoadDrums (Plan.path deployment)
                                { drums = 1, fuel = 28 }
                                Nothing
                    in
                    OrderPlanning.UnitDeployment
                        { deployment | order = order }

                tankHold : PlannedOrder.PlannedOrder
                tankHold =
                    { unitId = tankId
                    , action = PlannedOrder.Hold blocked
                    }

                savedDestination : Maybe Coordinate
                savedDestination =
                    Plan.deploymentFor truckId plan
                        |> Maybe.map Plan.finalPosition

                planAfterRevoking : UnitId -> Plan.Plan
                planAfterRevoking id =
                    let
                        before : List PlannedOrder.PlannedOrder
                        before =
                            tankHold :: TurnLifecycle.orders saved

                        after : List PlannedOrder.PlannedOrder
                        after =
                            OrderDependencies.revoke
                                fixture.units
                                [ id ]
                                before
                                |> fixtureValue
                    in
                    OrderDependencies.revokeDependentDeployments
                        fixture.units
                        { before = before
                        , after = after
                        }
                        plan

                gunChoices : List UnitOrder.Order
                gunChoices =
                    let
                        arriving : List Factory.Reinforcement
                        arriving =
                            Plan.deployments plan
                                |> List.filterMap (fixtureReinforcement [ queued ])
                    in
                    OrderPlanning.orderChoices arriving
                        fixture.map
                        fixture.units
                        fixture.movementRules
                        []
                        (unit gunId Kind.FieldGun (Location.OnMap pickup))
                        OrderPlanning.init
                        |> fixtureValue
                        |> List.map .order
            in
            expect "a fueled truck fixture can reach the gun but cannot spawn on it or pick up a tank"
                ((pick pickup placing == placing)
                    && highlighted pickup
                    && not (highlighted blocked)
                    && (rejected == DestinationUnavailable)
                )
                ++ expect "the pickup saves the truck route separately and orders the gun to wait"
                    ((savedDestination == Just pickup)
                        && (TurnLifecycle.orders saved == [ wait ])
                    )
                ++ expect "a deploying truck can load supplies at a depot with unseen stock and retain its passenger"
                    ((OrderPlanning.orders depotLoad == [ wait ])
                        && (OrderPlanning.completedFactoryDeployment depotLoad
                                == Maybe.map withSupplies (Plan.deploymentFor truckId plan)
                           )
                    )
                ++ expect "skipping depot loading keeps the deployment route and passenger"
                    (OrderPlanning.dismissDialog depotPickup == pick pickup moving)
                ++ expect "a deploying truck can collect a drum and a passenger at the same refinery"
                    ((OrderPlanning.orders loaded == [ wait ])
                        && (OrderPlanning.completedFactoryDeployment loaded
                                == Maybe.map withDrum (Plan.deploymentFor truckId plan)
                           )
                    )
                ++ expect "the truck deployment survives revoking either the passenger hold or an unrelated hold"
                    ((planAfterRevoking gunId == plan)
                        && (planAfterRevoking tankId == plan)
                    )
                ++ expect "the waiting gun can move away or hold for the deploying truck"
                    (gunChoices == [ UnitOrder.Move, UnitOrder.HoldPosition ])
                ++ expect "the truck pickup passes submission with the other unit's default hold"
                    (OrderPlanning.submissionOrders
                        { submission | reinforcement = fixtureReinforcement [ queued ] }
                        (TurnLifecycle.orders saved)
                        plan
                        == Ok [ wait, tankHold ]
                    )


factoryBoardingChecks : UnitId -> UnitId -> UnitId -> List String
factoryBoardingChecks passengerId truckId otherId =
    let
        exit : Coordinate
        exit =
            { x = 1, y = 1 }

        start : Coordinate
        start =
            { x = 2, y = 1 }

        meeting : Coordinate
        meeting =
            { x = 1, y = 2 }

        truck : Unit
        truck =
            unit truckId Kind.Truck (Location.OnMap start)

        passenger : QueuedUnit
        passenger =
            { id = passengerId
            , kind = Kind.FieldGun
            , factory = exit
            , turnsLeft = 0
            }

        waiting : Plan.Deployment
        waiting =
            { unitId = passengerId
            , destination = exit
            , exitCrate = Nothing
            , preload = Nothing
            , order = Plan.Hold
            }

        moving : Plan.Deployment
        moving =
            { waiting | order = Plan.Move [ exit, meeting ] }

        preview : Plan.Deployment -> List Unit -> OrderPlanning.Model
        preview deployment units =
            let
                moveBoard : BoardFixture
                moveBoard =
                    board units

                arrivals : List Factory.Reinforcement
                arrivals =
                    List.filterMap
                        (fixtureReinforcement [ passenger ])
                        [ deployment ]
            in
            OrderPlanning.selectUnit
                moveBoard.map
                units
                moveBoard.ownPlayer
                moveBoard.movementRules
                []
                []
                truckId
                OrderPlanning.init
                |> IC.andThen
                    (OrderPlanning.applyOrder
                        arrivals
                        moveBoard.map
                        units
                        moveBoard.ownPlayer
                        moveBoard.movementRules
                        []
                        []
                        UnitOrder.Move
                    )
                |> fixtureValue

        highlighted : Coordinate -> OrderPlanning.Model -> Bool
        highlighted square planning =
            OrderPlanning.moveOptions planning
                |> List.any (\option -> option.destination == square)

        fixture : BoardFixture
        fixture =
            board [ truck ]

        pickup : OrderPlanning.Model
        pickup =
            preview waiting fixture.units

        saved : List PlannedOrder.PlannedOrder
        saved =
            pickup
                |> OrderPlanning.extendPath
                    fixture.map
                    fixture.units
                    fixture.ownPlayer
                    fixture.movementRules
                    DirectionEnum.West
                |> OrderPlanning.confirmPath
                    fixture.map
                    fixture.units
                    fixture.ownPlayer
                    fixture.movementRules
                    []
                    []
                |> fixtureValue
                |> OrderPlanning.orders

        context : OrderPlanning.SubmissionContext
        context =
            submissionContext fixture

        prepared : Result OrderPlanning.InvariantViolation (List PlannedOrder.PlannedOrder)
        prepared =
            OrderPlanning.submissionOrders
                { context | reinforcement = fixtureReinforcement [ passenger ] }
                saved
                (Plan.addDeployment waiting Plan.empty)

        full : List Unit
        full =
            [ Unit.setCargoCapacity 1 truck
            , unit otherId Kind.Infantry (Location.Aboard truckId)
            ]

        incoming : OrderPlanning.Model
        incoming =
            preview moving fixture.units

        arrivingTruck : Plan.Deployment
        arrivingTruck =
            { waiting
                | unitId = truckId
                , destination = start
                , order = Plan.Move [ start, exit ]
            }

        truckPlan : Plan.Plan
        truckPlan =
            Plan.addDeployment arrivingTruck Plan.empty

        secondPassenger : Unit
        secondPassenger =
            unit otherId Kind.Infantry (Location.OnMap meeting)

        boarding : PlannedOrder.PlannedOrder
        boarding =
            { unitId = otherId
            , action =
                PlannedOrder.Move
                    { move =
                        { destination = exit
                        , path = [ meeting, exit ]
                        , cost = 2
                        }
                    , unloads = []
                    }
            }

        arrivingPassenger : Plan.Deployment
        arrivingPassenger =
            let
                origin : Coordinate
                origin =
                    { x = 0, y = 1 }
            in
            { waiting
                | destination = origin
                , order = Plan.Move [ origin, exit ]
            }

        passengerPlan : Plan.Plan
        passengerPlan =
            Plan.addDeployment arrivingPassenger Plan.empty

        mixed : BoardFixture
        mixed =
            board [ truck, secondPassenger ]

        revokePickup : UnitId -> TurnLifecycle.Phase
        revokePickup id =
            let
                before : OrderPlanning.Model
                before =
                    OrderPlanning.setOrders
                        (boarding :: saved)
                        OrderPlanning.init

                after : OrderPlanning.Model
                after =
                    OrderPlanning.revokeOrders mixed.units [ id ] before
                        |> fixtureValue
            in
            TurnLifecycle.applyPlanningEdit mixed.units
                { unitPlanning = before
                , factoryPlan = passengerPlan
                }
                after

        withoutRider : TurnLifecycle.Phase
        withoutRider =
            revokePickup otherId

        withoutTruck : TurnLifecycle.Phase
        withoutTruck =
            revokePickup truckId

        mixedSubmission : OrderPlanning.SubmissionContext
        mixedSubmission =
            let
                initial : OrderPlanning.SubmissionContext
                initial =
                    submissionContext mixed
            in
            { initial | reinforcement = fixtureReinforcement [ passenger ] }

        defaultHold : PlannedOrder.PlannedOrder
        defaultHold =
            { unitId = otherId, action = PlannedOrder.Hold meeting }

        queuedTruck : QueuedUnit
        queuedTruck =
            { passenger | id = truckId, kind = Kind.Truck }

        cancelDeployment :
            List Unit
            -> List PlannedOrder.PlannedOrder
            -> Plan.Plan
            -> Plan.Deployment
            -> Maybe OrderDependencies.DeploymentRevocations
        cancelDeployment units orders plan deployment =
            fixtureReinforcement [ passenger, queuedTruck ] deployment
                |> Maybe.map
                    (OrderDependencies.deploymentRevocations
                        units
                        orders
                        plan
                    )

        cancelPassenger :
            List PlannedOrder.PlannedOrder
            -> Maybe OrderDependencies.DeploymentRevocations
        cancelPassenger orders =
            cancelDeployment
                mixed.units
                orders
                passengerPlan
                arrivingPassenger

        bothDeploying : Plan.Plan
        bothDeploying =
            Plan.addDeployment arrivingTruck passengerPlan

        passengerOnly : Maybe OrderDependencies.DeploymentRevocations
        passengerOnly =
            Just { orders = [], deployments = [ passengerId ] }

        retainedTruck : Plan.Plan
        retainedTruck =
            OrderDependencies.revokeDependentDeployments
                [ unit passengerId Kind.FieldGun (Location.OnMap exit)
                , secondPassenger
                ]
                { before =
                    [ { unitId = passengerId
                      , action = PlannedOrder.Hold exit
                      }
                    , boarding
                    ]
                , after = [ boarding ]
                }
                truckPlan

        sharedPlan : Plan.Plan
        sharedPlan =
            Plan.addDeployment waiting truckPlan

        revokingDeployment : Maybe OrderDependencies.DeploymentRevocations
        revokingDeployment =
            cancelDeployment
                [ secondPassenger ]
                [ boarding ]
                sharedPlan
                waiting

        revokingTruck : Maybe OrderDependencies.DeploymentRevocations
        revokingTruck =
            cancelDeployment
                [ secondPassenger ]
                [ boarding ]
                bothDeploying
                arrivingTruck

        withReinforcements : Factory.Transport
        withReinforcements =
            Factory.transport
                (List.filterMap (fixtureReinforcement [ passenger ]) [ waiting ])
                fixture.units
                saved
    in
    List.concat
        [ expect "a truck can pick up a deployment at its exit without duplicating its order"
            (highlighted exit pickup
                && (List.map .unitId saved == [ truckId ])
                && (List.map PlannedOrder.destination saved == [ exit ])
                && (prepared == Ok saved)
            )
        , expect "a moving reinforcement can be collected only at its destination"
            (highlighted meeting incoming
                && not (highlighted exit incoming)
            )
        , expect "a truck with no berth cannot pick up a deployment"
            (not (highlighted exit (preview waiting full)))
        , expect "the cargo picker reserves a berth for the deploying passenger"
            (PlannedTransport.cargoRoom
                withReinforcements.units
                truck
                withReinforcements.orders
                == 1
            )
        , expect "canceling a pickup leaves the waiting deployment in place"
            (OrderDependencies.revokeDependentDeployments
                fixture.units
                { before = saved, after = [] }
                (Plan.addDeployment waiting Plan.empty)
                == Plan.addDeployment waiting Plan.empty
            )
        , expect "revoking the on-map rider keeps the truck and moving reinforcement ready to submit"
            ((TurnLifecycle.orders withoutRider == saved)
                && (TurnLifecycle.draftFactoryPlan withoutRider == passengerPlan)
                && (OrderPlanning.submissionOrders mixedSubmission
                        (TurnLifecycle.orders withoutRider)
                        (TurnLifecycle.draftFactoryPlan withoutRider)
                        == Ok (saved ++ [ defaultHold ])
                   )
            )
        , expect "revoking the truck clears both on-map and deploying boarding moves"
            (List.isEmpty (TurnLifecycle.orders withoutTruck)
                && (TurnLifecycle.draftFactoryPlan withoutTruck == Plan.empty)
            )
        , expect "revoking a deploying rider keeps the truck with or without another rider"
            ((cancelPassenger (boarding :: saved) == passengerOnly)
                && (cancelPassenger saved == passengerOnly)
                && (cancelDeployment [] [] bothDeploying arrivingPassenger == passengerOnly)
            )
        , expect "revoking a deploying truck clears both riders' moves"
            (revokingTruck
                == Just
                    { orders = [ otherId ]
                    , deployments = [ truckId, passengerId ]
                    }
            )
        , expect "revoking one rider keeps a deployed truck and its other rider"
            ((retainedTruck == truckPlan)
                && (revokingDeployment == passengerOnly)
            )
        ]


reservedFactoryDestinationChecks : UnitId -> UnitId -> List String
reservedFactoryDestinationChecks tankId deploymentId =
    let
        tank : Unit
        tank =
            unit tankId Kind.Tank (Location.OnMap { x = 1, y = 1 })

        fixture : BoardFixture
        fixture =
            board [ tank ]

        rules : List Movement.Rule
        rules =
            [ movementRule Kind.Tank ]

        exit : Coordinate
        exit =
            { x = 2, y = 1 }

        beyond : Coordinate
        beyond =
            { x = 3, y = 1 }

        selected : OrderPlanning.Model
        selected =
            OrderPlanning.selectUnit fixture.map fixture.units fixture.ownPlayer rules [] [] tankId OrderPlanning.init
                |> fixtureValue

        queued : QueuedUnit
        queued =
            { id = deploymentId
            , kind = Kind.Infantry
            , factory = exit
            , turnsLeft = 0
            }

        reserved : List Factory.Reinforcement
        reserved =
            [ { unitId = deploymentId
              , destination = exit
              , exitCrate = Nothing
              , preload = Nothing
              , order = Plan.Hold
              }
            ]
                |> List.filterMap (fixtureReinforcement [ queued ])

        picking : List Factory.Reinforcement -> UnitOrder.Order -> OrderPlanning.Model
        picking deployments order =
            OrderPlanning.applyOrder deployments fixture.map fixture.units fixture.ownPlayer rules [] [] order selected
                |> fixtureValue

        pick : Coordinate -> OrderPlanning.Model -> OrderPlanning.Model
        pick destination planning =
            OrderPlanning.selectTile fixture.map fixture.units fixture.ownPlayer rules [] [] destination planning
                |> fixtureValue

        previewAtExit : OrderPlanning.Model
        previewAtExit =
            picking reserved UnitOrder.Move
                |> OrderPlanning.extendPath fixture.map fixture.units fixture.ownPlayer rules DirectionEnum.East

        confirmedAtExit : OrderPlanning.Model
        confirmedAtExit =
            OrderPlanning.confirmPath fixture.map fixture.units fixture.ownPlayer rules [] [] previewAtExit
                |> fixtureValue

        unavailable : OrderPlanning.Model -> Bool
        unavailable planning =
            List.isEmpty (OrderPlanning.orders planning)
                && (OrderPlanning.destinationFeedback planning == DestinationUnavailable)
    in
    expect "factory exits are reserved for both move and attack move"
        (List.all
            (\order ->
                let
                    planning : OrderPlanning.Model
                    planning =
                        picking reserved order
                in
                not (List.member exit (List.map .destination (OrderPlanning.moveOptions planning)))
                    && unavailable (pick exit planning)
            )
            [ UnitOrder.Move, UnitOrder.AttackMove ]
        )
        ++ expect "the keyboard can trace through a factory exit but cannot save it as a destination"
            (Maybe.map .destination (OrderPlanning.pathPreview previewAtExit)
                == Just exit
                && unavailable confirmedAtExit
                && (List.map PlannedOrder.destination (OrderPlanning.orders (pick beyond previewAtExit)) == [ beyond ])
            )
        ++ expect "a move can end on a square without a saved factory exit"
            (List.map PlannedOrder.destination (OrderPlanning.orders (pick exit (picking [] UnitOrder.Move))) == [ exit ])


factorySubmissionChecks : UnitId -> UnitId -> UnitId -> List String
factorySubmissionChecks queuedId truckId passengerId =
    let
        factory : Coordinate
        factory =
            { x = 2, y = 1 }

        exit : Coordinate
        exit =
            { x = 2, y = 2 }

        destination : Coordinate
        destination =
            { x = 2, y = 3 }

        freeSquare : Coordinate
        freeSquare =
            { x = 3, y = 2 }

        queued : QueuedUnit
        queued =
            { id = queuedId, kind = Kind.Infantry, factory = factory, turnsLeft = 0 }

        plan : Plan.Plan
        plan =
            Plan.addDeployment
                { unitId = queuedId
                , destination = exit
                , exitCrate = Nothing
                , preload = Nothing
                , order = Plan.Move [ exit, destination ]
                }
                Plan.empty

        prepare :
            List Unit
            -> List PlannedOrder.PlannedOrder
            -> Result OrderPlanning.InvariantViolation (List PlannedOrder.PlannedOrder)
        prepare units drafts =
            let
                context : OrderPlanning.SubmissionContext
                context =
                    submissionContext (board units)
            in
            OrderPlanning.submissionOrders
                { context | reinforcement = fixtureReinforcement [ queued ] }
                drafts
                plan

        truckAt : Coordinate -> Unit
        truckAt position =
            unit truckId Kind.Truck (Location.OnMap position)

        truckMove : Coordinate -> Coordinate -> PlannedOrder.PlannedOrder
        truckMove =
            fixtureMove truckId

        departure : PlannedOrder.PlannedOrder
        departure =
            truckMove destination { x = 3, y = 3 }

        unrelatedPlan : Plan.Plan
        unrelatedPlan =
            Plan.empty
                |> Plan.addPurchase { factory = factory, product = Plan.UnitProduct Kind.Infantry }
                |> Plan.addDeployment
                    { unitId = passengerId
                    , destination = freeSquare
                    , exitCrate = Nothing
                    , preload = Nothing
                    , order = Plan.Hold
                    }

        combinedPlan : Plan.Plan
        combinedPlan =
            List.foldl Plan.addDeployment unrelatedPlan (Plan.deployments plan)

        preparePair :
            Plan.Plan
            -> Result OrderPlanning.InvariantViolation (List PlannedOrder.PlannedOrder)
        preparePair deployments =
            let
                context : OrderPlanning.SubmissionContext
                context =
                    submissionContext (board [])

                second : QueuedUnit
                second =
                    { queued
                        | id = passengerId
                        , factory = freeSquare
                    }
            in
            OrderPlanning.submissionOrders
                { context | reinforcement = fixtureReinforcement [ queued, second ] }
                []
                deployments

        sharedDestination : Plan.Plan
        sharedDestination =
            Plan.addDeployment
                { unitId = passengerId
                , destination = freeSquare
                , exitCrate = Nothing
                , preload = Nothing
                , order =
                    Plan.Move
                        [ freeSquare
                        , { x = 3, y = 3 }
                        , destination
                        ]
                }
                plan

        sharedExit : Plan.Plan
        sharedExit =
            Plan.addDeployment
                { unitId = passengerId
                , destination = exit
                , exitCrate = Nothing
                , preload = Nothing
                , order = Plan.Hold
                }
                plan

        followingOrder : PlannedOrder.PlannedOrder
        followingOrder =
            { unitId = passengerId
            , action =
                PlannedOrder.Move
                    { move =
                        { destination = destination
                        , cost = 4
                        , path = [ freeSquare, { x = 3, y = 3 }, destination ]
                        }
                    , unloads = []
                    }
            }

        chainOrders : List PlannedOrder.PlannedOrder
        chainOrders =
            [ departure, followingOrder ]

        chainUnits : List Unit
        chainUnits =
            [ truckAt destination
            , unit passengerId Kind.Infantry (Location.OnMap freeSquare)
            ]

        chainPlan : Plan.Plan
        chainPlan =
            Plan.addDeployment
                { unitId = queuedId
                , destination = exit
                , exitCrate = Nothing
                , preload = Nothing
                , order = Plan.Move [ exit, freeSquare ]
                }
                Plan.empty

        revokeChainDeployments : List PlannedOrder.PlannedOrder -> Plan.Plan
        revokeChainDeployments retained =
            OrderDependencies.revokeDependentDeployments
                chainUnits
                { before = chainOrders, after = retained }
                chainPlan

        unloadAtExit : PlannedOrder.PlannedOrder
        unloadAtExit =
            { unitId = truckId
            , action =
                PlannedOrder.Unload
                    { position = freeSquare
                    , unloads = [ { unitId = passengerId, destination = exit } ]
                    }
            }

        blockedExit : Factory.ExitBlocker -> OrderPlanning.InvariantViolation
        blockedExit reason =
            OrderPlanning.FactoryDeploymentBlocked
                queued
                (OrderPlanning.DeploymentExit exit reason)

        beforeRevoking : OrderPlanning.Model
        beforeRevoking =
            OrderPlanning.setOrders [ departure ] OrderPlanning.init

        afterRevoking : TurnLifecycle.Phase
        afterRevoking =
            TurnLifecycle.applyPlanningEdit
                [ truckAt destination ]
                { unitPlanning = beforeRevoking, factoryPlan = combinedPlan }
                (OrderPlanning.setOrders [] beforeRevoking)
    in
    expect "a factory exit is blocked by a truck moving away from it"
        (prepare [ truckAt exit ] [ truckMove exit freeSquare ]
            == Err (blockedExit (Factory.ExitOccupied truckId))
        )
        ++ expect "a default hold can block a factory exit"
            (prepare [ truckAt exit ] [] == Err (blockedExit (Factory.ExitOccupied truckId)))
        ++ expect "a deployed passenger can meet a truck at the end of both routes"
            (prepare [ truckAt { x = 3, y = 3 } ] [ truckMove { x = 3, y = 3 } destination ]
                == Ok [ truckMove { x = 3, y = 3 } destination ]
            )
        ++ expect "a moving tank still blocks a factory route's final destination"
            (prepare [ unit truckId Kind.Tank (Location.OnMap { x = 3, y = 3 }) ] [ truckMove { x = 3, y = 3 } destination ]
                == Err
                    (OrderPlanning.FactoryDeploymentBlocked
                        queued
                        (OrderPlanning.DeploymentDestination destination (Factory.UnitArrival truckId))
                    )
            )
        ++ expect "a factory route can end where a truck plans to move away"
            (prepare [ truckAt destination ] [ departure ] == Ok [ departure ])
        ++ expect "a moving and a holding deployment ignore their own reservations"
            (preparePair combinedPlan == Ok [])
        ++ expect "a second deployment still blocks a shared exit"
            (preparePair sharedExit
                == Err
                    (blockedExit
                        (Factory.ExitReserved (Factory.FactoryExit passengerId))
                    )
            )
        ++ expect "a second deployment still blocks a shared destination"
            (preparePair sharedDestination
                == Err
                    (OrderPlanning.FactoryDeploymentBlocked
                        queued
                        (OrderPlanning.DeploymentDestination
                            destination
                            (Factory.FactoryDestination passengerId)
                        )
                    )
            )
        ++ expect "revoking a departure clears the dependent factory deployment and preserves other factory orders"
            (TurnLifecycle.orders afterRevoking
                == []
                && TurnLifecycle.draftFactoryPlan afterRevoking
                == unrelatedPlan
            )
        ++ expect "a factory deployment stays saved while its departure dependency remains"
            (revokeChainDeployments chainOrders == chainPlan)
        ++ expect "revoking a departure also clears factory deployments depending on a revoked follower"
            ((OrderDependencies.revoke chainUnits [ truckId ] chainOrders
                |> IC.map revokeChainDeployments
             )
                == IC.happy Plan.empty
            )
        ++ expect "a passenger unload can block a factory exit"
            (prepare [ truckAt freeSquare ] [ unloadAtExit ]
                == Err
                    (blockedExit
                        (Factory.ExitReserved
                            (Factory.PassengerUnload { truckId = truckId, passengerId = passengerId })
                        )
                    )
            )
        ++ expect "a deployment referencing a missing queued unit reports a planning invariant violation"
            (OrderPlanning.submissionOrders (submissionContext (board [])) [] plan
                == Err
                    (OrderPlanning.FactoryDeploymentUnitNotFound
                        { unitId = queuedId, exit = exit, destination = destination }
                    )
            )


factoryUnloadReservationChecks : UnitId -> UnitId -> UnitId -> List String
factoryUnloadReservationChecks queuedId truckId passengerId =
    let
        factory : Coordinate
        factory =
            { x = 2, y = 1 }

        exit : Coordinate
        exit =
            { x = 2, y = 2 }

        destination : Coordinate
        destination =
            { x = 3, y = 1 }

        truckPosition : Coordinate
        truckPosition =
            { x = 3, y = 2 }

        queued : QueuedUnit
        queued =
            { id = queuedId, kind = Kind.Infantry, factory = factory, turnsLeft = 0 }

        fixture : BoardFixture
        fixture =
            board
                [ unit truckId Kind.Truck (Location.OnMap truckPosition)
                , unit passengerId Kind.Infantry (Location.Aboard truckId)
                ]

        deployment : Plan.Plan
        deployment =
            Plan.addDeployment
                { unitId = queuedId
                , destination = exit
                , exitCrate = Nothing
                , preload = Nothing
                , order = Plan.Move [ exit, factory, destination ]
                }
                Plan.empty

        initialTurn : CurrentTurn.Model
        initialTurn =
            CurrentTurn.init
                { turn = { number = 1, submitted = False, opponentSubmitted = False, outcome = Nothing, resolution = Nothing }
                , playbackFrames = []
                , acceptedPlan = Nothing
                }

        picker : Plan.Plan -> CurrentTurn.Model
        picker factoryPlan =
            initialTurn
                |> CurrentTurn.mapPhase (TurnLifecycle.setFactoryPlan factoryPlan)
                |> CurrentTurn.mapPlanning fixture.units
                    (OrderPlanning.startStationaryUnload truckId truckPosition >> IC.happy)
                |> fixtureValue
                |> CurrentTurn.mapPlanning fixture.units
                    (OrderPlanning.toggleUnloadPassenger passengerId True
                        >> OrderPlanning.confirmPassengers
                            fixture.map
                            fixture.units
                            fixture.ownPlayer
                            fixture.movementRules
                            []
                            []
                    )
                |> fixtureValue

        selectExit : Coordinate -> CurrentTurn.Model -> CurrentTurn.Model
        selectExit square turn =
            CurrentTurn.mapPlanning fixture.units
                (OrderPlanning.chooseUnloadSquare
                    fixture.map
                    fixture.units
                    fixture.ownPlayer
                    fixture.movementRules
                    []
                    []
                    square
                )
                turn
                |> fixtureValue

        deploymentFirst : CurrentTurn.Model
        deploymentFirst =
            picker deployment

        unreserved : CurrentTurn.Model
        unreserved =
            picker Plan.empty

        destinations : CurrentTurn.Model -> List Coordinate
        destinations turn =
            TurnLifecycle.planning turn.phase
                |> Maybe.map OrderPlanning.moveOptions
                |> Maybe.withDefault []
                |> List.map .destination

        unloadFirst : List PlannedOrder.PlannedOrder
        unloadFirst =
            selectExit exit unreserved |> .phase |> TurnLifecycle.orders

        exits : Factory.ExitReservations
        exits =
            Factory.exitReservations
                fixture.ownPlayer
                fixture.units
                unloadFirst
                []

        factoryOptions : List Coordinate
        factoryOptions =
            Factory.deploymentTargets
                fixture.map
                fixture.movementRules
                exits
                queued
                (unit queued.id queued.kind (Location.OnMap factory))
                |> List.map .position
    in
    expect "a saved deployment excludes its exit and destination from the passenger picker"
        (List.member exit (destinations unreserved)
            && List.member destination (destinations unreserved)
            && not (List.member exit (destinations deploymentFirst))
            && not (List.member destination (destinations deploymentFirst))
            && List.member { x = 4, y = 2 } (destinations deploymentFirst)
        )
        ++ expect "a passenger cannot save an unload on the deployment square"
            (selectExit exit deploymentFirst
                |> .phase
                |> TurnLifecycle.orders
                |> List.concatMap PlannedOrder.unloads
                |> List.isEmpty
            )
        ++ expect "an unload saved first excludes that square from factory deployment"
            ((List.concatMap PlannedOrder.unloads unloadFirst
                == [ { unitId = passengerId, destination = exit } ]
             )
                && not (List.member exit factoryOptions)
                && List.member factory factoryOptions
            )


missingPlanningDataChecks : UnitId -> UnitId -> UnitId -> List String
missingPlanningDataChecks infantryId truckId otherTruckId =
    let
        origin : Coordinate
        origin =
            { x = 1, y = 1 }

        truck : Unit
        truck =
            unit truckId Kind.Truck (Location.OnMap origin)

        otherTruck : Unit
        otherTruck =
            unit otherTruckId Kind.Truck (Location.OnMap { x = 4, y = 3 })

        passenger : Unit
        passenger =
            unit infantryId Kind.Infantry (Location.Aboard truckId)

        context : BoardFixture
        context =
            board [ truck, otherTruck, passenger ]

        checklist : OrderPlanning.Model
        checklist =
            OrderPlanning.startStationaryUnload truckId origin OrderPlanning.init

        eligibility :
            List Movement.Rule
            -> Unit
            -> InvariantCheck OrderPlanning.InvariantViolation Bool
        eligibility rules infantry =
            OrderPlanning.canSelectUnloadCargo
                context.map
                [ truck, otherTruck, infantry ]
                context.ownPlayer
                rules
                []
                (UnloadCargo.Passenger infantryId)
                checklist

        wrongTruck : OrderPlanning.InvariantViolation
        wrongTruck =
            OrderPlanning.PassengerNotAboard { passengerId = infantryId, truckId = truckId }

        missingRule : Unit -> OrderPlanning.InvariantViolation
        missingRule mover =
            OrderPlanning.MovementInvariantViolated
                (Movement.RuleNotFound { unitId = mover.id, kind = mover.kind })

        applyTruckOrder :
            UnitOrder.Order
            -> List Movement.Rule
            -> InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        applyTruckOrder order rules =
            let
                selected : OrderPlanning.Model
                selected =
                    OrderPlanning.setSelection
                        (Just (UnitSelection { id = truckId, interaction = Selection.openOrderMenu }))
                        OrderPlanning.init
            in
            OrderPlanning.applyOrder []
                context.map
                context.units
                context.ownPlayer
                rules
                []
                []
                order
                selected

        move :
            List Movement.Rule
            -> InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        move =
            applyTruckOrder UnitOrder.Move

        truckOnly : List Movement.Rule
        truckOnly =
            [ movementRule Kind.Truck ]

        destination : Coordinate
        destination =
            { x = 1, y = 2 }

        movingChecklist : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        movingChecklist =
            move truckOnly
                |> IC.map (OrderPlanning.previewTile context.map context.units context.ownPlayer truckOnly destination)
                |> IC.andThen (OrderPlanning.confirmPath context.map context.units context.ownPlayer truckOnly [] [])

        otherTruckHold : PlannedOrder.PlannedOrder
        otherTruckHold =
            { unitId = otherTruckId, action = PlannedOrder.Hold { x = 4, y = 3 } }

        prepareSubmission :
            List Unit
            -> Result OrderPlanning.InvariantViolation (List PlannedOrder.PlannedOrder)
        prepareSubmission units =
            OrderPlanning.submissionOrders
                (submissionContext { context | units = units })
                [ otherTruckHold ]
                Plan.empty
    in
    List.concat
        [ expect "a passenger aboard the selected truck can be unloaded"
            (eligibility context.movementRules passenger == IC.happy True)
        , expect "a ground unit has no unload options for the selected truck"
            (eligibility context.movementRules (Unit.setOnMap origin passenger)
                == IC.violated wrongTruck False
            )
        , expect "another truck's passenger has no unload options for the selected truck"
            (eligibility context.movementRules (Unit.setLocation (Location.Aboard otherTruckId) passenger)
                == IC.violated wrongTruck False
            )
        , expect "a missing passenger movement rule disables the unload choice and reports why"
            (eligibility [ movementRule Kind.Truck ] passenger == IC.violated (missingRule passenger) False)
        , expect "confirming a truck route opens the checklist and reports a missing passenger rule"
            ((IC.error movingChecklist == Just (missingRule passenger))
                && (OrderPlanning.unloadChoice (fixtureValue movingChecklist) /= Nothing)
            )
        , expect "a missing movement rule leaves the route picker empty and reports why"
            (let
                checked : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
                checked =
                    move [ movementRule Kind.Infantry ]
             in
             (IC.error checked == Just (missingRule truck))
                && List.isEmpty (OrderPlanning.moveOptions (fixtureValue checked))
            )
        , expect "a rule with no affordable routes leaves the route picker empty without an error"
            (let
                truckRule : Movement.Rule
                truckRule =
                    movementRule Kind.Truck

                checked : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
                checked =
                    move [ { truckRule | budget = 0 } ]
             in
             (IC.error checked == Nothing)
                && List.isEmpty (OrderPlanning.moveOptions (fixtureValue checked))
            )
        , expect "submission fills in a normal hold for an unassigned passenger"
            (prepareSubmission context.units
                == Ok
                    [ otherTruckHold
                    , { unitId = truckId, action = PlannedOrder.Hold origin }
                    , { unitId = infantryId, action = PlannedOrder.Hold origin }
                    ]
            )
        , expect "submission reports a missing default hold as a unit order preparation failure"
            (prepareSubmission [ otherTruck, passenger ]
                == Err (OrderPlanning.OrderUnitHasNoPosition infantryId)
            )
        ]


interruptedDismountChecks : UnitId -> UnitId -> UnitId -> List String
interruptedDismountChecks infantryId truckId passengerId =
    case ( UnitId.parse "4", UnitId.parse "5", UnitId.parse "6" ) of
        ( Ok otherTruckId, Ok gunId, Ok otherUnitId ) ->
            let
                context : BoardFixture
                context =
                    board
                        [ unit truckId Kind.Truck (Location.OnMap { x = 1, y = 1 })
                        , unit infantryId Kind.Infantry (Location.Aboard truckId)
                        , unit passengerId Kind.Infantry (Location.Aboard truckId)
                        , unit otherTruckId Kind.Truck (Location.OnMap { x = 4, y = 3 })
                        , unit gunId Kind.FieldGun (Location.Aboard otherTruckId)
                        , unit otherUnitId Kind.Tank (Location.OnMap { x = 0, y = 0 })
                        ]

                picker : OrderPlanning.Model
                picker =
                    OrderPlanning.init
                        |> OrderPlanning.setOrders
                            [ { unitId = truckId
                              , action =
                                    PlannedOrder.Unload
                                        { position = { x = 1, y = 1 }
                                        , unloads =
                                            [ { unitId = infantryId, destination = { x = 1, y = 2 } }
                                            , { unitId = passengerId, destination = { x = 2, y = 1 } }
                                            ]
                                        }
                              }
                            , unrelatedOrder
                            ]
                        |> OrderPlanning.setSelection (Just (Inspecting (UnitInspection truckId)))
                        |> (OrderPlanning.promptDismountedOrders context.map context.units >> fixtureValue)

                ready : OrderPlanning.Model
                ready =
                    OrderPlanning.selectDismountedInfantry context.units infantryId picker |> fixtureValue

                missingPassenger : List Unit
                missingPassenger =
                    List.filter (\passenger -> passenger.id /= infantryId) context.units

                misplacedPassenger : List Unit
                misplacedPassenger =
                    let
                        displace : Unit -> Unit
                        displace passenger =
                            if passenger.id == infantryId then
                                Unit.setLocation (Location.Aboard otherTruckId) passenger

                            else
                                passenger
                    in
                    List.map displace context.units

                unrelatedOrder : PlannedOrder.PlannedOrder
                unrelatedOrder =
                    { unitId = otherUnitId, action = PlannedOrder.Hold { x = 0, y = 0 } }

                cancel : OrderPlanning.Model -> OrderPlanning.Model
                cancel model =
                    OrderPlanning.cancelInteraction context.map context.units model |> fixtureValue

                escaped : OrderPlanning.Model
                escaped =
                    cancel picker

                firstOrder : OrderPlanning.Model
                firstOrder =
                    choose UnitOrder.HoldPosition ready

                holdRemaining : OrderPlanning.Model -> OrderPlanning.Model
                holdRemaining =
                    OrderPlanning.holdRemainingInfantry context.units >> fixtureValue

                completed : OrderPlanning.Model
                completed =
                    choose UnitOrder.HoldPosition firstOrder

                choose :
                    UnitOrder.Order
                    -> OrderPlanning.Model
                    -> OrderPlanning.Model
                choose order =
                    OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        []
                        []
                        order
                        >> fixtureValue

                moveTo :
                    Coordinate
                    -> OrderPlanning.Model
                    -> OrderPlanning.Model
                moveTo destination =
                    OrderPlanning.selectTile
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        []
                        []
                        destination
                        >> fixtureValue

                movingInfantry : OrderPlanning.Model
                movingInfantry =
                    choose UnitOrder.Move ready

                infantryExit : Coordinate
                infantryExit =
                    { x = 1, y = 2 }

                departing : OrderPlanning.Model
                departing =
                    moveTo { x = 1, y = 3 } movingInfantry

                canFollow :
                    UnitOrder.Order
                    -> OrderPlanning.Model
                    -> Bool
                canFollow order model =
                    choose order model
                        |> OrderPlanning.moveOptions
                        |> List.map .destination
                        |> List.member infantryExit

                following : OrderPlanning.Model
                following =
                    departing
                        |> choose UnitOrder.Move
                        |> moveTo infantryExit

                afterRevocation : OrderPlanning.Model
                afterRevocation =
                    following
                        |> OrderPlanning.revokeOrders
                            context.units
                            [ infantryId ]
                        |> fixtureValue

                checklist : OrderPlanning.Model
                checklist =
                    OrderPlanning.startStationaryUnload truckId { x = 1, y = 1 } ready

                movingChecklist : OrderPlanning.Model
                movingChecklist =
                    OrderPlanning.startUnload truckId
                        { destination = { x = 1, y = 2 }
                        , path = [ { x = 1, y = 1 }, { x = 1, y = 2 } ]
                        , cost = 2
                        }
                        ready

                exits : OrderPlanning.Model
                exits =
                    checklist
                        |> OrderPlanning.toggleUnloadPassenger infantryId True
                        |> OrderPlanning.toggleUnloadPassenger passengerId True
                        |> (OrderPlanning.confirmPassengers context.map context.units context.ownPlayer context.movementRules [] [] >> fixtureValue)

                firstExit : OrderPlanning.Model
                firstExit =
                    OrderPlanning.chooseUnloadSquare context.map context.units context.ownPlayer context.movementRules [] [] { x = 1, y = 2 } exits
                        |> fixtureValue

                withPassengerKind : UnitKind -> BoardFixture
                withPassengerKind kind =
                    let
                        changePassenger : Unit -> Unit
                        changePassenger original =
                            if original.id == gunId then
                                { original | kind = kind }

                            else
                                original
                    in
                    context
                        |> setBoardUnits (List.map changePassenger context.units)

                deployOtherPassenger : BoardFixture -> OrderPlanning.Model
                deployOtherPassenger fixture =
                    escaped
                        |> (OrderPlanning.selectUnit fixture.map fixture.units fixture.ownPlayer fixture.movementRules [] [] otherTruckId >> fixtureValue)
                        |> (OrderPlanning.applyOrder [] fixture.map fixture.units fixture.ownPlayer fixture.movementRules [] [] UnitOrder.Move >> fixtureValue)
                        |> (OrderPlanning.selectTile fixture.map fixture.units fixture.ownPlayer fixture.movementRules [] [] { x = 5, y = 3 } >> fixtureValue)
                        |> OrderPlanning.toggleUnloadPassenger gunId True
                        |> (OrderPlanning.confirmPassengers fixture.map fixture.units fixture.ownPlayer fixture.movementRules [] [] >> fixtureValue)
                        |> (OrderPlanning.chooseUnloadSquare fixture.map fixture.units fixture.ownPlayer fixture.movementRules [] [] { x = 5, y = 2 } >> fixtureValue)

                gunDeployed : OrderPlanning.Model
                gunDeployed =
                    deployOtherPassenger context

                infantryContext : BoardFixture
                infantryContext =
                    withPassengerKind Kind.Infantry

                infantryDeployed : OrderPlanning.Model
                infantryDeployed =
                    deployOtherPassenger infantryContext
            in
            List.concat
                [ expect "the picker lists both infantry and blocks submission"
                    (List.map (.unit >> .id) (OrderPlanning.dismountedInfantryChoices context.units picker)
                        == [ infantryId, passengerId ]
                        && OrderPlanning.submissionDrafts picker
                        == Nothing
                        && OrderPlanning.selectDismountedInfantry context.units otherUnitId picker
                        == IC.happy picker
                    )
                , expect "the picker opens orders for either infantry"
                    (Maybe.map .id (OrderPlanning.orderMenuUnit context.map context.units ready)
                        == Just infantryId
                        && Maybe.map .id
                            (OrderPlanning.selectDismountedInfantry context.units passengerId picker
                                |> fixtureValue
                                |> OrderPlanning.orderMenuUnit context.map context.units
                            )
                        == Just passengerId
                    )
                , expect "an absent saved passenger reports an invariant and preserves the other choice"
                    (let
                        checked : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
                        checked =
                            OrderPlanning.selectDismountedInfantry missingPassenger passengerId picker
                     in
                     IC.error checked
                        == Just (OrderPlanning.TransportInvariantViolated (PlannedTransport.UnloadPassengerNotFound infantryId))
                        && Maybe.map .id (OrderPlanning.orderMenuUnit context.map missingPassenger (fixtureValue checked))
                        == Just passengerId
                    )
                , expect "opening the picker reports a missing saved passenger"
                    (let
                        checked : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
                        checked =
                            picker
                                |> OrderPlanning.setSelection (Just (Inspecting (UnitInspection truckId)))
                                |> OrderPlanning.promptDismountedOrders context.map missingPassenger
                     in
                     IC.error checked
                        == Just (OrderPlanning.TransportInvariantViolated (PlannedTransport.UnloadPassengerNotFound infantryId))
                        && List.map (.unit >> .id)
                            (OrderPlanning.dismountedInfantryChoices missingPassenger (fixtureValue checked))
                        == [ passengerId ]
                    )
                , expect "bulk hold reports a wrong carrier and holds only the valid passenger"
                    (let
                        checked : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
                        checked =
                            OrderPlanning.holdRemainingInfantry misplacedPassenger picker

                        relationship : { passengerId : UnitId, truckId : UnitId }
                        relationship =
                            { passengerId = infantryId, truckId = truckId }
                     in
                     IC.error checked
                        == Just (OrderPlanning.TransportInvariantViolated (PlannedTransport.UnloadPassengerNotAboard relationship))
                        && OrderPlanning.orders (fixtureValue checked)
                        == { unitId = passengerId, action = PlannedOrder.Hold { x = 2, y = 1 } }
                        :: OrderPlanning.orders picker
                    )
                , expect "an active picker reports a missing truck order"
                    (let
                        withoutTruck : OrderPlanning.Model
                        withoutTruck =
                            OrderPlanning.ChoosingDismountedInfantry truckId [ unrelatedOrder ]
                     in
                     OrderPlanning.selectDismountedInfantry context.units infantryId withoutTruck
                        == IC.violated (OrderPlanning.DismountTruckOrderNotFound truckId) withoutTruck
                    )
                , expect "ambush leaves the unloading infantry's order menu open"
                    (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Ambush
                        ready
                        == IC.happy ready
                    )
                , expect "holding from the picker saves both holds at their exits"
                    (OrderPlanning.orders (holdRemaining picker)
                        == [ { unitId = infantryId, action = PlannedOrder.Hold { x = 1, y = 2 } }
                           , { unitId = passengerId, action = PlannedOrder.Hold { x = 2, y = 1 } }
                           ]
                        ++ OrderPlanning.orders picker
                        && OrderPlanning.submissionDrafts (holdRemaining picker)
                        /= Nothing
                    )
                , expect "saving one order advances to the next infantry and leaves bulk hold in the picker"
                    (OrderPlanning.holdRemainingInfantry context.units firstOrder
                        == IC.happy firstOrder
                        && OrderPlanning.dismountOrderProgress context.units firstOrder
                        == Just { current = 2, total = 2 }
                        && List.isEmpty (OrderPlanning.dismountedInfantryChoices context.units firstOrder)
                    )
                , expect "Escape cancels the truck and both unloads while preserving unrelated orders"
                    (OrderPlanning.orders escaped
                        == [ unrelatedOrder ]
                        && OrderPlanning.selection escaped
                        == Nothing
                    )
                , expect "Escape during the second infantry order cancels the first infantry order too"
                    (OrderPlanning.orders (cancel firstOrder) == [ unrelatedOrder ])
                , expect "Escape during infantry movement selection cancels the entire truck sequence"
                    (OrderPlanning.orders (cancel movingInfantry) == [ unrelatedOrder ])
                , expect "the second infantry can move or attack move onto a vacated exit"
                    (canFollow UnitOrder.Move departing
                        && canFollow UnitOrder.AttackMove departing
                    )
                , expect "a held exit stays reserved for both kinds of move"
                    (not (canFollow UnitOrder.Move firstOrder)
                        && not (canFollow UnitOrder.AttackMove firstOrder)
                    )
                , expect "revoking the departure cancels the follower and keeps both unloads"
                    ((List.length (OrderPlanning.orders following) == 4)
                        && (OrderPlanning.orders afterRevocation == OrderPlanning.orders picker)
                    )
                , expect "Escape cancels the checklist, exit selection, and partially chosen exits"
                    (List.all (\model -> OrderPlanning.orders (cancel model) == [ unrelatedOrder ]) [ checklist, movingChecklist, exits, firstExit ])
                , expect "Escape after the last infantry order preserves the completed plan"
                    (OrderPlanning.orders (cancel completed)
                        == OrderPlanning.orders completed
                        && List.length (OrderPlanning.orders completed)
                        == 4
                        && OrderPlanning.selection (cancel completed)
                        == Nothing
                    )
                , expect "deploying another truck's field gun does not reopen skipped infantry menus"
                    (OrderPlanning.orderMenuUnit context.map context.units gunDeployed
                        == Nothing
                        && List.length (List.concatMap PlannedOrder.unloads (OrderPlanning.orders gunDeployed))
                        == 1
                        && List.map .id (OrderPlanning.missingOrders context.map context.units context.ownPlayer (OrderPlanning.orders gunDeployed))
                        == [ truckId ]
                    )
                , expect "Escape after unloading only a field gun keeps the completed truck plan"
                    (OrderPlanning.orders (cancel gunDeployed) == OrderPlanning.orders gunDeployed)
                , expect "closing the infantry order guide keeps the sequence but Escape cancels it"
                    (let
                        readingGuide : OrderPlanning.Model
                        readingGuide =
                            OrderPlanning.openOrderGuide context.map context.units context.ownPlayer ready
                     in
                     OrderPlanning.orders (cancel readingGuide)
                        == [ unrelatedOrder ]
                        && OrderPlanning.orders (OrderPlanning.dismissDialog readingGuide)
                        == OrderPlanning.orders ready
                    )
                , expect "another truck prompts only its own dismounting infantry"
                    (List.map (.unit >> .id) (OrderPlanning.dismountedInfantryChoices infantryContext.units infantryDeployed)
                        == [ gunId ]
                    )
                ]

        _ ->
            [ "could not construct interrupted dismount fixture IDs" ]


diggingTerrainChecks : UnitId -> List String
diggingTerrainChecks infantryId =
    let
        infantry : Unit
        infantry =
            unit infantryId Kind.Infantry (Location.OnMap { x = 1, y = 1 })

        base : BoardFixture
        base =
            board [ infantry ]

        checkTerrain : Bool -> List Building -> Terrain.Terrain -> List String
        checkTerrain allowed buildings terrain =
            let
                context : BoardFixture
                context =
                    { base
                        | map = Map.fromFeatures { width = 7, height = 7, baseTile = Terrain.Plain, theme = Theme.GreenForest, features = [ { position = { x = 1, y = 1 }, terrain = terrain } ] }
                    }

                selected : OrderPlanning.Model
                selected =
                    OrderPlanning.selectUnit context.map context.units context.ownPlayer context.movementRules [] buildings infantryId OrderPlanning.init
                        |> fixtureValue

                applied : OrderPlanning.Model
                applied =
                    OrderPlanning.applyOrder [] context.map context.units context.ownPlayer context.movementRules [] buildings UnitOrder.DigIn selected
                        |> fixtureValue

                options : List UnitOrder.MenuOption
                options =
                    OrderPlanning.orderChoices []
                        context.map
                        context.units
                        context.movementRules
                        buildings
                        infantry
                        selected
                        |> fixtureValue
                        |> UnitOrder.enabledOptions
            in
            List.concat
                [ expect "dig in availability respects roads, buildings, and wreckage"
                    (UnitOrder.canUse context.map buildings infantry UnitOrder.DigIn == allowed)
                , expect "keyboard order navigation excludes digging on blocked tiles"
                    (List.member (UnitOrder.OrderOption UnitOrder.DigIn) options == allowed)
                , expect "applying dig in on blocked tiles leaves planning unchanged"
                    (if allowed then
                        OrderPlanning.orders applied == [ { unitId = infantryId, action = PlannedOrder.DigIn { x = 1, y = 1 } } ]

                     else
                        applied == selected
                    )
                ]

        roads : List Terrain.Terrain
        roads =
            TerrainApi.list |> List.map Terrain.fromApi |> List.filter Terrain.isRoad

        land : List Terrain.Terrain
        land =
            [ Terrain.Plain, Terrain.Hills, Terrain.Forest, Terrain.Mountains, Terrain.Beach ]

        checkBuilding : BuildingKind -> List String
        checkBuilding kind =
            let
                checkHp : Int -> List String
                checkHp current =
                    let
                        checkPosition : Coordinate -> List String
                        checkPosition position =
                            let
                                depot : Building
                                depot =
                                    { kind = kind
                                    , owner = Nothing
                                    , position = position
                                    , stock = Nothing
                                    , hp = { current = current, maximum = 1 }
                                    }
                            in
                            checkTerrain (position /= { x = 1, y = 1 }) [ depot ] Terrain.Plain
                    in
                    List.concatMap checkPosition [ { x = 1, y = 1 }, { x = 2, y = 1 } ]
            in
            List.concatMap checkHp [ 0, 1 ]
    in
    List.concatMap (checkTerrain False []) roads
        ++ List.concatMap (checkTerrain True []) land
        ++ List.concatMap checkBuilding BuildingKind.list


sabotagePlanningChecks : UnitId -> UnitId -> List String
sabotagePlanningChecks infantryId truckId =
    let
        tank : Unit
        tank =
            infantry |> Unit.setKind Kind.Tank

        infantry : Unit
        infantry =
            unit infantryId Kind.Infantry (Location.OnMap { x = 1, y = 1 })

        depot : Building
        depot =
            { kind = BuildingKind.Supply
            , owner = Nothing
            , position =
                { x = 1
                , y = 1
                }
            , stock =
                Just
                    { current = 128
                    , maximum = 1024
                    }
            , hp =
                { current = 3
                , maximum = 3
                }
            }

        context : BoardFixture
        context =
            board [ infantry ]

        selected : OrderPlanning.Model
        selected =
            OrderPlanning.selectUnit context.map context.units context.ownPlayer context.movementRules [] [ depot ] infantryId OrderPlanning.init
                |> fixtureValue

        saved : OrderPlanning.Model
        saved =
            OrderPlanning.applyOrder [] context.map context.units context.ownPlayer context.movementRules [] [ depot ] UnitOrder.Sabotage selected
                |> fixtureValue

        blocked : List Unit
        blocked =
            [ infantry |> Unit.setLocation (Location.dismounting depot.position)
            , infantry |> Unit.setLocation (Location.Aboard truckId)
            , infantry |> Unit.setKind Kind.Truck
            , infantry |> Unit.setKind Kind.FieldGun
            , infantry
                |> Unit.mapResources
                    (\resources ->
                        resources
                            |> UnitResources.setSupplies (Game.Unit.Supplies.setCurrent 0 resources.supplies)
                    )
            ]

        fortress : Building
        fortress =
            { depot | stock = Nothing }
                |> setBuildingKind BuildingKind.Fortress
                |> setBuildingHp
                    { current = 8
                    , maximum = 8
                    }

        fortressSelected : OrderPlanning.Model
        fortressSelected =
            OrderPlanning.selectUnit context.map context.units context.ownPlayer context.movementRules [] [ fortress ] infantryId OrderPlanning.init
                |> fixtureValue

        fortressSaved : OrderPlanning.Model
        fortressSaved =
            OrderPlanning.applyOrder [] context.map context.units context.ownPlayer context.movementRules [] [ fortress ] UnitOrder.Sabotage fortressSelected
                |> fixtureValue
    in
    List.concat
        [ expect "tanks can sabotage an occupied depot"
            (List.member UnitOrder.Sabotage (UnitOrder.available [ depot ] tank)
                && UnitOrder.canUse context.map [ depot ] tank UnitOrder.Sabotage
                && not (UnitOrder.canUse context.map [] tank UnitOrder.Sabotage)
            )
        , expect "sabotage requires a surviving building and an eligible unit"
            (List.member UnitOrder.Sabotage (UnitOrder.available [ depot ] infantry)
                && not (List.member UnitOrder.Sabotage (UnitOrder.available [] infantry))
                && not
                    (UnitOrder.canUse context.map
                        [ depot
                            |> setBuildingHp
                                { current = 0, maximum = 3 }
                        ]
                        infantry
                        UnitOrder.Sabotage
                    )
                && List.all (\candidate -> not (UnitOrder.canUse context.map [ depot ] candidate UnitOrder.Sabotage)) blocked
            )
        , expect "intact fortresses support the same exclusive sabotage order"
            (UnitOrder.canUse context.map [ fortress ] infantry UnitOrder.Sabotage
                && not
                    (UnitOrder.canUse context.map
                        [ { fortress
                            | hp =
                                { current = 0
                                , maximum = 8
                                }
                          }
                        ]
                        infantry
                        UnitOrder.Sabotage
                    )
                && OrderPlanning.orders fortressSaved
                == [ { unitId = infantryId
                     , action = PlannedOrder.Sabotage fortress.position
                     }
                   ]
            )
        , expect "sabotage saves a revocable stationary order and closes orders"
            (OrderPlanning.orders saved
                == [ { unitId = infantryId, action = PlannedOrder.Sabotage depot.position } ]
                && OrderPlanning.orderMenuUnit context.map context.units saved
                == Nothing
                && List.isEmpty (OrderPlanning.orders (OrderPlanning.revokeSelectedOrder context.map context.units context.ownPlayer saved |> fixtureValue))
            )
        ]


drumCapacity : Int
drumCapacity =
    1024


confirmPickup :
    List CargoChoice
    -> OrderPlanning.Model
    -> OrderPlanning.Model
confirmPickup choices =
    OrderPlanning.setPickupChoices choices
        >> OrderPlanning.confirmCargoPickup drumCapacity
        >> fixtureValue


groundPickupChecks : UnitId -> UnitId -> List String
groundPickupChecks infantryId truckId =
    let
        truck : Unit
        truck =
            unit truckId Kind.Truck (Location.OnMap { x = 3, y = 1 })

        fixture : ResourceKind -> BoardFixture
        fixture kind =
            let
                base : BoardFixture
                base =
                    board [ truck ]
            in
            { base
                | supplyCrates =
                    [ { position = { x = 3, y = 1 }
                      , stock = { kind = kind, current = 23, maximum = 256 }
                      }
                    ]
            }

        hold : BoardFixture -> UnitId -> OrderPlanning.Model
        hold context id =
            OrderPlanning.init
                |> OrderPlanning.selectUnit context.map context.units context.ownPlayer context.movementRules context.supplyCrates context.buildings id
                |> IC.andThen (OrderPlanning.applyOrder [] context.map context.units context.ownPlayer context.movementRules context.supplyCrates context.buildings UnitOrder.HoldPosition)
                |> fixtureValue

        asksFor : ResourceKind -> OrderPlanning.Model -> Bool
        asksFor kind state =
            case state of
                OrderPlanning.ChoosingCargo id (OrderPlanning.GroundOnly freight) _ ->
                    id == truckId && freight.stock.kind == kind && freight.stock.current == 23

                _ ->
                    False

        checksFor : ResourceKind -> List String
        checksFor kind =
            let
                context : BoardFixture
                context =
                    fixture kind

                pending : OrderPlanning.Model
                pending =
                    hold context truckId

                confirmed : OrderPlanning.Model
                confirmed =
                    confirmPickup [ GroundLoad ] pending

                expected : PlannedOrder.PlannedOrder
                expected =
                    { unitId = truckId
                    , action =
                        PlannedOrder.SupplyTransfer
                            { route = [ { x = 3, y = 1 } ]
                            , destination = { x = 3, y = 1 }
                            , handling = PlannedOrder.PickingUpGroundFreight kind Nothing
                            , passengers = []
                            }
                    }

                movingTruck : Unit
                movingTruck =
                    { truck | location = Location.OnMap { x = 2, y = 1 } }

                movingContext : BoardFixture
                movingContext =
                    context
                        |> setBoardUnits
                            [ movingTruck ]

                moving : OrderPlanning.Model
                moving =
                    OrderPlanning.init
                        |> OrderPlanning.selectUnit movingContext.map movingContext.units movingContext.ownPlayer movingContext.movementRules movingContext.supplyCrates movingContext.buildings truckId
                        |> IC.andThen (OrderPlanning.applyOrder [] movingContext.map movingContext.units movingContext.ownPlayer movingContext.movementRules movingContext.supplyCrates movingContext.buildings UnitOrder.Move)
                        |> IC.andThen (OrderPlanning.selectTile movingContext.map movingContext.units movingContext.ownPlayer movingContext.movementRules movingContext.supplyCrates movingContext.buildings { x = 3, y = 1 })
                        |> fixtureValue

                full : Unit
                full =
                    truck
                        |> Unit.mapResources
                            (\resources ->
                                resources
                                    |> setResourcesSupplyCargo (List.repeat 2 { kind = kind, current = 8, maximum = 256 })
                            )

                fullContext : BoardFixture
                fullContext =
                    context
                        |> setBoardUnits
                            [ full ]

                fullSkipped : OrderPlanning.Model
                fullSkipped =
                    hold fullContext truckId
                        |> OrderPlanning.skipUnloading fullContext.map fullContext.units fullContext.supplyCrates fullContext.buildings
                        |> fixtureValue
            in
            List.concat
                [ expect "holding on either kind of ground freight offers a pickup choice" (asksFor kind pending)
                , expect "saving a truck route onto ground freight offers a pickup choice" (asksFor kind moving)
                , expect "confirming ground pickup saves the resource and route" (OrderPlanning.orders confirmed == [ expected ])
                , expect "declining ground pickup preserves the route without a freight order"
                    (OrderPlanning.orders (OrderPlanning.dismissDialog pending)
                        == [ { unitId = truckId, action = PlannedOrder.Hold { x = 3, y = 1 } } ]
                    )
                , expect "full trucks skip ground pickup after declining unloading" (not (asksFor kind fullSkipped))
                , expect "ground pickup confirmation outside its stage is a no-op"
                    (OrderPlanning.confirmCargoPickup drumCapacity confirmed
                        |> fixtureValue
                        |> (==) confirmed
                    )
                ]

        nonTruck : BoardFixture
        nonTruck =
            let
                base : BoardFixture
                base =
                    fixture ResourceKind.Supply
            in
            { base | units = [ unit infantryId Kind.Infantry (Location.OnMap { x = 3, y = 1 }) ] }
    in
    checksFor ResourceKind.Supply
        ++ checksFor ResourceKind.Fuel
        ++ expect "infantry standing on ground freight do not get a truck pickup dialog"
            (not (asksFor ResourceKind.Supply (hold nonTruck infantryId)))


cargoLoadingChecks : UnitId -> UnitId -> UnitId -> List String
cargoLoadingChecks infantryId truckId passengerId =
    let
        freight : ResourceKind -> CargoStock
        freight kind =
            { kind = kind
            , current = 32
            , maximum = 64
            }

        truck : List CargoStock -> Unit
        truck cargo =
            unit truckId Kind.Truck (Location.OnMap { x = 3, y = 1 })
                |> Unit.mapResources
                    (\resources ->
                        resources
                            |> setResourcesSupplyCargo cargo
                    )

        maximumHp : BuildingKind -> Int
        maximumHp kind =
            case kind of
                BuildingKind.Supply ->
                    3

                BuildingKind.Fuel ->
                    1

                BuildingKind.Fortress ->
                    8

                BuildingKind.City ->
                    3

                BuildingKind.Factory ->
                    3

                BuildingKind.Refinery ->
                    2

        context : BuildingKind -> List Unit -> BoardFixture
        context kind units =
            let
                fixture : BoardFixture
                fixture =
                    board units

                stock : Maybe Supply.Stock
                stock =
                    if kind == BuildingKind.Fortress then
                        Nothing

                    else
                        Just
                            { current = 256
                            , maximum = 256
                            }
            in
            { fixture
                | buildings =
                    [ { kind = kind
                      , owner = Nothing
                      , position =
                            { x = 3
                            , y = 1
                            }
                      , stock = stock
                      , hp =
                            { current = maximumHp kind
                            , maximum = maximumHp kind
                            }
                      }
                    ]
            }

        hold : BoardFixture -> OrderPlanning.Model
        hold fixture =
            OrderPlanning.init
                |> OrderPlanning.selectUnit fixture.map fixture.units fixture.ownPlayer fixture.movementRules fixture.supplyCrates fixture.buildings truckId
                |> IC.andThen (OrderPlanning.applyOrder [] fixture.map fixture.units fixture.ownPlayer fixture.movementRules fixture.supplyCrates fixture.buildings UnitOrder.HoldPosition)
                |> fixtureValue

        skipsLoading : OrderPlanning.Model -> Bool
        skipsLoading model =
            case model of
                OrderPlanning.OrdinaryPlanning _ ->
                    OrderPlanning.submissionDrafts model /= Nothing

                _ ->
                    False

        fullTruckChecks : BuildingKind -> List Unit -> List String
        fullTruckChecks kind units =
            let
                fixture : BoardFixture
                fixture =
                    context kind units

                checklist : OrderPlanning.Model
                checklist =
                    hold fixture

                skipped : OrderPlanning.Model
                skipped =
                    OrderPlanning.skipUnloading fixture.map fixture.units fixture.supplyCrates fixture.buildings checklist |> fixtureValue

                confirmed : OrderPlanning.Model
                confirmed =
                    OrderPlanning.confirmPassengers fixture.map fixture.units fixture.ownPlayer fixture.movementRules fixture.supplyCrates fixture.buildings checklist
                        |> fixtureValue
            in
            expect "full trucks skip depot loading after declining unloading and retain their hold"
                (skipsLoading skipped
                    && skipsLoading confirmed
                    && OrderPlanning.orders skipped
                    == OrderPlanning.orders confirmed
                    && List.map .unitId (OrderPlanning.orders skipped)
                    == [ truckId ]
                )

        boardingUnits : List CargoStock -> List Unit
        boardingUnits cargo =
            [ truck cargo
            , unit infantryId
                Kind.Infantry
                (Location.OnMap { x = 2, y = 1 })
            ]

        boardsWith :
            BoardFixture
            -> PlannedOrder.Action
            -> OrderPlanning.Model
            -> Bool
        boardsWith fixture truckAction planning =
            let
                boarded : OrderPlanning.Model
                boarded =
                    moveToDestination fixture infantryId planning
                        |> fixtureValue

                orders : List PlannedOrder.PlannedOrder
                orders =
                    OrderPlanning.orders boarded

                truckOrder : PlannedOrder.PlannedOrder
                truckOrder =
                    { unitId = truckId
                    , action = truckAction
                    }

                boarding : List UnitId
                boarding =
                    PlannedTransport.boardingPassengers
                        fixture.units
                        truckId
                        orders
            in
            skipsLoading boarded
                && (List.length orders == 2)
                && List.member truckOrder orders
                && (boarding == [ infantryId ])

        depotBoarding : List CargoStock -> Bool
        depotBoarding cargo =
            boardsWith
                (context BuildingKind.Supply (boardingUnits cargo))
                (PlannedOrder.Hold destination)
                OrderPlanning.init

        spareFixture : BoardFixture
        spareFixture =
            context BuildingKind.Fuel [ truck [ freight ResourceKind.Supply ] ]

        spare : OrderPlanning.Model
        spare =
            OrderPlanning.skipUnloading spareFixture.map spareFixture.units spareFixture.supplyCrates spareFixture.buildings (hold spareFixture) |> fixtureValue

        fuelTruck : Unit
        fuelTruck =
            truck [ freight ResourceKind.Supply, freight ResourceKind.Fuel ]
                |> Unit.setOnMap { x = 2, y = 1 }

        destination : Coordinate
        destination =
            { x = 3, y = 1 }

        exit : Coordinate
        exit =
            { x = 3, y = 2 }

        moveToDestination :
            BoardFixture
            -> UnitId
            -> OrderPlanning.Model
            ->
                InvariantCheck
                    OrderPlanning.InvariantViolation
                    OrderPlanning.Model
        moveToDestination fixture id planning =
            planning
                |> OrderPlanning.selectUnit
                    fixture.map
                    fixture.units
                    fixture.ownPlayer
                    fixture.movementRules
                    fixture.supplyCrates
                    fixture.buildings
                    id
                |> IC.andThen
                    (OrderPlanning.applyOrder []
                        fixture.map
                        fixture.units
                        fixture.ownPlayer
                        fixture.movementRules
                        fixture.supplyCrates
                        fixture.buildings
                        UnitOrder.Move
                    )
                |> IC.andThen
                    (OrderPlanning.selectTile
                        fixture.map
                        fixture.units
                        fixture.ownPlayer
                        fixture.movementRules
                        fixture.supplyCrates
                        fixture.buildings
                        destination
                    )

        planFuelUnload : BoardFixture -> OrderPlanning.Model
        planFuelUnload fixture =
            moveToDestination fixture truckId OrderPlanning.init
                |> IC.map (OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 1) True)
                |> IC.andThen
                    (OrderPlanning.confirmPassengers
                        fixture.map
                        fixture.units
                        fixture.ownPlayer
                        fixture.movementRules
                        fixture.supplyCrates
                        fixture.buildings
                    )
                |> IC.andThen
                    (OrderPlanning.chooseUnloadSquare
                        fixture.map
                        fixture.units
                        fixture.ownPlayer
                        fixture.movementRules
                        fixture.supplyCrates
                        fixture.buildings
                        exit
                    )
                |> fixtureValue

        supplyFixture : BoardFixture
        supplyFixture =
            context BuildingKind.Supply [ fuelTruck ]

        fuelUnload : OrderPlanning.Model
        fuelUnload =
            planFuelUnload supplyFixture

        savedFuelUnload : OrderPlanning.Model
        savedFuelUnload =
            confirmPickup [ StockLoad 1 ] fuelUnload

        combinedInput : Maybe InputObject.UnitOrderInput
        combinedInput =
            OrderPlanning.submissionDrafts savedFuelUnload
                |> Maybe.andThen
                    (\drafts ->
                        OrderPlanning.submissionOrders
                            (submissionContext supplyFixture)
                            drafts.orders
                            Plan.empty
                            |> Result.toMaybe
                            |> Maybe.andThen List.head
                    )
                |> Maybe.map PlannedOrder.toInput

        fortressFixture : BoardFixture
        fortressFixture =
            context BuildingKind.Fortress [ truck [] ]

        refineryStock : Supply.Stock
        refineryStock =
            { current = 128
            , maximum = 4096
            }

        ownedBuilding :
            BuildingKind
            -> PlayerNumber.PlayerNumber
            -> Int
            -> BoardFixture
        ownedBuilding kind owner hitPoints =
            let
                stock : Maybe Supply.Stock
                stock =
                    if kind == BuildingKind.Refinery then
                        Just refineryStock

                    else
                        Nothing
            in
            board [ truck [] ]
                |> setBoardBuildings
                    [ { kind = kind
                      , owner = Just owner
                      , position = destination
                      , stock = stock
                      , hp = { current = hitPoints, maximum = maximumHp kind }
                      }
                    ]

        friendlyRefinery : OrderPlanning.Model
        friendlyRefinery =
            hold (ownedBuilding BuildingKind.Refinery PlayerNumber.Player1 1)

        refineryLoad : Maybe InputObject.UnitOrderInput
        refineryLoad =
            confirmPickup [ StockLoad 1 ] friendlyRefinery
                |> OrderPlanning.orders
                |> List.head
                |> Maybe.map PlannedOrder.toInput

        withFreight : ResourceKind -> BoardFixture -> BoardFixture
        withFreight kind =
            setBoardSupplyCrates
                [ { position = destination
                  , stock = freight kind
                  }
                ]

        withCrate : OrderPlanning.Model
        withCrate =
            ownedBuilding BuildingKind.Refinery PlayerNumber.Player1 2
                |> withFreight ResourceKind.Supply
                |> hold

        withDrum : OrderPlanning.Model
        withDrum =
            ownedBuilding BuildingKind.Factory PlayerNumber.Player1 3
                |> withFreight ResourceKind.Fuel
                |> hold

        pickup :
            PlannedOrder.SupplyHandling
            -> PlannedOrder.Action
        pickup handling =
            PlannedOrder.SupplyTransfer
                { route = [ destination ]
                , destination = destination
                , passengers = []
                , handling = handling
                }

        saves :
            PlannedOrder.SupplyHandling
            -> OrderPlanning.Model
            -> Bool
        saves handling planning =
            OrderPlanning.orders planning
                == [ { unitId = truckId
                     , action = pickup handling
                     }
                   ]

        oneLoad : PlannedOrder.BuildingLoad
        oneLoad =
            PlannedOrder.LoadingCrates 1

        partialDrum : PlannedOrder.BuildingLoad
        partialDrum =
            PlannedOrder.LoadingRefineryFuel
                { drums = 1
                , fuel = refineryStock.current
                }

        mixedStock : List CargoChoice
        mixedStock =
            [ GroundLoad, StockLoad 1 ]

        mixedPassenger : List CargoChoice
        mixedPassenger =
            [ FactoryPassenger passengerId, GroundLoad ]

        loadsBothAtDepot : BuildingKind -> Bool
        loadsBothAtDepot kind =
            context kind [ truck [] ]
                |> withFreight ResourceKind.Fuel
                |> hold
                |> confirmPickup mixedStock
                |> saves
                    (PlannedOrder.PickingUpGroundFreight
                        ResourceKind.Fuel
                        (Just oneLoad)
                    )

        factoryPassenger : PlannedOrder.BuildingLoad
        factoryPassenger =
            PlannedOrder.LoadingFactoryCargo
                { crates = 0
                , passengers = [ passengerId ]
                }

        factoryFixture : BoardFixture
        factoryFixture =
            ownedBuilding
                BuildingKind.Factory
                PlayerNumber.Player1
                3
                |> setBoardUnits (boardingUnits [])

        unloadingFixture : BoardFixture
        unloadingFixture =
            board
                (unit passengerId
                    Kind.FieldGun
                    (Location.Aboard truckId)
                    :: boardingUnits []
                )

        unload : PlannedOrder.Action
        unload =
            PlannedOrder.Unload
                { position = destination
                , unloads =
                    [ { unitId = passengerId
                      , destination = exit
                      }
                    ]
                }
    in
    List.concat
        [ fullTruckChecks BuildingKind.Supply [ truck [ freight ResourceKind.Supply, freight ResourceKind.Fuel ] ]
        , expect "empty trucks holding on fortresses never offer freight loading"
            (skipsLoading (hold fortressFixture))
        , expect "holding at a damaged friendly refinery offers fuel and saves a drum load"
            (case friendlyRefinery of
                OrderPlanning.ChoosingCargo id (OrderPlanning.AtBuilding (OrderPlanning.RefineryLoading stock) Nothing) _ ->
                    (id == truckId)
                        && (Maybe.map .loadCrates refineryLoad == Just (OptionalArgument.Present 1))
                        && (stock == refineryStock)
                        && (Maybe.map .refineryFuel refineryLoad == Just (OptionalArgument.Present refineryStock.current))

                _ ->
                    False
            )
        , expect "ground and building choices can share berths up to capacity"
            (CargoChoice.fits 2 mixedStock
                && CargoChoice.fits 2 mixedPassenger
                && not (CargoChoice.fits 1 mixedPassenger)
                && not (CargoChoice.fits 2 (StockLoad 2 :: mixedStock))
            )
        , expect "a crate on a refinery allows loading either source or both"
            (saves (PlannedOrder.Loading partialDrum)
                (confirmPickup [ StockLoad 1 ] withCrate)
                && saves (PlannedOrder.PickingUpGroundFreight ResourceKind.Supply Nothing)
                    (confirmPickup [ GroundLoad ] withCrate)
                && saves (PlannedOrder.PickingUpGroundFreight ResourceKind.Supply (Just partialDrum))
                    (confirmPickup mixedStock withCrate)
                && (OrderPlanning.orders (OrderPlanning.dismissDialog withCrate)
                        == [ { unitId = truckId, action = PlannedOrder.Hold destination } ]
                   )
            )
        , expect "both depot types allow ground freight alongside their own stock"
            (loadsBothAtDepot BuildingKind.Supply
                && loadsBothAtDepot BuildingKind.Fuel
            )
        , expect "ground drums can load with a ready passenger without adding a factory crate"
            (confirmPickup mixedPassenger withDrum
                |> saves
                    (PlannedOrder.PickingUpGroundFreight
                        ResourceKind.Fuel
                        (Just factoryPassenger)
                    )
            )
        , expect "ground freight alone sends no factory order"
            (confirmPickup [ GroundLoad ] withDrum
                |> saves (PlannedOrder.PickingUpGroundFreight ResourceKind.Fuel Nothing)
            )
        , expect "a freight exit prevents ground pickup alongside loading"
            (case planFuelUnload (withFreight ResourceKind.Supply supplyFixture) of
                OrderPlanning.ChoosingCargo _ (OrderPlanning.AtBuilding _ Nothing) _ ->
                    True

                _ ->
                    False
            )
        , expect "enemy and destroyed refineries never offer freight loading"
            (skipsLoading (hold (ownedBuilding BuildingKind.Refinery PlayerNumber.Player2 2))
                && skipsLoading (hold (ownedBuilding BuildingKind.Refinery PlayerNumber.Player1 0))
            )
        , fullTruckChecks BuildingKind.Fuel [ truck [ freight ResourceKind.Fuel ], unit infantryId Kind.Infantry (Location.Aboard truckId) ]
        , fullTruckChecks BuildingKind.Supply [ truck [], unit infantryId Kind.Infantry (Location.Aboard truckId), unit passengerId Kind.FieldGun (Location.Aboard truckId) ]
        , expect "boarding a truck on a depot saves a hold without opening cargo selection"
            (depotBoarding [])
        , expect "a passenger reserving the last berth skips depot loading and preserves both orders"
            (depotBoarding [ freight ResourceKind.Fuel ])
        , expect "boarding a truck on a factory saves a hold without opening cargo selection"
            (boardsWith factoryFixture
                (PlannedOrder.Hold destination)
                OrderPlanning.init
            )
        , expect "boarding preserves a ready factory passenger without reopening cargo selection"
            (hold factoryFixture
                |> confirmPickup [ FactoryPassenger passengerId ]
                |> boardsWith factoryFixture
                    (pickup (PlannedOrder.Loading factoryPassenger))
            )
        , expect "boarding in the spare berth preserves a stationary passenger unload"
            (OrderPlanning.init
                |> OrderPlanning.setOrders
                    [ { unitId = truckId
                      , action = unload
                      }
                    ]
                |> boardsWith unloadingFixture unload
            )
        , expect "an arriving full truck can use a fuel drum exit to load a supply crate"
            (case fuelUnload of
                OrderPlanning.ChoosingCargo id (OrderPlanning.AtBuilding (OrderPlanning.DepotLoading source) Nothing) _ ->
                    (id == truckId)
                        && (source.kind == ResourceKind.Supply)
                        && (PlannedTransport.cargoRoom supplyFixture.units fuelTruck (OrderPlanning.orders fuelUnload) == 1)

                _ ->
                    False
            )
        , expect "submission includes the truck route, depot load, and original fuel drum exit"
            (case combinedInput of
                Just input ->
                    (input.unitId == UnitId.toString truckId)
                        && (input.path == List.map InputObject.buildCoordinateInput [ { x = 2, y = 1 }, destination ])
                        && (input.loadCrates == OptionalArgument.Present 1)
                        && (input.crateUnloads
                                == OptionalArgument.Present
                                    [ InputObject.buildCrateUnloadInput
                                        { cargoIndex = 1
                                        , destination = InputObject.buildCoordinateInput exit
                                        }
                                    ]
                           )

                Nothing ->
                    False
            )
        , expect "declining depot loading keeps the truck route and fuel drum exit"
            (OrderPlanning.dismissDialog fuelUnload
                |> OrderPlanning.orders
                |> (==) (OrderPlanning.orders fuelUnload)
            )
        , expect "unloading a fuel drum at a fuel depot keeps the unload-only order"
            (context BuildingKind.Fuel [ fuelTruck ]
                |> planFuelUnload
                |> skipsLoading
            )
        , expect "a truck with one free berth still offers depot loading"
            (case spare of
                OrderPlanning.ChoosingCargo id _ _ ->
                    id == truckId

                _ ->
                    False
            )
        ]


mutualPickupChecks : UnitId -> UnitId -> UnitId -> List String
mutualPickupChecks infantryId truckId thirdId =
    let
        destination : Coordinate
        destination =
            { x = 2, y = 2 }

        truck : Unit
        truck =
            unit truckId Kind.Truck (Location.OnMap { x = 3, y = 1 })

        gunOrigin : Coordinate
        gunOrigin =
            { x = 2, y = 1 }

        gun : Unit
        gun =
            unit thirdId Kind.FieldGun (Location.OnMap gunOrigin)

        infantry : Unit
        infantry =
            unit infantryId
                Kind.Infantry
                (Location.OnMap { x = 1, y = 1 })

        context : BoardFixture
        context =
            board [ truck, infantry, gun ]

        startMove : BoardFixture -> UnitId -> OrderPlanning.Model -> OrderPlanning.Model
        startMove fixture id model =
            model
                |> OrderPlanning.selectUnit fixture.map fixture.units fixture.ownPlayer fixture.movementRules fixture.supplyCrates fixture.buildings id
                |> IC.andThen (OrderPlanning.applyOrder [] fixture.map fixture.units fixture.ownPlayer fixture.movementRules fixture.supplyCrates fixture.buildings UnitOrder.Move)
                |> fixtureValue

        saveMove : BoardFixture -> UnitId -> OrderPlanning.Model -> OrderPlanning.Model
        saveMove fixture id model =
            startMove fixture id model
                |> OrderPlanning.selectTile fixture.map fixture.units fixture.ownPlayer fixture.movementRules fixture.supplyCrates fixture.buildings destination
                |> fixtureValue

        passengerFirst : OrderPlanning.Model
        passengerFirst =
            saveMove context infantryId OrderPlanning.init

        truckSecond : OrderPlanning.Model
        truckSecond =
            saveMove context truckId passengerFirst

        rejectedPassenger : OrderPlanning.Model
        rejectedPassenger =
            saveMove context gun.id passengerFirst

        fieldGunFirst : OrderPlanning.Model
        fieldGunFirst =
            saveMove context gun.id OrderPlanning.init

        keyboardPickup : OrderPlanning.Model
        keyboardPickup =
            startMove context truckId fieldGunFirst
                |> OrderPlanning.extendPath context.map context.units context.ownPlayer context.movementRules DirectionEnum.South
                |> OrderPlanning.extendPath context.map context.units context.ownPlayer context.movementRules DirectionEnum.West
                |> OrderPlanning.confirmPath context.map context.units context.ownPlayer context.movementRules context.supplyCrates context.buildings
                |> fixtureValue

        fullContext : BoardFixture
        fullContext =
            board
                [ truck
                , infantry
                , Unit.setLocation (Location.Aboard truckId) gun
                ]
                |> (\fixture -> { fixture | units = List.map addFreight fixture.units })

        addFreight : Unit -> Unit
        addFreight candidate =
            if candidate.id == truckId then
                Unit.mapResources
                    (\resources ->
                        resources
                            |> setResourcesSupplyCargo
                                [ { kind = ResourceKind.Supply
                                  , current = 64
                                  , maximum = 64
                                  }
                                ]
                    )
                    candidate

            else
                candidate

        fullPickup : OrderPlanning.Model
        fullPickup =
            saveMove fullContext truckId (saveMove fullContext infantryId OrderPlanning.init)

        attackOrder : PlannedOrder.PlannedOrder
        attackOrder =
            { unitId = infantryId
            , action = PlannedOrder.AttackMove { move = { destination = destination, path = [ { x = 1, y = 1 }, { x = 1, y = 2 }, destination ], cost = 4 }, direction = DirectionEnum.South }
            }

        rejectedAttackPickup : OrderPlanning.Model
        rejectedAttackPickup =
            saveMove context truckId (OrderPlanning.setOrders [ attackOrder ] OrderPlanning.init)

        revokedTruck : List PlannedOrder.PlannedOrder
        revokedTruck =
            OrderDependencies.revoke context.units [ truckId ] (OrderPlanning.orders truckSecond)
                |> fixtureValue

        revokedPassenger : List PlannedOrder.PlannedOrder
        revokedPassenger =
            OrderDependencies.revoke context.units [ infantryId ] (OrderPlanning.orders truckSecond)
                |> fixtureValue

        delivery : PlannedOrder.PlannedOrder
        delivery =
            { unitId = truckId
            , action =
                PlannedOrder.SupplyTransfer
                    { route =
                        [ { x = 3, y = 1 }
                        , { x = 3, y = 2 }
                        , destination
                        ]
                    , destination = destination
                    , handling =
                        PlannedOrder.UnloadingCrates
                            [ { cargoIndex = 0
                              , destination = gunOrigin
                              }
                            ]
                            Nothing
                    , passengers = []
                    }
            }

        secondTruck : Unit
        secondTruck =
            unit thirdId
                Kind.Truck
                (Location.OnMap { x = 1, y = 2 })

        twoTrucks : BoardFixture
        twoTrucks =
            board
                [ truck
                , secondTruck
                , Unit.setOnMap destination infantry
                ]

        claimed : OrderPlanning.Model
        claimed =
            saveMove twoTrucks truckId OrderPlanning.init

        withoutHold : OrderPlanning.Model
        withoutHold =
            OrderPlanning.revokeOrders
                twoTrucks.units
                [ infantryId ]
                claimed
                |> fixtureValue

        pickupRoute : OrderPlanning.Model -> List PlannedOrder.PlannedOrder
        pickupRoute planning =
            OrderPlanning.orders planning
                |> List.filter (\order -> order.unitId == truckId)

        leavingPickup : OrderPlanning.Model
        leavingPickup =
            startMove twoTrucks infantryId withoutHold
                |> OrderPlanning.selectTile
                    twoTrucks.map
                    twoTrucks.units
                    twoTrucks.ownPlayer
                    twoTrucks.movementRules
                    []
                    []
                    { x = 3, y = 2 }
                |> fixtureValue

        competing : OrderPlanning.Model
        competing =
            startMove twoTrucks secondTruck.id claimed

        blocksSecondTruck :
            BoardFixture
            -> OrderPlanning.Model
            -> Bool
        blocksSecondTruck fixture saved =
            let
                attempted : OrderPlanning.Model
                attempted =
                    saveMove fixture secondTruck.id saved

                unchanged : Bool
                unchanged =
                    OrderPlanning.orders attempted
                        == OrderPlanning.orders saved

                unavailable : Bool
                unavailable =
                    OrderPlanning.destinationFeedback attempted
                        == DestinationUnavailable
            in
            (passengers fixture truck saved == [ infantryId ])
                && unchanged
                && unavailable

        rendezvous : BoardFixture
        rendezvous =
            board [ infantry, secondTruck, truck ]

        meeting : OrderPlanning.Model
        meeting =
            OrderPlanning.init
                |> saveMove rendezvous infantryId
                |> saveMove rendezvous truckId

        reassigned : OrderPlanning.Model
        reassigned =
            claimed
                |> OrderPlanning.revokeSelectedOrder
                    twoTrucks.map
                    twoTrucks.units
                    twoTrucks.ownPlayer
                |> fixtureValue
                |> saveMove twoTrucks secondTruck.id

        passengers :
            BoardFixture
            -> Unit
            -> OrderPlanning.Model
            -> List UnitId
        passengers fixture carrier planning =
            PlannedTransport.boardingPassengers
                fixture.units
                carrier.id
                (OrderPlanning.orders planning)
    in
    List.concat
        [ expect "passenger-first pickup preserves the passenger route and reserves its berth"
            (List.length (OrderPlanning.orders truckSecond)
                == 2
                && List.all (\order -> List.member order (OrderPlanning.orders truckSecond)) (OrderPlanning.orders passengerFirst)
                && PlannedTransport.boardingPassengers context.units truckId (OrderPlanning.orders truckSecond)
                == [ infantryId ]
            )
        , expect "keyboard confirmation lets a truck pick up a field gun at its saved destination"
            (List.length (OrderPlanning.orders keyboardPickup)
                == 2
                && List.all (\order -> List.member order (OrderPlanning.orders keyboardPickup)) (OrderPlanning.orders fieldGunFirst)
                && PlannedTransport.boardingPassengers context.units truckId (OrderPlanning.orders keyboardPickup)
                == [ gun.id ]
            )
        , expect "passengers cannot share a saved destination without a truck"
            (OrderPlanning.orders rejectedPassenger
                == OrderPlanning.orders passengerFirst
                && OrderPlanning.destinationFeedback rejectedPassenger
                == DestinationUnavailable
            )
        , expect "a full truck cannot claim an arriving passenger destination"
            (OrderPlanning.destinationFeedback fullPickup == DestinationUnavailable)
        , expect "trucks cannot board a passenger with an attack-move order"
            (OrderPlanning.orders rejectedAttackPickup
                == [ attackOrder ]
                && OrderPlanning.destinationFeedback rejectedAttackPickup
                == DestinationUnavailable
            )
        , expect "revoking the truck clears the boarding move"
            (List.isEmpty revokedTruck)
        , expect "revoking the last moving passenger preserves the truck route"
            (revokedPassenger == pickupRoute truckSecond)
        , expect "revoking a boarding passenger preserves delivery to its starting square"
            (OrderDependencies.revoke
                [ addFreight truck, gun ]
                [ gun.id ]
                (delivery :: OrderPlanning.orders fieldGunFirst)
                == IC.happy [ delivery ]
            )
        , expect "a passenger without its automatic hold still occupies a berth until it moves away"
            ((passengers twoTrucks truck withoutHold == [ infantryId ])
                && (OrderPlanning.orders withoutHold == pickupRoute claimed)
                && List.isEmpty (passengers twoTrucks truck leavingPickup)
                && (List.length (OrderPlanning.orders leavingPickup) == 2)
                && (pickupRoute leavingPickup == pickupRoute claimed)
            )
        , expect "a second truck cannot preview an already planned pickup"
            (PlannedTransport.loadingTarget
                twoTrucks.units
                secondTruck
                destination
                (OrderPlanning.orders claimed)
                == Nothing
            )
        , expect "a claimed pickup is absent from the second truck's destinations"
            (OrderPlanning.moveOptions competing
                |> List.map .destination
                |> List.member destination
                |> not
            )
        , expect "trying the same pickup leaves the first truck's orders intact"
            (blocksSecondTruck twoTrucks claimed)
        , expect "a second truck cannot join a moving passenger's pickup"
            (blocksSecondTruck rendezvous meeting)
        , expect "revoking the first pickup frees the passenger for the other truck"
            ((passengers twoTrucks secondTruck reassigned == [ infantryId ])
                && List.isEmpty (passengers twoTrucks truck reassigned)
            )
        ]


{-| The incoming truck frees the far end of a three-square lane.
The infantry can cross the ally in the middle but cannot stop there.
Fixture upkeep, readiness and shot cost five together, plus one per step.
-}
attackDestinationChecks : UnitId -> UnitId -> UnitId -> List String
attackDestinationChecks infantryId truckId allyId =
    let
        origin : Coordinate
        origin =
            { x = 0, y = 0 }

        farEnd : Coordinate
        farEnd =
            { x = 2, y = 0 }

        lane : Map
        lane =
            Map.fromFeatures
                { width = 3
                , height = 1
                , baseTile = Terrain.Plain
                , theme = Theme.GreenForest
                , features = []
                }

        check : Int -> List String
        check supplies =
            let
                infantry : Unit
                infantry =
                    unit infantryId Kind.Infantry (Location.OnMap origin)
                        |> Unit.mapResources
                            (\resources ->
                                UnitResources.setSupplies
                                    (Game.Unit.Supplies.setCurrent supplies resources.supplies)
                                    resources
                            )

                fixture : BoardFixture
                fixture =
                    board
                        [ infantry
                        , unit allyId Kind.Infantry (Location.OnMap { x = 1, y = 0 })
                        , unit truckId Kind.Truck (Location.OnMap farEnd)
                        ]
                        |> setBoardMap lane

                select : UnitId -> OrderPlanning.Model -> OrderPlanning.Model
                select id =
                    OrderPlanning.selectUnit
                        lane
                        fixture.units
                        fixture.ownPlayer
                        fixture.movementRules
                        []
                        []
                        id
                        >> fixtureValue

                pick : UnitOrder.Order -> OrderPlanning.Model -> OrderPlanning.Model
                pick order =
                    OrderPlanning.applyOrder []
                        lane
                        fixture.units
                        fixture.ownPlayer
                        fixture.movementRules
                        []
                        []
                        order
                        >> fixtureValue

                menu :
                    List Movement.Rule
                    -> OrderPlanning.Model
                    -> InvariantCheck OrderPlanning.InvariantViolation (List UnitOrder.Choice)
                menu rules =
                    OrderPlanning.orderChoices []
                        lane
                        fixture.units
                        rules
                        []
                        infantry

                free : OrderPlanning.Model
                free =
                    select infantryId OrderPlanning.init

                waiting : OrderPlanning.Model
                waiting =
                    OrderPlanning.init
                        |> select truckId
                        |> pick UnitOrder.Move
                        |> OrderPlanning.selectTile
                            lane
                            fixture.units
                            fixture.ownPlayer
                            fixture.movementRules
                            []
                            []
                            origin
                        |> IC.andThen (OrderPlanning.revokeOrders fixture.units [ infantryId ])
                        |> fixtureValue
                        |> select infantryId

                attack : OrderPlanning.Model
                attack =
                    pick UnitOrder.AttackMove waiting

                choices : List UnitOrder.Choice
                choices =
                    menu fixture.movementRules waiting |> fixtureValue

                enabled : List UnitOrder.Order
                enabled =
                    UnitOrder.enabledOrders choices
            in
            case supplies of
                5 ->
                    expect "a free origin enables attack move without a route search and opens facing"
                        ((IC.error (menu [] free) == Nothing)
                            && List.member UnitOrder.AttackMove (UnitOrder.enabledOrders (fixtureValue (menu [] free)))
                            && OrderPlanning.choosingDirection (pick UnitOrder.AttackMove free)
                        )
                        ++ expect "a blocked origin preserves missing movement rule diagnostics"
                            (IC.error (menu [] waiting)
                                == Just
                                    (OrderPlanning.MovementInvariantViolated
                                        (Movement.RuleNotFound { unitId = infantryId, kind = Kind.Infantry })
                                    )
                            )
                        ++ expect "a pickup blocks the only affordable attack, including a stale pick"
                            (List.member
                                { order = UnitOrder.AttackMove
                                , availability = UnitOrder.NoAttackDestination
                                }
                                choices
                                && (enabled == [ UnitOrder.Move, UnitOrder.HoldPosition ])
                                && (attack == waiting)
                            )

                6 ->
                    expect "an affordable but occupied first step does not enable an attack"
                        (not (List.member UnitOrder.AttackMove enabled) && (attack == waiting))

                _ ->
                    expect "one legal stop beyond an ally enables travel without an in-place attack"
                        (List.member UnitOrder.AttackMove enabled
                            && (List.map .destination (OrderPlanning.moveOptions attack) == [ farEnd ])
                            && (Maybe.map MovePlanning.canAttackInPlace (OrderPlanning.movementPlanning attack) == Just False)
                        )
    in
    List.concatMap check [ 5, 6, 7 ]


indirectPlanningChecks : UnitId -> UnitId -> List String
indirectPlanningChecks unitId carrierId =
    let
        gun : Unit
        gun =
            let
                base : Unit
                base =
                    unit unitId Kind.FieldGun (Location.OnMap { x = 1, y = 1 })

                rules : CombatRules
                rules =
                    base.combatRules
            in
            base
                |> Unit.setCombatRules { rules | indirectRange = 2 }

        passenger : Unit
        passenger =
            gun
                |> Unit.setLocation (Location.Aboard carrierId)

        context : BoardFixture
        context =
            board [ gun ]

        invalidTarget : Coordinate
        invalidTarget =
            { x = -1, y = 1 }

        validTarget : Coordinate
        validTarget =
            { x = 2, y = 1 }

        checkPlanning : Maybe IndirectFirePlanning -> InvariantCheck IndirectFirePlanning.InvariantViolation Bool
        checkPlanning maybePlanning =
            case maybePlanning of
                Just planning ->
                    let
                        previewed : IndirectFirePlanning
                        previewed =
                            IndirectFirePlanning.previewTo context.map validTarget planning
                    in
                    IC.happy
                        (IndirectFirePlanning.targetPreview planning
                            == Nothing
                            && IndirectFirePlanning.targetPreview previewed
                            == Just validTarget
                            && IndirectFirePlanning.targetPreview (IndirectFirePlanning.clearPreview previewed)
                            == Nothing
                            && IndirectFirePlanning.targetPreview (IndirectFirePlanning.previewTo context.map invalidTarget previewed)
                            == Nothing
                        )

                Nothing ->
                    IC.happy False
    in
    List.concat
        [ expect "indirect targeting requires a map position at initialization"
            (IndirectFirePlanning.start passenger
                == IC.violated (IndirectFirePlanning.OrderUnitNotOnMap unitId) Nothing
            )
        , expect "indirect order construction requires a current map position"
            (IndirectFirePlanning.order context.map passenger validTarget
                == IC.violated (IndirectFirePlanning.OrderUnitNotOnMap unitId) Nothing
            )
        , expect "indirect targeting owns legal preview selection and clearing"
            ((IndirectFirePlanning.start gun |> IC.andThen checkPlanning) == IC.happy True)
        , expect "off-map indirect targets are unavailable without a diagnostic"
            (IndirectFirePlanning.order context.map gun invalidTarget == IC.happy Nothing)
        , expect "indirect order construction retains the firing position"
            (IndirectFirePlanning.order context.map gun validTarget
                == IC.happy (Just { unitId = unitId, action = PlannedOrder.IndirectFire { position = { x = 1, y = 1 }, target = validTarget } })
            )
        ]


directionPlanningChecks : UnitId -> UnitId -> List String
directionPlanningChecks unitId carrierId =
    let
        infantry : Unit
        infantry =
            unit unitId Kind.Infantry (Location.OnMap { x = 1, y = 1 })

        passenger : Unit
        passenger =
            infantry
                |> Unit.setLocation (Location.Aboard carrierId)

        move : Movement.Option
        move =
            { destination = { x = 2, y = 1 }
            , path = [ { x = 1, y = 1 }, { x = 2, y = 1 } ]
            , cost = 2
            }

        attack : DirectionPlanning
        attack =
            DirectionPlanning.attackMove move infantry
    in
    List.concat
        [ expect "attack facing starts along the final route segment"
            (attack == DirectionPlanning.AttackMove move DirectionEnum.East)
        , expect "reverse attack facing leaves the preview unchanged"
            (DirectionPlanning.preview DirectionEnum.West attack == attack)
        , expect "reverse attack facing is unavailable without an invariant violation"
            (DirectionPlanning.attackOrder unitId move DirectionEnum.West == Nothing)
        , expect "valid attack facing constructs the completed order"
            (DirectionPlanning.attackOrder unitId move DirectionEnum.North
                == Just { unitId = unitId, action = PlannedOrder.AttackMove { move = move, direction = DirectionEnum.North } }
            )
        , expect "ambush constructs its stationary position and chosen facing"
            (DirectionPlanning.stationaryOrder DirectionPlanning.AmbushPurpose infantry DirectionEnum.South
                == IC.happy (Just { unitId = unitId, action = PlannedOrder.Ambush { position = { x = 1, y = 1 }, direction = DirectionEnum.South } })
            )
        , expect "stand ground constructs its stationary position and chosen facing"
            (DirectionPlanning.stationaryOrder DirectionPlanning.StandGroundPurpose infantry DirectionEnum.West
                == IC.happy (Just { unitId = unitId, action = PlannedOrder.StandGround { position = { x = 1, y = 1 }, direction = DirectionEnum.West } })
            )
        , expect "both stationary direction orders require a map position"
            (List.all
                (\planning ->
                    DirectionPlanning.stationaryOrder planning passenger DirectionEnum.North
                        == IC.violated (DirectionPlanning.OrderUnitNotOnMap unitId) Nothing
                )
                [ DirectionPlanning.AmbushPurpose, DirectionPlanning.StandGroundPurpose ]
            )
        ]


dependencyInvariantChecks : UnitId -> UnitId -> UnitId -> List String
dependencyInvariantChecks moverId missingId passengerId =
    let
        mover : Unit
        mover =
            unit moverId Kind.Truck (Location.OnMap { x = 1, y = 1 })

        passenger : Unit
        passenger =
            unit passengerId Kind.Infantry (Location.Aboard moverId)

        departure : PlannedOrder.PlannedOrder
        departure =
            { unitId = moverId
            , action = PlannedOrder.Move { move = { destination = { x = 2, y = 1 }, path = [ { x = 1, y = 1 }, { x = 2, y = 1 } ], cost = 2 }, unloads = [] }
            }

        missingHold : PlannedOrder.PlannedOrder
        missingHold =
            { unitId = missingId, action = PlannedOrder.Hold { x = 4, y = 4 } }

        missingDeparture : PlannedOrder.PlannedOrder
        missingDeparture =
            { departure | unitId = missingId }

        passengerHold : PlannedOrder.PlannedOrder
        passengerHold =
            { unitId = passengerId, action = PlannedOrder.Hold { x = 1, y = 1 } }

        drafts : List PlannedOrder.PlannedOrder
        drafts =
            [ departure, missingHold ]

        violation : OrderDependencies.InvariantViolation
        violation =
            OrderDependencies.OrderUnitNotFound missingId

        context : BoardFixture
        context =
            board [ mover ]

        model : OrderPlanning.Model
        model =
            OrderPlanning.OrdinaryPlanning
                { orders = drafts
                , selection = Just (Inspecting (UnitInspection moverId))
                }
    in
    List.concat
        [ expect "a missing retained order unit reports its identity and prevents partial revocation"
            (OrderDependencies.revoke [ mover ] [ moverId ] drafts
                == IC.violated violation drafts
            )
        , expect "a missing revoked order unit retains every original draft"
            (OrderDependencies.revoke [ mover ] [ missingId ] [ missingDeparture, departure ]
                == IC.violated violation [ missingDeparture, departure ]
            )
        , expect "ordinary departures without boarding partners revoke successfully"
            (OrderDependencies.revoke [ mover ] [ moverId ] [ departure ]
                == IC.happy []
            )
        , expect "an aboard passenger order does not require an authoritative map position"
            (OrderDependencies.revoke [ mover, passenger ] [ moverId ] [ departure, passengerHold ]
                == IC.happy [ passengerHold ]
            )
        , expect "revocation propagates dependency diagnostics through the planning coordinator"
            (OrderPlanning.revokeSelectedOrder context.map context.units context.ownPlayer model
                == IC.violated (OrderPlanning.OrderDependenciesInvariantViolated violation) model
            )
        ]


transportInvariantChecks : UnitId -> UnitId -> UnitId -> List String
transportInvariantChecks otherId truckId passengerId =
    let
        passenger : Unit
        passenger =
            unit passengerId Kind.Infantry (Location.Aboard truckId)

        carrier : Unit
        carrier =
            unit truckId Kind.Truck (Location.OnMap { x = 1, y = 1 })

        nestedCarrier : Unit
        nestedCarrier =
            carrier
                |> Unit.setLocation (Location.Aboard otherId)

        mover : Unit
        mover =
            Unit.setOnMap { x = 1, y = 1 } passenger

        move : Movement.Option
        move =
            { destination = { x = 2, y = 1 }
            , path = [ { x = 1, y = 1 }, { x = 2, y = 1 } ]
            , cost = 2
            }

        drafts : List PlannedOrder.PlannedOrder
        drafts =
            [ { unitId = otherId, action = PlannedOrder.Hold { x = 5, y = 5 } } ]

        missingCarrier : PlannedTransport.InvariantViolation
        missingCarrier =
            PlannedTransport.CarrierNotFound { passengerId = passengerId, carrierId = truckId }

        aboardCarrier : PlannedTransport.InvariantViolation
        aboardCarrier =
            PlannedTransport.CarrierNotOnMap { passengerId = passengerId, carrierId = truckId }

        expectedMove : PlannedOrder.PlannedOrder
        expectedMove =
            { unitId = passengerId, action = PlannedOrder.Move { move = move, unloads = [] } }
    in
    List.concat
        [ expect "an explicit missing carrier reports both passenger and carrier identities"
            (PlannedTransport.moveReceiver [] passenger move drafts
                == IC.violated missingCarrier Nothing
            )
        , expect "a missing carrier cannot save an incomplete transport move or discard unrelated orders"
            (PlannedTransport.moveOrders [] passenger move drafts
                == IC.violated missingCarrier drafts
            )
        , expect "a carrier that is itself aboard is an invariant violation, not an absent boarding partner"
            (PlannedTransport.moveReceiver [ nestedCarrier ] passenger move drafts
                == IC.violated aboardCarrier Nothing
            )
        , expect "a carrier that is not on the map leaves transport drafts unchanged"
            (PlannedTransport.moveOrders [ nestedCarrier ] passenger move drafts
                == IC.violated aboardCarrier drafts
            )
        , expect "ordinary moves without boarding partners satisfy the invariant"
            (PlannedTransport.moveReceiver [ mover ] mover move drafts
                == IC.happy Nothing
            )
        , expect "an ordinary move is still saved without a receiving hold"
            (PlannedTransport.moveOrders [ mover ] mover move drafts
                == IC.happy (expectedMove :: drafts)
            )
        , expect "an explicit carrier on the map resolves successfully"
            (PlannedTransport.moveReceiver [ carrier ] passenger move drafts
                == IC.happy (Just carrier)
            )
        ]


planningChecks : UnitId -> UnitId -> UnitId -> List String
planningChecks infantryId truckId passengerId =
    let
        infantry : Unit
        infantry =
            unit infantryId Kind.Infantry (Location.OnMap { x = 1, y = 1 })

        truck : Unit
        truck =
            unit truckId Kind.Truck (Location.OnMap { x = 3, y = 1 })

        context : BoardFixture
        context =
            board [ infantry, truck ]

        enemy : Unit
        enemy =
            truck
                |> Unit.setPlayerNumber PlayerNumber.Player2

        attackContext : BoardFixture
        attackContext =
            board [ infantry, enemy ]

        choosingAttack : OrderPlanning.Model
        choosingAttack =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        attackContext.map
                        attackContext.units
                        attackContext.ownPlayer
                        attackContext.movementRules
                        attackContext.supplyCrates
                        attackContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        attackContext.map
                        attackContext.units
                        attackContext.ownPlayer
                        attackContext.movementRules
                        attackContext.supplyCrates
                        attackContext.buildings
                        UnitOrder.AttackMove
                        >> fixtureValue
                   )

        attacking : OrderPlanning.Model
        attacking =
            choosingAttack
                |> OrderPlanning.extendPath
                    attackContext.map
                    attackContext.units
                    attackContext.ownPlayer
                    attackContext.movementRules
                    DirectionEnum.East
                |> OrderPlanning.extendPath
                    attackContext.map
                    attackContext.units
                    attackContext.ownPlayer
                    attackContext.movementRules
                    DirectionEnum.East

        confirmAttack : OrderPlanning.Model -> OrderPlanning.Model
        confirmAttack =
            OrderPlanning.confirmPath
                attackContext.map
                attackContext.units
                attackContext.ownPlayer
                attackContext.movementRules
                attackContext.supplyCrates
                attackContext.buildings
                >> fixtureValue

        attackAiming : OrderPlanning.Model
        attackAiming =
            confirmAttack attacking

        aimAtOrigin : OrderPlanning.Model
        aimAtOrigin =
            confirmAttack choosingAttack

        reselectInfantry : BoardFixture -> OrderPlanning.Model -> OrderPlanning.Model
        reselectInfantry fixture planning =
            OrderPlanning.selectUnit
                fixture.map
                fixture.units
                fixture.ownPlayer
                fixture.movementRules
                fixture.supplyCrates
                fixture.buildings
                infantryId
                planning
                |> fixtureValue

        attackAtOrigin : BoardFixture -> OrderPlanning.Model -> OrderPlanning.Model
        attackAtOrigin fixture planning =
            planning
                |> reselectInfantry fixture
                |> OrderPlanning.saveDirection
                    fixture.map
                    fixture.units
                    fixture.ownPlayer
                    DirectionEnum.East
                |> fixtureValue

        attackSaved : OrderPlanning.Model
        attackSaved =
            attackAiming
                |> OrderPlanning.previewDirection DirectionEnum.West
                |> (OrderPlanning.saveDirection
                        attackContext.map
                        attackContext.units
                        attackContext.ownPlayer
                        DirectionEnum.North
                        >> fixtureValue
                   )

        attackRevoked : OrderPlanning.Model
        attackRevoked =
            (OrderPlanning.revokeSelectedOrder
                attackContext.map
                attackContext.units
                attackContext.ownPlayer
                >> fixtureValue
            )
                attackSaved

        reopenedOrders : OrderPlanning.Model
        reopenedOrders =
            (OrderPlanning.selectUnit
                attackContext.map
                attackContext.units
                attackContext.ownPlayer
                attackContext.movementRules
                attackContext.supplyCrates
                attackContext.buildings
                infantryId
                >> fixtureValue
            )
                attackRevoked

        infantryWithSupplies : Int -> Unit
        infantryWithSupplies current =
            infantry
                |> Unit.mapResources
                    (\resources ->
                        UnitResources.setSupplies
                            (Game.Unit.Supplies.setCurrent current resources.supplies)
                            resources
                    )

        lowSupplyContext : BoardFixture
        lowSupplyContext =
            board [ infantryWithSupplies 6, enemy ]

        lowSupplyAttack : OrderPlanning.Model
        lowSupplyAttack =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        lowSupplyContext.map
                        lowSupplyContext.units
                        lowSupplyContext.ownPlayer
                        lowSupplyContext.movementRules
                        lowSupplyContext.supplyCrates
                        lowSupplyContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        lowSupplyContext.map
                        lowSupplyContext.units
                        lowSupplyContext.ownPlayer
                        lowSupplyContext.movementRules
                        lowSupplyContext.supplyCrates
                        lowSupplyContext.buildings
                        UnitOrder.AttackMove
                        >> fixtureValue
                   )
                |> OrderPlanning.extendPath
                    lowSupplyContext.map
                    lowSupplyContext.units
                    lowSupplyContext.ownPlayer
                    lowSupplyContext.movementRules
                    DirectionEnum.East
                |> OrderPlanning.extendPath
                    lowSupplyContext.map
                    lowSupplyContext.units
                    lowSupplyContext.ownPlayer
                    lowSupplyContext.movementRules
                    DirectionEnum.East

        attackLoading : OrderPlanning.Model
        attackLoading =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.AttackMove
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 3, y = 1 }
                        >> fixtureValue
                   )

        fieldGun : Unit
        fieldGun =
            infantry
                |> Unit.setKind Kind.FieldGun
                |> Unit.setCombatRules
                    { range = 3
                    , indirectRange = 9
                    , shape = AmbushShape.Cross
                    , readinessCost = 2
                    , digInCost = 16
                    , shotCost = 3
                    , indirectShotCost = 6
                    }

        canBombard : Int -> Bool
        canBombard current =
            UnitOrder.canUse context.map
                []
                (infantryWithSupplies current
                    |> Unit.setKind Kind.FieldGun
                    |> Unit.setCombatRules fieldGun.combatRules
                )
                UnitOrder.IndirectFire

        indirectContext : BoardFixture
        indirectContext =
            context
                |> setBoardUnits
                    [ fieldGun, truck ]

        aiming : OrderPlanning.Model
        aiming =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        indirectContext.map
                        indirectContext.units
                        indirectContext.ownPlayer
                        indirectContext.movementRules
                        indirectContext.supplyCrates
                        indirectContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        indirectContext.map
                        indirectContext.units
                        indirectContext.ownPlayer
                        indirectContext.movementRules
                        indirectContext.supplyCrates
                        indirectContext.buildings
                        UnitOrder.IndirectFire
                        >> fixtureValue
                   )

        bombardment : OrderPlanning.Model
        bombardment =
            aiming
                |> (OrderPlanning.selectTile indirectContext.map
                        indirectContext.units
                        indirectContext.ownPlayer
                        indirectContext.movementRules
                        indirectContext.supplyCrates
                        indirectContext.buildings
                        { x = 3
                        , y = 3
                        }
                        >> fixtureValue
                   )

        aimedOrder : Coordinate -> PlannedOrder.PlannedOrder
        aimedOrder target =
            { unitId = infantryId
            , action =
                PlannedOrder.IndirectFire
                    { position =
                        { x = 1
                        , y = 1
                        }
                    , target = target
                    }
            }

        selfBombardment : OrderPlanning.Model
        selfBombardment =
            aiming
                |> (OrderPlanning.selectUnit
                        indirectContext.map
                        indirectContext.units
                        indirectContext.ownPlayer
                        indirectContext.movementRules
                        indirectContext.supplyCrates
                        indirectContext.buildings
                        infantryId
                        >> fixtureValue
                   )

        rangeMap : Map
        rangeMap =
            Map.fromFeatures
                { width = 20
                , height = 3
                , baseTile = Terrain.Plain
                , theme = Theme.GreenForest
                , features = []
                }

        outOfRangeContext : BoardFixture
        outOfRangeContext =
            { indirectContext
                | map = rangeMap
            }

        edgeAim : OrderPlanning.Model
        edgeAim =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        outOfRangeContext.map
                        outOfRangeContext.units
                        outOfRangeContext.ownPlayer
                        outOfRangeContext.movementRules
                        outOfRangeContext.supplyCrates
                        outOfRangeContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        outOfRangeContext.map
                        outOfRangeContext.units
                        outOfRangeContext.ownPlayer
                        outOfRangeContext.movementRules
                        outOfRangeContext.supplyCrates
                        outOfRangeContext.buildings
                        UnitOrder.IndirectFire
                        >> fixtureValue
                   )

        diggingIn : OrderPlanning.Model
        diggingIn =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.DigIn
                        >> fixtureValue
                   )

        choosingStandGround : OrderPlanning.Model
        choosingStandGround =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.StandGround
                        >> fixtureValue
                   )

        standingGround : OrderPlanning.Model
        standingGround =
            choosingStandGround
                |> OrderPlanning.previewDirection DirectionEnum.West
                |> (OrderPlanning.saveDirection
                        context.map
                        context.units
                        context.ownPlayer
                        DirectionEnum.West
                        >> fixtureValue
                   )

        insufficientReadiness : Unit
        insufficientReadiness =
            infantry
                |> Unit.setResources
                    (Maybe.map
                        (\resources ->
                            resources
                                |> UnitResources.setSupplies
                                    { current = 2, maximum = 48, upkeepPerTurn = 1, roughTerrainSurcharge = 1, movementPerTile = 3 }
                        )
                        infantry.resources
                    )

        ambushing : OrderPlanning.Model
        ambushing =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Ambush
                        >> fixtureValue
                   )
                |> OrderPlanning.previewDirection DirectionEnum.East
                |> (OrderPlanning.saveDirection
                        context.map
                        context.units
                        context.ownPlayer
                        DirectionEnum.East
                        >> fixtureValue
                   )

        truckAmbush : OrderPlanning.Model
        truckAmbush =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Ambush
                        >> fixtureValue
                   )
                |> (OrderPlanning.saveDirection
                        context.map
                        context.units
                        context.ownPlayer
                        DirectionEnum.East
                        >> fixtureValue
                   )

        moving : OrderPlanning.Model
        moving =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> OrderPlanning.extendPath
                    context.map
                    context.units
                    context.ownPlayer
                    context.movementRules
                    DirectionEnum.South

        saved : OrderPlanning.Model
        saved =
            (OrderPlanning.confirmPath
                context.map
                context.units
                context.ownPlayer
                context.movementRules
                context.supplyCrates
                context.buildings
                >> fixtureValue
            )
                moving

        revocationBlocked : BoardFixture -> UnitId -> OrderPlanning.Model -> Bool
        revocationBlocked planningContext unitId state =
            not
                (OrderPlanning.canRevokeOrder
                    planningContext.map
                    planningContext.units
                    planningContext.ownPlayer
                    unitId
                    state
                )
                && ((OrderPlanning.revokeSelectedOrder
                        planningContext.map
                        planningContext.units
                        planningContext.ownPlayer
                        >> fixtureValue
                    )
                        state
                        == state
                   )

        previewRevocationBlocked : OrderPlanning.Model -> Bool
        previewRevocationBlocked state =
            state
                |> OrderPlanning.setOrders (OrderPlanning.orders saved)
                |> revocationBlocked context infantryId

        crateChoice : OrderPlanning.Model
        crateChoice =
            OrderPlanning.ChoosingCargo truckId
                (OrderPlanning.AtBuilding
                    (OrderPlanning.DepotLoading
                        { kind = ResourceKind.Supply
                        , stock = Nothing
                        }
                    )
                    Nothing
                )
                { drafts =
                    { orders = OrderPlanning.orders saved
                    , selection = Just (Inspecting (UnitInspection truckId))
                    }
                , choices = []
                }

        dismissedCrates : OrderPlanning.Model
        dismissedCrates =
            OrderPlanning.dismissDialog crateChoice

        reserved : OrderPlanning.Model
        reserved =
            saved
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 1, y = 2 }
                        >> fixtureValue
                   )

        enteringVacated : OrderPlanning.Model
        enteringVacated =
            saved
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 1, y = 1 }
                        >> fixtureValue
                   )

        revokeDeparture : OrderPlanning.Model
        revokeDeparture =
            enteringVacated
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.revokeSelectedOrder context.map context.units context.ownPlayer >> fixtureValue)

        truckDeparting : OrderPlanning.Model
        truckDeparting =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 3, y = 2 }
                        >> fixtureValue
                   )

        enteringTruckOrigin : OrderPlanning.Model
        enteringTruckOrigin =
            truckDeparting
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 3, y = 1 }
                        >> fixtureValue
                   )

        fullFreight : PlannedOrder.PlannedOrder
        fullFreight =
            { unitId = truckId
            , action =
                PlannedOrder.SupplyTransfer
                    { route =
                        [ { x = 3
                          , y = 1
                          }
                        ]
                    , destination =
                        { x = 3
                        , y = 1
                        }
                    , handling = PlannedOrder.Loading (PlannedOrder.LoadingCrates 2)
                    , passengers = []
                    }
            }

        mixedFreight : PlannedOrder.PlannedOrder
        mixedFreight =
            { fullFreight
                | action =
                    PlannedOrder.SupplyTransfer
                        { route =
                            [ { x = 3
                              , y = 1
                              }
                            ]
                        , destination =
                            { x = 3
                            , y = 1
                            }
                        , handling = PlannedOrder.Loading (PlannedOrder.LoadingCrates 1)
                        , passengers = []
                        }
            }

        boardingWithFreight : OrderPlanning.Model
        boardingWithFreight =
            OrderPlanning.init
                |> OrderPlanning.setOrders [ mixedFreight ]
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 3
                        , y = 1
                        }
                        >> fixtureValue
                   )

        tryingFullTruck : OrderPlanning.Model
        tryingFullTruck =
            OrderPlanning.init
                |> OrderPlanning.setOrders [ fullFreight ]
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 3
                        , y = 1
                        }
                        >> fixtureValue
                   )

        cacheFreight : PlannedOrder.PlannedOrder
        cacheFreight =
            { unitId = truckId
            , action =
                PlannedOrder.SupplyTransfer
                    { route =
                        [ { x = 3
                          , y = 1
                          }
                        ]
                    , destination =
                        { x = 3
                        , y = 1
                        }
                    , handling =
                        PlannedOrder.UnloadingCrates
                            [ { cargoIndex = 0
                              , destination =
                                    { x = 2
                                    , y = 1
                                    }
                              }
                            ]
                            Nothing
                    , passengers = []
                    }
            }

        tryingCrateExit : OrderPlanning.Model
        tryingCrateExit =
            OrderPlanning.init
                |> OrderPlanning.setOrders [ cacheFreight ]
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 2
                        , y = 1
                        }
                        >> fixtureValue
                   )

        chainContext : BoardFixture
        chainContext =
            board [ infantry, truck, unit passengerId Kind.Infantry (Location.OnMap { x = 2, y = 1 }) ]

        chain : OrderPlanning.Model
        chain =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        { x = 3, y = 2 }
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectUnit
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        passengerId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        { x = 3, y = 1 }
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectUnit
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        { x = 2, y = 1 }
                        >> fixtureValue
                   )

        revokedChain : OrderPlanning.Model
        revokedChain =
            chain
                |> (OrderPlanning.selectUnit
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        chainContext.movementRules
                        chainContext.supplyCrates
                        chainContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.revokeSelectedOrder
                        chainContext.map
                        chainContext.units
                        chainContext.ownPlayer
                        >> fixtureValue
                   )

        rendezvousContext : BoardFixture
        rendezvousContext =
            board [ infantry, truck, unit passengerId Kind.FieldGun (Location.OnMap { x = 2, y = 1 }) ]

        rendezvous : OrderPlanning.Model
        rendezvous =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        { x = 2, y = 2 }
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectUnit
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        { x = 2, y = 2 }
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectUnit
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        passengerId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        { x = 2, y = 2 }
                        >> fixtureValue
                   )

        keepsOtherRider : UnitId -> Bool
        keepsOtherRider id =
            let
                before : List PlannedOrder.PlannedOrder
                before =
                    OrderPlanning.orders rendezvous

                retained : List PlannedOrder.PlannedOrder
                retained =
                    List.filter (\order -> order.unitId /= id) before
            in
            (List.length retained == 2)
                && (OrderDependencies.revoke rendezvousContext.units [ id ] before
                        == IC.happy retained
                   )

        pickupRendezvous : OrderPlanning.Model
        pickupRendezvous =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        { x = 2, y = 1 }
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectUnit
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        { x = 2, y = 1 }
                        >> fixtureValue
                   )

        freightRendezvousContext : BoardFixture
        freightRendezvousContext =
            let
                addCrate : UnitResources -> UnitResources
                addCrate resources =
                    resources
                        |> setResourcesSupplyCargo
                            [ { kind = ResourceKind.Supply
                              , current = 64
                              , maximum = 64
                              }
                            ]

                withCrate : Unit -> Unit
                withCrate cargoUnit =
                    if cargoUnit.id == truckId then
                        cargoUnit
                            |> Unit.setResources (Maybe.map addCrate cargoUnit.resources)

                    else
                        cargoUnit
            in
            { rendezvousContext | units = List.map withCrate rendezvousContext.units }

        freightRendezvous : OrderPlanning.Model
        freightRendezvous =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        { x = 2, y = 2 }
                        >> fixtureValue
                   )
                |> OrderPlanning.skipUnloading
                    freightRendezvousContext.map
                    freightRendezvousContext.units
                    freightRendezvousContext.supplyCrates
                    freightRendezvousContext.buildings
                |> fixtureValue
                |> (OrderPlanning.selectUnit
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        { x = 2, y = 2 }
                        >> fixtureValue
                   )

        overfullRendezvous : OrderPlanning.Model
        overfullRendezvous =
            freightRendezvous
                |> (OrderPlanning.selectUnit
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        passengerId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        freightRendezvousContext.map
                        freightRendezvousContext.units
                        freightRendezvousContext.ownPlayer
                        freightRendezvousContext.movementRules
                        freightRendezvousContext.supplyCrates
                        freightRendezvousContext.buildings
                        { x = 2, y = 2 }
                        >> fixtureValue
                   )

        revokedRendezvous : OrderPlanning.Model
        revokedRendezvous =
            rendezvous
                |> (OrderPlanning.selectUnit
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        rendezvousContext.movementRules
                        rendezvousContext.supplyCrates
                        rendezvousContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.revokeSelectedOrder
                        rendezvousContext.map
                        rendezvousContext.units
                        rendezvousContext.ownPlayer
                        >> fixtureValue
                   )

        loading : OrderPlanning.Model
        loading =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        infantryId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        { x = 3, y = 1 }
                        >> fixtureValue
                   )

        receiving : OrderPlanning.Model
        receiving =
            (OrderPlanning.selectUnit
                context.map
                context.units
                context.ownPlayer
                context.movementRules
                context.supplyCrates
                context.buildings
                truckId
                >> fixtureValue
            )
                loading

        revoked : OrderPlanning.Model
        revoked =
            loading
                |> (OrderPlanning.revokeSelectedOrder context.map context.units context.ownPlayer >> fixtureValue)
                |> (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.revokeSelectedOrder context.map context.units context.ownPlayer >> fixtureValue)

        cargoContext : BoardFixture
        cargoContext =
            board
                [ truck
                , unit infantryId Kind.Infantry (Location.Aboard truckId)
                , unit passengerId Kind.FieldGun (Location.Aboard truckId)
                ]

        checklist : OrderPlanning.Model
        checklist =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )

        exits : OrderPlanning.Model
        exits =
            checklist
                |> OrderPlanning.toggleUnloadPassenger infantryId True
                |> OrderPlanning.toggleUnloadPassenger passengerId True
                |> (OrderPlanning.confirmPassengers
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        >> fixtureValue
                   )

        firstExit : OrderPlanning.Model
        firstExit =
            (OrderPlanning.chooseUnloadSquare
                cargoContext.map
                cargoContext.units
                cargoContext.ownPlayer
                cargoContext.movementRules
                cargoContext.supplyCrates
                cargoContext.buildings
                { x = 3, y = 2 }
                >> fixtureValue
            )
                exits

        rejectedExit : OrderPlanning.Model
        rejectedExit =
            (OrderPlanning.chooseUnloadSquare
                cargoContext.map
                cargoContext.units
                cargoContext.ownPlayer
                cargoContext.movementRules
                cargoContext.supplyCrates
                cargoContext.buildings
                { x = 3, y = 2 }
                >> fixtureValue
            )
                firstExit

        completed : OrderPlanning.Model
        completed =
            (OrderPlanning.chooseUnloadSquare
                cargoContext.map
                cargoContext.units
                cargoContext.ownPlayer
                cargoContext.movementRules
                cargoContext.supplyCrates
                cargoContext.buildings
                { x = 4, y = 1 }
                >> fixtureValue
            )
                rejectedExit

        truckMove : OrderPlanning.Model
        truckMove =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        { x = 4, y = 1 }
                        >> fixtureValue
                   )
                |> OrderPlanning.toggleUnloadPassenger infantryId True
                |> (OrderPlanning.confirmPassengers
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        >> fixtureValue
                   )
                |> (OrderPlanning.chooseUnloadSquare
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        { x = 5, y = 1 }
                        >> fixtureValue
                   )

        twoInfantryContext : BoardFixture
        twoInfantryContext =
            board
                [ truck
                , unit infantryId Kind.Infantry (Location.Aboard truckId)
                , unit passengerId Kind.Infantry (Location.Aboard truckId)
                ]

        twoInfantryReady : OrderPlanning.Model
        twoInfantryReady =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        twoInfantryContext.movementRules
                        twoInfantryContext.supplyCrates
                        twoInfantryContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        twoInfantryContext.movementRules
                        twoInfantryContext.supplyCrates
                        twoInfantryContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )
                |> OrderPlanning.toggleUnloadPassenger infantryId True
                |> OrderPlanning.toggleUnloadPassenger passengerId True
                |> (OrderPlanning.confirmPassengers
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        twoInfantryContext.movementRules
                        twoInfantryContext.supplyCrates
                        twoInfantryContext.buildings
                        >> fixtureValue
                   )
                |> (OrderPlanning.chooseUnloadSquare
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        twoInfantryContext.movementRules
                        twoInfantryContext.supplyCrates
                        twoInfantryContext.buildings
                        { x = 3, y = 2 }
                        >> fixtureValue
                   )
                |> (OrderPlanning.chooseUnloadSquare
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        twoInfantryContext.movementRules
                        twoInfantryContext.supplyCrates
                        twoInfantryContext.buildings
                        { x = 4, y = 1 }
                        >> fixtureValue
                   )

        secondInfantryOrder : OrderPlanning.Model
        secondInfantryOrder =
            twoInfantryReady
                |> OrderPlanning.selectDismountedInfantry twoInfantryContext.units infantryId
                |> fixtureValue
                |> (OrderPlanning.applyOrder []
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        twoInfantryContext.movementRules
                        twoInfantryContext.supplyCrates
                        twoInfantryContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )

        bothInfantryOrdered : OrderPlanning.Model
        bothInfantryOrdered =
            secondInfantryOrder
                |> (OrderPlanning.applyOrder []
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        twoInfantryContext.movementRules
                        twoInfantryContext.supplyCrates
                        twoInfantryContext.buildings
                        UnitOrder.StandGround
                        >> fixtureValue
                   )
                |> (OrderPlanning.saveDirection
                        twoInfantryContext.map
                        twoInfantryContext.units
                        twoInfantryContext.ownPlayer
                        DirectionEnum.East
                        >> fixtureValue
                   )

        choosingDismountAttack : OrderPlanning.Model
        choosingDismountAttack =
            completed
                |> OrderPlanning.selectDismountedInfantry cargoContext.units infantryId
                |> fixtureValue
                |> (OrderPlanning.applyOrder []
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        UnitOrder.AttackMove
                        >> fixtureValue
                   )

        dismountAttack : OrderPlanning.Model
        dismountAttack =
            choosingDismountAttack
                |> OrderPlanning.extendPath
                    cargoContext.map
                    cargoContext.units
                    cargoContext.ownPlayer
                    cargoContext.movementRules
                    DirectionEnum.South
                |> (OrderPlanning.confirmPath
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        >> fixtureValue
                   )
                |> (OrderPlanning.saveDirection
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        DirectionEnum.East
                        >> fixtureValue
                   )

        dismountHold : OrderPlanning.Model
        dismountHold =
            completed
                |> OrderPlanning.selectDismountedInfantry cargoContext.units infantryId
                |> fixtureValue
                |> (OrderPlanning.applyOrder []
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )

        revokedDismount : OrderPlanning.Model
        revokedDismount =
            dismountHold
                |> (OrderPlanning.selectUnit
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        cargoContext.movementRules
                        cargoContext.supplyCrates
                        cargoContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.revokeSelectedOrder
                        cargoContext.map
                        cargoContext.units
                        cargoContext.ownPlayer
                        >> fixtureValue
                   )

        freightTruck : Unit
        freightTruck =
            truck
                |> Unit.setResources
                    (truck.resources
                        |> Maybe.map
                            (\resources ->
                                resources
                                    |> setResourcesSupplyCargo
                                        [ { kind = ResourceKind.Supply
                                          , current = 48
                                          , maximum = 64
                                          }
                                        ]
                            )
                    )

        mixedContext : BoardFixture
        mixedContext =
            board [ freightTruck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]

        mixedChecklist : OrderPlanning.Model
        mixedChecklist =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        mixedContext.map
                        mixedContext.units
                        mixedContext.ownPlayer
                        mixedContext.movementRules
                        mixedContext.supplyCrates
                        mixedContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        mixedContext.map
                        mixedContext.units
                        mixedContext.ownPlayer
                        mixedContext.movementRules
                        mixedContext.supplyCrates
                        mixedContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )

        mixedPicker : Plan.Plan -> OrderPlanning.Model
        mixedPicker plan =
            mixedChecklist
                |> OrderPlanning.reservePlanDestinations plan
                |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) True
                |> OrderPlanning.toggleUnloadPassenger infantryId True
                |> (OrderPlanning.confirmPassengers
                        mixedContext.map
                        mixedContext.units
                        mixedContext.ownPlayer
                        mixedContext.movementRules
                        mixedContext.supplyCrates
                        mixedContext.buildings
                        >> fixtureValue
                   )

        mixedExits : OrderPlanning.Model
        mixedExits =
            mixedPicker Plan.empty

        reservedCrateExit : Bool
        reservedCrateExit =
            let
                placement : Plan.CrateDeployment
                placement =
                    { factory = { x = 2, y = 2 }
                    , destination = { x = 3, y = 2 }
                    }

                available : Plan.Plan -> Bool
                available plan =
                    mixedPicker plan
                        |> OrderPlanning.moveOptions
                        |> List.map .destination
                        |> List.member placement.destination
            in
            available Plan.empty
                && not (available (Plan.addCrateDeployment placement Plan.empty))

        crateExit : OrderPlanning.Model
        crateExit =
            (OrderPlanning.chooseUnloadSquare mixedContext.map
                mixedContext.units
                mixedContext.ownPlayer
                mixedContext.movementRules
                mixedContext.supplyCrates
                mixedContext.buildings
                { x = 3
                , y = 2
                }
                >> fixtureValue
            )
                mixedExits

        mixedComplete : OrderPlanning.Model
        mixedComplete =
            (OrderPlanning.chooseUnloadSquare mixedContext.map
                mixedContext.units
                mixedContext.ownPlayer
                mixedContext.movementRules
                mixedContext.supplyCrates
                mixedContext.buildings
                { x = 4
                , y = 1
                }
                >> fixtureValue
            )
                crateExit

        passengerFirst : OrderPlanning.Model
        passengerFirst =
            mixedChecklist
                |> OrderPlanning.toggleUnloadPassenger infantryId True
                |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) True
                |> (OrderPlanning.confirmPassengers
                        mixedContext.map
                        mixedContext.units
                        mixedContext.ownPlayer
                        mixedContext.movementRules
                        mixedContext.supplyCrates
                        mixedContext.buildings
                        >> fixtureValue
                   )
                |> (OrderPlanning.chooseUnloadSquare mixedContext.map
                        mixedContext.units
                        mixedContext.ownPlayer
                        mixedContext.movementRules
                        mixedContext.supplyCrates
                        mixedContext.buildings
                        { x = 3
                        , y = 2
                        }
                        >> fixtureValue
                   )

        crateOnlyContext : BoardFixture
        crateOnlyContext =
            board [ freightTruck ]

        crateOnlyMove : OrderPlanning.Model
        crateOnlyMove =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        crateOnlyContext.map
                        crateOnlyContext.units
                        crateOnlyContext.ownPlayer
                        crateOnlyContext.movementRules
                        crateOnlyContext.supplyCrates
                        crateOnlyContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        crateOnlyContext.map
                        crateOnlyContext.units
                        crateOnlyContext.ownPlayer
                        crateOnlyContext.movementRules
                        crateOnlyContext.supplyCrates
                        crateOnlyContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> (OrderPlanning.selectTile crateOnlyContext.map
                        crateOnlyContext.units
                        crateOnlyContext.ownPlayer
                        crateOnlyContext.movementRules
                        crateOnlyContext.supplyCrates
                        crateOnlyContext.buildings
                        { x = 4
                        , y = 1
                        }
                        >> fixtureValue
                   )

        twoCrateTruck : Unit
        twoCrateTruck =
            truck
                |> Unit.setResources
                    (truck.resources
                        |> Maybe.map
                            (\resources ->
                                resources
                                    |> setResourcesSupplyCargo
                                        [ { kind = ResourceKind.Supply
                                          , current = 48
                                          , maximum = 64
                                          }
                                        , { kind = ResourceKind.Supply
                                          , current = 16
                                          , maximum = 64
                                          }
                                        ]
                            )
                    )

        twoCrateContext : BoardFixture
        twoCrateContext =
            board [ twoCrateTruck ]

        selectedSecondCrate : OrderPlanning.Model
        selectedSecondCrate =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        twoCrateContext.map
                        twoCrateContext.units
                        twoCrateContext.ownPlayer
                        twoCrateContext.movementRules
                        twoCrateContext.supplyCrates
                        twoCrateContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        twoCrateContext.map
                        twoCrateContext.units
                        twoCrateContext.ownPlayer
                        twoCrateContext.movementRules
                        twoCrateContext.supplyCrates
                        twoCrateContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )
                |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) True
                |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 1) True
                |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) False
                |> (OrderPlanning.confirmPassengers
                        twoCrateContext.map
                        twoCrateContext.units
                        twoCrateContext.ownPlayer
                        twoCrateContext.movementRules
                        twoCrateContext.supplyCrates
                        twoCrateContext.buildings
                        >> fixtureValue
                   )
                |> (OrderPlanning.chooseUnloadSquare twoCrateContext.map
                        twoCrateContext.units
                        twoCrateContext.ownPlayer
                        twoCrateContext.movementRules
                        twoCrateContext.supplyCrates
                        twoCrateContext.buildings
                        { x = 3
                        , y = 2
                        }
                        >> fixtureValue
                   )

        blockedCrateContext : BoardFixture
        blockedCrateContext =
            mixedContext
                |> setBoardSupplyCrates
                    [ { position =
                            { x = 3
                            , y = 2
                            }
                      , stock =
                            { kind = ResourceKind.Supply
                            , current = 32
                            , maximum = 64
                            }
                      }
                    ]

        depotContext : BoardFixture
        depotContext =
            context
                |> setBoardBuildings
                    [ { kind = BuildingKind.Supply
                      , owner = Nothing
                      , position =
                            { x = 3
                            , y = 1
                            }
                      , stock =
                            Just
                                { current = 256
                                , maximum = 256
                                }
                      , hp =
                            { current = 3
                            , maximum = 3
                            }
                      }
                    , { kind = BuildingKind.Supply
                      , owner = Nothing
                      , position =
                            { x = 4
                            , y = 1
                            }
                      , stock = Nothing
                      , hp =
                            { current = 3
                            , maximum = 3
                            }
                      }
                    ]

        fuelContext : BoardFixture
        fuelContext =
            { depotContext
                | buildings =
                    List.map
                        (\depot ->
                            depot
                                |> setBuildingKind BuildingKind.Fuel
                        )
                        depotContext.buildings
            }

        fuelMove : OrderPlanning.Model
        fuelMove =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        fuelContext.map
                        fuelContext.units
                        fuelContext.ownPlayer
                        fuelContext.movementRules
                        fuelContext.supplyCrates
                        fuelContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        fuelContext.map
                        fuelContext.units
                        fuelContext.ownPlayer
                        fuelContext.movementRules
                        fuelContext.supplyCrates
                        fuelContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> OrderPlanning.extendPath
                    fuelContext.map
                    fuelContext.units
                    fuelContext.ownPlayer
                    fuelContext.movementRules
                    DirectionEnum.East
                |> (OrderPlanning.selectTile
                        fuelContext.map
                        fuelContext.units
                        fuelContext.ownPlayer
                        fuelContext.movementRules
                        fuelContext.supplyCrates
                        fuelContext.buildings
                        { x = 4, y = 1 }
                        >> fixtureValue
                   )

        depotMovePreview : OrderPlanning.Model
        depotMovePreview =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        depotContext.map
                        depotContext.units
                        depotContext.ownPlayer
                        depotContext.movementRules
                        depotContext.supplyCrates
                        depotContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        depotContext.map
                        depotContext.units
                        depotContext.ownPlayer
                        depotContext.movementRules
                        depotContext.supplyCrates
                        depotContext.buildings
                        UnitOrder.Move
                        >> fixtureValue
                   )
                |> OrderPlanning.extendPath
                    depotContext.map
                    depotContext.units
                    depotContext.ownPlayer
                    depotContext.movementRules
                    DirectionEnum.East

        depotMove : OrderPlanning.Model
        depotMove =
            (OrderPlanning.selectTile
                depotContext.map
                depotContext.units
                depotContext.ownPlayer
                depotContext.movementRules
                depotContext.supplyCrates
                depotContext.buildings
                { x = 4, y = 1 }
                >> fixtureValue
            )
                depotMovePreview

        depotKeyboardMove : OrderPlanning.Model
        depotKeyboardMove =
            (OrderPlanning.confirmPath
                depotContext.map
                depotContext.units
                depotContext.ownPlayer
                depotContext.movementRules
                depotContext.supplyCrates
                depotContext.buildings
                >> fixtureValue
            )
                depotMovePreview

        depotHold : OrderPlanning.Model
        depotHold =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        depotContext.map
                        depotContext.units
                        depotContext.ownPlayer
                        depotContext.movementRules
                        depotContext.supplyCrates
                        depotContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        depotContext.map
                        depotContext.units
                        depotContext.ownPlayer
                        depotContext.movementRules
                        depotContext.supplyCrates
                        depotContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )

        dismissedDepot : OrderPlanning.Model
        dismissedDepot =
            OrderPlanning.dismissDialog depotMove

        depotCargoContext : BoardFixture
        depotCargoContext =
            cargoContext
                |> setBoardBuildings depotContext.buildings

        depotChecklist : OrderPlanning.Model
        depotChecklist =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        depotCargoContext.map
                        depotCargoContext.units
                        depotCargoContext.ownPlayer
                        depotCargoContext.movementRules
                        depotCargoContext.supplyCrates
                        depotCargoContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        depotCargoContext.map
                        depotCargoContext.units
                        depotCargoContext.ownPlayer
                        depotCargoContext.movementRules
                        depotCargoContext.supplyCrates
                        depotCargoContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )

        depotExits : OrderPlanning.Model
        depotExits =
            depotChecklist
                |> OrderPlanning.toggleUnloadPassenger infantryId True
                |> OrderPlanning.toggleUnloadPassenger passengerId True
                |> (OrderPlanning.confirmPassengers
                        depotCargoContext.map
                        depotCargoContext.units
                        depotCargoContext.ownPlayer
                        depotCargoContext.movementRules
                        depotCargoContext.supplyCrates
                        depotCargoContext.buildings
                        >> fixtureValue
                   )

        depotFirstExit : OrderPlanning.Model
        depotFirstExit =
            (OrderPlanning.chooseUnloadSquare
                depotCargoContext.map
                depotCargoContext.units
                depotCargoContext.ownPlayer
                depotCargoContext.movementRules
                depotCargoContext.supplyCrates
                depotCargoContext.buildings
                { x = 3, y = 2 }
                >> fixtureValue
            )
                depotExits

        hasTwoFreightBerths : Unit -> Bool
        hasTwoFreightBerths cargoTruck =
            (cargoTruck.id == truckId)
                && (PlannedTransport.cargoRoom depotCargoContext.units cargoTruck (OrderPlanning.orders depotCompleted) == 2)

        depotCompleted : OrderPlanning.Model
        depotCompleted =
            (OrderPlanning.chooseUnloadSquare
                depotCargoContext.map
                depotCargoContext.units
                depotCargoContext.ownPlayer
                depotCargoContext.movementRules
                depotCargoContext.supplyCrates
                depotCargoContext.buildings
                { x = 4, y = 1 }
                >> fixtureValue
            )
                depotFirstExit

        depotMixedContext : BoardFixture
        depotMixedContext =
            mixedContext
                |> setBoardBuildings depotContext.buildings

        depotCrateUnloaded : OrderPlanning.Model
        depotCrateUnloaded =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        depotMixedContext.map
                        depotMixedContext.units
                        depotMixedContext.ownPlayer
                        depotMixedContext.movementRules
                        depotMixedContext.supplyCrates
                        depotMixedContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        depotMixedContext.map
                        depotMixedContext.units
                        depotMixedContext.ownPlayer
                        depotMixedContext.movementRules
                        depotMixedContext.supplyCrates
                        depotMixedContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )
                |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) True
                |> (OrderPlanning.confirmPassengers
                        depotMixedContext.map
                        depotMixedContext.units
                        depotMixedContext.ownPlayer
                        depotMixedContext.movementRules
                        depotMixedContext.supplyCrates
                        depotMixedContext.buildings
                        >> fixtureValue
                   )
                |> (OrderPlanning.chooseUnloadSquare
                        depotMixedContext.map
                        depotMixedContext.units
                        depotMixedContext.ownPlayer
                        depotMixedContext.movementRules
                        depotMixedContext.supplyCrates
                        depotMixedContext.buildings
                        { x = 3, y = 2 }
                        >> fixtureValue
                   )

        choosingCrates : OrderPlanning.Model -> Bool
        choosingCrates state =
            case state of
                OrderPlanning.ChoosingCargo id (OrderPlanning.AtBuilding (OrderPlanning.DepotLoading source) Nothing) _ ->
                    (id == truckId)
                        && List.member source (List.filterMap Building.loadingSource (depotContext.buildings ++ fuelContext.buildings))

                _ ->
                    False

        putTruckAtCorner : Unit -> Unit
        putTruckAtCorner current =
            if current.id == truckId then
                Unit.setOnMap { x = 3, y = 0 } current

            else
                current

        narrowContext : BoardFixture
        narrowContext =
            cargoContext
                |> setBoardMap (Map.fromFeatures { width = 4, height = 1, baseTile = cargoContext.map.baseTile, features = [], theme = cargoContext.map.theme })
                |> setBoardUnits
                    (List.map putTruckAtCorner
                        cargoContext.units
                    )

        narrowChecklist : OrderPlanning.Model
        narrowChecklist =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        narrowContext.map
                        narrowContext.units
                        narrowContext.ownPlayer
                        narrowContext.movementRules
                        narrowContext.supplyCrates
                        narrowContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        narrowContext.map
                        narrowContext.units
                        narrowContext.ownPlayer
                        narrowContext.movementRules
                        narrowContext.supplyCrates
                        narrowContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )
                |> (OrderPlanning.toggleAvailableUnloadCargo
                        narrowContext.map
                        narrowContext.units
                        narrowContext.ownPlayer
                        narrowContext.movementRules
                        narrowContext.supplyCrates
                        (UnloadCargo.Passenger infantryId)
                        True
                        >> fixtureValue
                   )

        narrowCrateContext : BoardFixture
        narrowCrateContext =
            { twoCrateContext | map = narrowContext.map, units = List.map (Unit.setOnMap { x = 3, y = 0 }) twoCrateContext.units }

        narrowCrateChecklist : OrderPlanning.Model
        narrowCrateChecklist =
            OrderPlanning.init
                |> (OrderPlanning.selectUnit
                        narrowCrateContext.map
                        narrowCrateContext.units
                        narrowCrateContext.ownPlayer
                        narrowCrateContext.movementRules
                        narrowCrateContext.supplyCrates
                        narrowCrateContext.buildings
                        truckId
                        >> fixtureValue
                   )
                |> (OrderPlanning.applyOrder []
                        narrowCrateContext.map
                        narrowCrateContext.units
                        narrowCrateContext.ownPlayer
                        narrowCrateContext.movementRules
                        narrowCrateContext.supplyCrates
                        narrowCrateContext.buildings
                        UnitOrder.HoldPosition
                        >> fixtureValue
                   )
                |> (OrderPlanning.toggleAvailableUnloadCargo
                        narrowCrateContext.map
                        narrowCrateContext.units
                        narrowCrateContext.ownPlayer
                        narrowCrateContext.movementRules
                        narrowCrateContext.supplyCrates
                        (UnloadCargo.Crate 0)
                        True
                        >> fixtureValue
                   )

        scarceCrateContext : BoardFixture
        scarceCrateContext =
            mixedContext
                |> setBoardMap (Map.fromFeatures { width = 4, height = 2, baseTile = mixedContext.map.baseTile, theme = mixedContext.map.theme, features = [] })
                |> setBoardSupplyCrates
                    [ { position =
                            { x = 3
                            , y = 0
                            }
                      , stock =
                            { kind = ResourceKind.Supply
                            , current = 64
                            , maximum = 64
                            }
                      }
                    ]

        scarceCrateExits : OrderPlanning.Model
        scarceCrateExits =
            mixedChecklist
                |> OrderPlanning.toggleUnloadPassenger infantryId True
                |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) True
                |> (OrderPlanning.confirmPassengers
                        scarceCrateContext.map
                        scarceCrateContext.units
                        scarceCrateContext.ownPlayer
                        scarceCrateContext.movementRules
                        scarceCrateContext.supplyCrates
                        scarceCrateContext.buildings
                        >> fixtureValue
                   )

        exhaustedContext : BoardFixture
        exhaustedContext =
            let
                exhaustPassenger : Unit -> Unit
                exhaustPassenger passenger =
                    if passenger.id == infantryId then
                        passenger
                            |> Unit.setResources (Maybe.map exhaustResources passenger.resources)

                    else
                        passenger

                exhaustResources : UnitResources.UnitResources -> UnitResources.UnitResources
                exhaustResources resources =
                    let
                        supplies : Game.Unit.Supplies.Supplies
                        supplies =
                            resources.supplies
                    in
                    resources
                        |> UnitResources.setSupplies
                            { supplies | current = 1 }
            in
            cargoContext
                |> setBoardUnits (List.map exhaustPassenger cargoContext.units)

        submitted : TurnLifecycle.Phase
        submitted =
            TurnLifecycle.startSubmission 1 (TurnLifecycle.beginPlanning saved)

        ordersForSubmission : Result OrderPlanning.InvariantViolation (List PlannedOrder.PlannedOrder)
        ordersForSubmission =
            OrderPlanning.submissionOrders
                (submissionContext cargoContext)
                (OrderPlanning.orders completed)
                Plan.empty

        firstUnordered : OrderPlanning.Model
        firstUnordered =
            OrderPlanning.selectNextUnorderedUnit context.map context.units context.ownPlayer OrderPlanning.init

        secondUnordered : OrderPlanning.Model
        secondUnordered =
            OrderPlanning.selectNextUnorderedUnit context.map context.units context.ownPlayer firstUnordered

        wrappedUnordered : OrderPlanning.Model
        wrappedUnordered =
            OrderPlanning.selectNextUnorderedUnit context.map context.units context.ownPlayer secondUnordered

        afterPreview : OrderPlanning.Model
        afterPreview =
            OrderPlanning.selectNextUnorderedUnit context.map context.units context.ownPlayer moving

        afterOrder : OrderPlanning.Model
        afterOrder =
            OrderPlanning.selectNextUnorderedUnit context.map context.units context.ownPlayer saved

        guideMenu : OrderPlanning.Model
        guideMenu =
            afterOrder
                |> OrderPlanning.focusOrder context.map context.units (UnitOrder.OrderOption UnitOrder.Move)

        readingGuide : OrderPlanning.Model
        readingGuide =
            OrderPlanning.openOrderGuide context.map context.units context.ownPlayer guideMenu

        guideLocked : TurnLifecycle.Phase
        guideLocked =
            TurnLifecycle.observeSubmission (Just { orders = [], factoryPlan = Plan.empty }) (TurnLifecycle.beginPlanning readingGuide)

        missingContext : BoardFixture
        missingContext =
            board [ truck ]

        missingOrder : OrderPlanning.Model
        missingOrder =
            OrderPlanning.init
                |> OrderPlanning.setOrders [ { unitId = truckId, action = PlannedOrder.Hold { x = 3, y = 1 } } ]
                |> OrderPlanning.setSelection (Just (UnitSelection { id = infantryId, interaction = Selection.openOrderMenu }))

        applyMove : OrderPlanning.Model -> InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        applyMove =
            OrderPlanning.applyOrder []
                missingContext.map
                missingContext.units
                missingContext.ownPlayer
                missingContext.movementRules
                missingContext.supplyCrates
                missingContext.buildings
                UnitOrder.Move

        missingOrderCheck : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        missingOrderCheck =
            applyMove missingOrder

        unselected : OrderPlanning.Model
        unselected =
            OrderPlanning.setSelection Nothing missingOrder

        missingNextPassenger : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        missingNextPassenger =
            OrderPlanning.chooseUnloadSquare
                (.map (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                (.units (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                (.ownPlayer (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                (.movementRules (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                (.supplyCrates (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                (.buildings (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                { x = 3, y = 2 }
                exits

        savedAttackWithMissingUnit : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        savedAttackWithMissingUnit =
            OrderPlanning.saveDirection
                missingContext.map
                missingContext.units
                missingContext.ownPlayer
                DirectionEnum.North
                attackAiming

        initialTurn : CurrentTurn.Model
        initialTurn =
            CurrentTurn.init { turn = { number = 1, submitted = False, opponentSubmitted = False, outcome = Nothing, resolution = Nothing }, playbackFrames = [], acceptedPlan = Nothing }

        brokenTurn : CurrentTurn.Model
        brokenTurn =
            initialTurn
                |> CurrentTurn.setPhase (TurnLifecycle.beginPlanning missingOrder)

        checkedTurn : InvariantCheck Error.Error CurrentTurn.Model
        checkedTurn =
            CurrentTurn.mapPlanning missingContext.units
                (OrderPlanning.applyOrder []
                    missingContext.map
                    missingContext.units
                    missingContext.ownPlayer
                    missingContext.movementRules
                    missingContext.supplyCrates
                    missingContext.buildings
                    UnitOrder.Move
                )
                brokenTurn
                |> IC.mapError Error.OrderPlanningInvariantViolated

        silentNoOp : (OrderPlanning.Model -> InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model) -> Bool
        silentNoOp transition =
            transition OrderPlanning.init == IC.happy OrderPlanning.init

        missingPassengerAvailability : InvariantCheck OrderPlanning.InvariantViolation Bool
        missingPassengerAvailability =
            OrderPlanning.canSelectUnloadCargo
                missingContext.map
                missingContext.units
                missingContext.ownPlayer
                missingContext.movementRules
                missingContext.supplyCrates
                (UnloadCargo.Passenger infantryId)
                checklist

        toggleMissingPassenger : Bool -> OrderPlanning.Model -> InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
        toggleMissingPassenger =
            OrderPlanning.toggleAvailableUnloadCargo
                missingContext.map
                missingContext.units
                missingContext.ownPlayer
                missingContext.movementRules
                missingContext.supplyCrates
                (UnloadCargo.Passenger infantryId)

        resolvedMissingPassenger : Maybe OrderPlanning.InvariantViolation -> Bool -> Bool
        resolvedMissingPassenger violation available =
            (violation == Just (OrderPlanning.PlanningUnitNotFound infantryId))
                && not available
    in
    List.concat
        [ expect "a failed order lookup reports the missing unit without changing selection or drafts"
            (missingOrderCheck == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) missingOrder)
        , expect "an order pick without an active menu reports a violation and keeps the drafts"
            (applyMove unselected == IC.violated (OrderPlanning.OrderPickedWithoutActiveMenu UnitOrder.Move) unselected)
        , expect "canceling with a missing planning unit reports it and clears the selection"
            (OrderPlanning.cancelInteraction missingContext.map missingContext.units missingOrder
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) unselected
            )
        , expect "prompting for dismount orders reports a missing planning unit and keeps the drafts"
            (OrderPlanning.promptDismountedOrders missingContext.map missingContext.units missingOrder
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) missingOrder
            )
        , expect "a checked transition does not inspect unrelated broken state"
            (CurrentTurn.mapPlanning
                missingContext.units
                (OrderPlanning.previewDirection DirectionEnum.North
                    >> IC.happy
                )
                brokenTurn
                == IC.happy brokenTurn
            )
        , expect "planning diagnostics propagate through the turn to the shared error type"
            (IC.error checkedTurn
                == Just (Error.OrderPlanningInvariantViolated (OrderPlanning.PlanningUnitNotFound infantryId))
                && (fixtureValue checkedTurn).phase
                == brokenTurn.phase
            )
        , expect "failed direction lookup keeps its existing state"
            (OrderPlanning.saveDirection
                missingContext.map
                missingContext.units
                missingContext.ownPlayer
                DirectionEnum.North
                choosingStandGround
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) choosingStandGround
            )
        , expect "missing required board positions are reported at the direction save"
            (OrderPlanning.saveDirection
                cargoContext.map
                cargoContext.units
                cargoContext.ownPlayer
                DirectionEnum.North
                choosingStandGround
                == IC.violated (OrderPlanning.DirectionInvariantViolated (DirectionPlanning.OrderUnitNotOnMap infantryId)) choosingStandGround
            )
        , expect "a missing indirect firing unit retains targeting and existing drafts"
            (OrderPlanning.selectTile missingContext.map missingContext.units missingContext.ownPlayer missingContext.movementRules missingContext.supplyCrates missingContext.buildings { x = 2, y = 1 } aiming
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) aiming
            )
        , expect "indirect firing position diagnostics propagate without changing targeting or drafts"
            (OrderPlanning.selectTile cargoContext.map cargoContext.units cargoContext.ownPlayer cargoContext.movementRules cargoContext.supplyCrates cargoContext.buildings { x = 2, y = 1 } aiming
                == IC.violated (OrderPlanning.IndirectFireInvariantViolated (IndirectFirePlanning.OrderUnitNotOnMap infantryId)) aiming
            )
        , expect "failed movement lookup retains the original tile-inspection fallback"
            (OrderPlanning.confirmPath
                missingContext.map
                missingContext.units
                missingContext.ownPlayer
                missingContext.movementRules
                missingContext.supplyCrates
                missingContext.buildings
                moving
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId)
                    (OrderPlanning.setSelection (Just (Inspecting (TileInspection { x = 1, y = 2 }))) moving)
            )
        , expect "a failure after saving an attack order does not roll the order back"
            (IC.error savedAttackWithMissingUnit
                == Just (OrderPlanning.PlanningUnitNotFound infantryId)
                && List.map .unitId (OrderPlanning.orders (fixtureValue savedAttackWithMissingUnit))
                == [ infantryId ]
                && OrderPlanning.selection (fixtureValue savedAttackWithMissingUnit)
                == OrderPlanning.selection attackAiming
            )
        , expect "missing unload passengers report the failed option lookup without canceling the checklist"
            (let
                selected : OrderPlanning.Model
                selected =
                    OrderPlanning.toggleUnloadPassenger infantryId True checklist
             in
             OrderPlanning.confirmPassengers
                missingContext.map
                missingContext.units
                missingContext.ownPlayer
                missingContext.movementRules
                missingContext.supplyCrates
                missingContext.buildings
                selected
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) selected
            )
        , expect "cargo eligibility preserves a missing passenger diagnostic and its unavailable fallback"
            (missingPassengerAvailability
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) False
            )
        , expect "resolving a check receives both the diagnostic and retained value"
            (IC.resolve resolvedMissingPassenger missingPassengerAvailability)
        , expect "toggling cargo preserves eligibility diagnostics without changing the checklist"
            (toggleMissingPassenger True checklist
                == IC.violated (OrderPlanning.PlanningUnitNotFound infantryId) checklist
            )
        , expect "broken cargo can still be unchecked without a lookup or diagnostic"
            (toggleMissingPassenger False (OrderPlanning.toggleUnloadPassenger infantryId True checklist)
                == IC.happy checklist
            )
        , expect "cargo toggle diagnostics propagate through the current turn"
            (CurrentTurn.mapPlanning missingContext.units
                (toggleMissingPassenger True)
                (initialTurn
                    |> CurrentTurn.setPhase (TurnLifecycle.beginPlanning checklist)
                )
                |> IC.error
                |> (==) (Just (OrderPlanning.PlanningUnitNotFound infantryId))
            )
        , expect "confirmation retains diagnostics encountered while checking later passenger exits"
            (let
                selected : OrderPlanning.Model
                selected =
                    checklist
                        |> OrderPlanning.toggleUnloadPassenger infantryId True
                        |> OrderPlanning.toggleUnloadPassenger passengerId True

                checked : InvariantCheck OrderPlanning.InvariantViolation OrderPlanning.Model
                checked =
                    OrderPlanning.confirmPassengers
                        (.map (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                        (.units (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                        (.ownPlayer (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                        (.movementRules (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                        (.supplyCrates (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                        (.buildings (board [ truck, unit infantryId Kind.Infantry (Location.Aboard truckId) ]))
                        selected
             in
             checked == IC.violated (OrderPlanning.PlanningUnitNotFound passengerId) selected
            )
        , expect "a missing next passenger retains the exit already saved and the next empty picker"
            (IC.error missingNextPassenger
                == Just (OrderPlanning.PlanningUnitNotFound passengerId)
                && List.concatMap PlannedOrder.unloads (OrderPlanning.orders (fixtureValue missingNextPassenger))
                == [ { unitId = infantryId, destination = { x = 3, y = 2 } } ]
                && Maybe.map .cargo (OrderPlanning.unloadPlanning (fixtureValue missingNextPassenger))
                == Just (UnloadCargo.Passenger passengerId)
                && List.isEmpty (OrderPlanning.moveOptions (fixtureValue missingNextPassenger))
            )
        , expect "checked composition continues with the fallback value while retaining its diagnostic"
            (missingOrderCheck
                |> IC.andThen
                    (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                    )
                |> fixtureValue
                |> OrderPlanning.selection
                |> (==) (Just (Inspecting (UnitInspection truckId)))
            )
        , expect "checked composition retains the first diagnostic"
            (missingOrderCheck
                |> IC.andThen
                    (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                    )
                |> IC.error
                |> (==) (Just (OrderPlanning.PlanningUnitNotFound infantryId))
            )
        , expect "no selection, stale clicks, absent previews and out-of-phase actions remain silent"
            (List.all silentNoOp
                [ OrderPlanning.confirmPath
                    context.map
                    context.units
                    context.ownPlayer
                    context.movementRules
                    context.supplyCrates
                    context.buildings
                , OrderPlanning.saveDirection context.map context.units context.ownPlayer DirectionEnum.North
                , OrderPlanning.confirmPassengers
                    context.map
                    context.units
                    context.ownPlayer
                    context.movementRules
                    context.supplyCrates
                    context.buildings
                , OrderPlanning.revokeSelectedOrder context.map context.units context.ownPlayer
                , OrderPlanning.selectUnit
                    context.map
                    context.units
                    context.ownPlayer
                    context.movementRules
                    context.supplyCrates
                    context.buildings
                    passengerId
                ]
            )
        , expect "unreachable destinations and reverse attack facing remain ordinary validation"
            (IC.error
                (OrderPlanning.selectTile
                    context.map
                    context.units
                    context.ownPlayer
                    context.movementRules
                    context.supplyCrates
                    context.buildings
                    { x = -1, y = -1 }
                    moving
                )
                == Nothing
                && OrderPlanning.saveDirection
                    attackContext.map
                    attackContext.units
                    attackContext.ownPlayer
                    DirectionEnum.West
                    attackAiming
                == IC.happy attackAiming
            )
        , expect "unavailable orders remain silent"
            (OrderPlanning.applyOrder []
                context.map
                context.units
                context.ownPlayer
                context.movementRules
                context.supplyCrates
                context.buildings
                UnitOrder.Ambush
                (fixtureValue
                    (OrderPlanning.selectUnit
                        context.map
                        context.units
                        context.ownPlayer
                        context.movementRules
                        context.supplyCrates
                        context.buildings
                        truckId
                        OrderPlanning.init
                    )
                )
                |> IC.error
                |> (==) Nothing
            )
        , expect "stale inspections remain silent"
            (let
                stale : OrderPlanning.Model
                stale =
                    OrderPlanning.setSelection (Just (Inspecting (UnitInspection passengerId))) OrderPlanning.init
             in
             OrderPlanning.restoreOrderMenu context.map context.units context.ownPlayer stale == IC.happy stale
            )
        , expect "order guide preserves orders and returns to the focused order menu"
            (OrderPlanning.orderGuideOpen readingGuide
                && OrderPlanning.orders readingGuide
                == OrderPlanning.orders guideMenu
                && OrderPlanning.focusedOrder readingGuide
                == Just (UnitOrder.OrderOption UnitOrder.Move)
                && OrderPlanning.dismissDialog readingGuide
                == guideMenu
            )
        , expect "the guide keeps the truck menu visible without accepting orders"
            (let
                visible : Maybe Unit
                visible =
                    OrderPlanning.visibleOrderMenuUnit
                        context.map
                        context.units
                        readingGuide
             in
             (Maybe.map .id visible == Just truckId)
                && (OrderPlanning.orderMenuUnit context.map context.units readingGuide == Nothing)
            )
        , expect "order guide only opens from an ordinary order menu"
            (OrderPlanning.openOrderGuide context.map context.units context.ownPlayer OrderPlanning.init
                == OrderPlanning.init
                && OrderPlanning.openOrderGuide context.map context.units context.ownPlayer moving
                == moving
                && OrderPlanning.openOrderGuide context.map context.units context.ownPlayer crateChoice
                == crateChoice
                && OrderPlanning.openOrderGuide
                    context.map
                    context.units
                    context.ownPlayer
                    (OrderPlanning.showSubmissionWarning guideMenu)
                == OrderPlanning.showSubmissionWarning guideMenu
            )
        , expect "order guide blocks order edits, unit cycling and submission"
            ((OrderPlanning.applyOrder []
                context.map
                context.units
                context.ownPlayer
                context.movementRules
                context.supplyCrates
                context.buildings
                UnitOrder.HoldPosition
                >> fixtureValue
             )
                readingGuide
                == readingGuide
                && OrderPlanning.focusOrder context.map context.units UnitOrder.CancelOption readingGuide
                == readingGuide
                && OrderPlanning.selectNextUnorderedUnit context.map context.units context.ownPlayer readingGuide
                == readingGuide
                && OrderPlanning.submissionDrafts readingGuide
                == Nothing
                && OrderPlanning.showSubmissionWarning readingGuide
                == readingGuide
                && TurnLifecycle.startSubmission 1 (TurnLifecycle.beginPlanning readingGuide)
                == TurnLifecycle.beginPlanning readingGuide
            )
        , expect "locking planning discards the guide interaction and keeps only inspection"
            (TurnLifecycle.planning guideLocked
                == Nothing
                && TurnLifecycle.selection guideLocked
                == Just (Inspecting (UnitInspection truckId))
                && not (OrderPlanning.orderGuideOpen (OrderPlanning.setSelection Nothing readingGuide))
            )
        , expect "passenger and crate share the only crate-compatible exit"
            (let
                complete : OrderPlanning.Model
                complete =
                    scarceCrateExits
                        |> (OrderPlanning.chooseUnloadSquare
                                scarceCrateContext.map
                                scarceCrateContext.units
                                scarceCrateContext.ownPlayer
                                scarceCrateContext.movementRules
                                scarceCrateContext.supplyCrates
                                scarceCrateContext.buildings
                                { x = 2, y = 1 }
                                >> fixtureValue
                           )
                        |> (OrderPlanning.chooseUnloadSquare
                                scarceCrateContext.map
                                scarceCrateContext.units
                                scarceCrateContext.ownPlayer
                                scarceCrateContext.movementRules
                                scarceCrateContext.supplyCrates
                                scarceCrateContext.buildings
                                { x = 2, y = 1 }
                                >> fixtureValue
                           )
             in
             OrderPlanning.unloadPlanning complete
                == Nothing
                && List.length (List.concatMap PlannedOrder.crateUnloads (OrderPlanning.orders complete))
                == 1
            )
        , expect "passengers without walking supplies cannot be selected"
            (not
                (fixtureValue
                    (OrderPlanning.canSelectUnloadCargo
                        exhaustedContext.map
                        exhaustedContext.units
                        exhaustedContext.ownPlayer
                        exhaustedContext.movementRules
                        exhaustedContext.supplyCrates
                        (UnloadCargo.Passenger infantryId)
                        checklist
                    )
                )
            )
        , expect "invalid full selections stay in the checklist on confirmation"
            (let
                invalidSelection : OrderPlanning.Model
                invalidSelection =
                    narrowChecklist |> OrderPlanning.toggleUnloadPassenger passengerId True
             in
             (OrderPlanning.confirmPassengers
                narrowContext.map
                narrowContext.units
                narrowContext.ownPlayer
                narrowContext.movementRules
                narrowContext.supplyCrates
                narrowContext.buildings
                >> fixtureValue
             )
                invalidSelection
                == invalidSelection
            )
        , expect "one passenger exit disables the second passenger and rejects its toggle"
            (not
                (fixtureValue
                    (OrderPlanning.canSelectUnloadCargo
                        narrowContext.map
                        narrowContext.units
                        narrowContext.ownPlayer
                        narrowContext.movementRules
                        narrowContext.supplyCrates
                        (UnloadCargo.Passenger passengerId)
                        narrowChecklist
                    )
                )
                && fixtureValue
                    (OrderPlanning.toggleAvailableUnloadCargo
                        narrowContext.map
                        narrowContext.units
                        narrowContext.ownPlayer
                        narrowContext.movementRules
                        narrowContext.supplyCrates
                        (UnloadCargo.Passenger passengerId)
                        True
                        narrowChecklist
                    )
                == narrowChecklist
                && fixtureValue
                    (OrderPlanning.canSelectUnloadCargo
                        narrowContext.map
                        narrowContext.units
                        narrowContext.ownPlayer
                        narrowContext.movementRules
                        narrowContext.supplyCrates
                        (UnloadCargo.Passenger infantryId)
                        narrowChecklist
                    )
            )
        , expect "one crate exit disables the second crate"
            (not
                (fixtureValue
                    (OrderPlanning.canSelectUnloadCargo
                        narrowCrateContext.map
                        narrowCrateContext.units
                        narrowCrateContext.ownPlayer
                        narrowCrateContext.movementRules
                        narrowCrateContext.supplyCrates
                        (UnloadCargo.Crate 1)
                        narrowCrateChecklist
                    )
                )
            )
        , expect "unchecking cargo frees the only exit for the other passenger"
            (fixtureValue
                (OrderPlanning.canSelectUnloadCargo narrowContext.map
                    narrowContext.units
                    narrowContext.ownPlayer
                    narrowContext.movementRules
                    narrowContext.supplyCrates
                    (UnloadCargo.Passenger passengerId)
                    (fixtureValue
                        (OrderPlanning.toggleAvailableUnloadCargo
                            narrowContext.map
                            narrowContext.units
                            narrowContext.ownPlayer
                            narrowContext.movementRules
                            narrowContext.supplyCrates
                            (UnloadCargo.Passenger infantryId)
                            False
                            narrowChecklist
                        )
                    )
                )
            )
        , expect "mixed cargo shares the only adjacent square"
            (let
                contextWithFreight : BoardFixture
                contextWithFreight =
                    { narrowContext | units = Unit.setOnMap { x = 3, y = 0 } freightTruck :: List.filter (\u -> u.id == infantryId) narrowContext.units }

                selectionWithFreight : OrderPlanning.Model
                selectionWithFreight =
                    OrderPlanning.init
                        |> (OrderPlanning.selectUnit
                                contextWithFreight.map
                                contextWithFreight.units
                                contextWithFreight.ownPlayer
                                contextWithFreight.movementRules
                                contextWithFreight.supplyCrates
                                contextWithFreight.buildings
                                truckId
                                >> fixtureValue
                           )
                        |> (OrderPlanning.applyOrder []
                                contextWithFreight.map
                                contextWithFreight.units
                                contextWithFreight.ownPlayer
                                contextWithFreight.movementRules
                                contextWithFreight.supplyCrates
                                contextWithFreight.buildings
                                UnitOrder.HoldPosition
                                >> fixtureValue
                           )
                        |> (OrderPlanning.toggleAvailableUnloadCargo
                                contextWithFreight.map
                                contextWithFreight.units
                                contextWithFreight.ownPlayer
                                contextWithFreight.movementRules
                                contextWithFreight.supplyCrates
                                (UnloadCargo.Passenger infantryId)
                                True
                                >> fixtureValue
                           )
                        |> (OrderPlanning.toggleAvailableUnloadCargo
                                contextWithFreight.map
                                contextWithFreight.units
                                contextWithFreight.ownPlayer
                                contextWithFreight.movementRules
                                contextWithFreight.supplyCrates
                                (UnloadCargo.Crate 0)
                                True
                                >> fixtureValue
                           )
                        |> (OrderPlanning.confirmPassengers
                                contextWithFreight.map
                                contextWithFreight.units
                                contextWithFreight.ownPlayer
                                contextWithFreight.movementRules
                                contextWithFreight.supplyCrates
                                contextWithFreight.buildings
                                >> fixtureValue
                           )
                        |> (OrderPlanning.chooseUnloadSquare
                                contextWithFreight.map
                                contextWithFreight.units
                                contextWithFreight.ownPlayer
                                contextWithFreight.movementRules
                                contextWithFreight.supplyCrates
                                contextWithFreight.buildings
                                { x = 2, y = 0 }
                                >> fixtureValue
                           )
                        |> (OrderPlanning.chooseUnloadSquare
                                contextWithFreight.map
                                contextWithFreight.units
                                contextWithFreight.ownPlayer
                                contextWithFreight.movementRules
                                contextWithFreight.supplyCrates
                                contextWithFreight.buildings
                                { x = 2, y = 0 }
                                >> fixtureValue
                           )
             in
             List.length (List.concatMap PlannedOrder.unloads (OrderPlanning.orders selectionWithFreight))
                == 1
                && List.length (List.concatMap PlannedOrder.crateUnloads (OrderPlanning.orders selectionWithFreight))
                == 1
            )
        , expect "fuel depot destinations offer fuel drum loading"
            (choosingCrates fuelMove && List.length (OrderPlanning.orders fuelMove) == 1)
        , expect "saving an empty truck move on a depot opens loading through mouse and keyboard"
            (choosingCrates depotMove && depotKeyboardMove == depotMove)
        , expect "holding an empty truck on a depot opens loading"
            (choosingCrates depotHold)
        , expect "hovering, selecting, and dismissing preserve drafts without reopening loading"
            (not (choosingCrates depotMovePreview)
                && not
                    (choosingCrates
                        (OrderPlanning.previewTile
                            depotContext.map
                            depotContext.units
                            depotContext.ownPlayer
                            depotContext.movementRules
                            { x = 4, y = 1 }
                            dismissedDepot
                        )
                    )
                && not
                    (choosingCrates
                        ((OrderPlanning.selectUnit
                            depotContext.map
                            depotContext.units
                            depotContext.ownPlayer
                            depotContext.movementRules
                            depotContext.supplyCrates
                            depotContext.buildings
                            truckId
                            >> fixtureValue
                         )
                            dismissedDepot
                        )
                    )
                && OrderPlanning.orders dismissedDepot
                == OrderPlanning.orders depotMove
            )
        , expect "loaded trucks offer unloading before depot loading"
            (OrderPlanning.unloadChoice depotChecklist /= Nothing)
        , expect "full passenger trucks skip depot loading when unloading is declined"
            (not
                (choosingCrates
                    ((OrderPlanning.confirmPassengers
                        depotCargoContext.map
                        depotCargoContext.units
                        depotCargoContext.ownPlayer
                        depotCargoContext.movementRules
                        depotCargoContext.supplyCrates
                        depotCargoContext.buildings
                        >> fixtureValue
                     )
                        depotChecklist
                    )
                )
                && not
                    (choosingCrates
                        (OrderPlanning.skipUnloading
                            depotCargoContext.map
                            depotCargoContext.units
                            depotCargoContext.supplyCrates
                            depotCargoContext.buildings
                            depotChecklist
                            |> fixtureValue
                        )
                    )
            )
        , expect "canceling stationary unloading discards the hold without offering depot loading"
            (OrderPlanning.orders (OrderPlanning.dismissDialog depotChecklist)
                == []
                && not (choosingCrates (OrderPlanning.dismissDialog depotChecklist))
                && OrderPlanning.unloadChoice (OrderPlanning.dismissDialog depotChecklist)
                == Nothing
            )
        , expect "canceling a truck move's unload checklist preserves unrelated orders"
            (let
                unrelatedOrder : PlannedOrder.PlannedOrder
                unrelatedOrder =
                    { unitId = passengerId
                    , action = PlannedOrder.Hold { x = 0, y = 0 }
                    }

                moveContext : BoardFixture
                moveContext =
                    mixedContext
                        |> setBoardUnits (unit passengerId Kind.Infantry (Location.OnMap { x = 0, y = 0 }) :: mixedContext.units)

                movingChecklist : OrderPlanning.Model
                movingChecklist =
                    OrderPlanning.init
                        |> OrderPlanning.setOrders [ unrelatedOrder ]
                        |> (OrderPlanning.selectUnit
                                moveContext.map
                                moveContext.units
                                moveContext.ownPlayer
                                moveContext.movementRules
                                moveContext.supplyCrates
                                moveContext.buildings
                                truckId
                                >> fixtureValue
                           )
                        |> (OrderPlanning.applyOrder []
                                moveContext.map
                                moveContext.units
                                moveContext.ownPlayer
                                moveContext.movementRules
                                moveContext.supplyCrates
                                moveContext.buildings
                                UnitOrder.Move
                                >> fixtureValue
                           )
                        |> (OrderPlanning.selectTile
                                moveContext.map
                                moveContext.units
                                moveContext.ownPlayer
                                moveContext.movementRules
                                moveContext.supplyCrates
                                moveContext.buildings
                                { x = 4, y = 1 }
                                >> fixtureValue
                           )
                        |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) True

                canceled : OrderPlanning.Model
                canceled =
                    OrderPlanning.dismissDialog movingChecklist
             in
             OrderPlanning.unloadChoice movingChecklist
                /= Nothing
                && OrderPlanning.orders canceled
                == [ unrelatedOrder ]
                && OrderPlanning.selection canceled
                == Just (Inspecting (UnitInspection truckId))
                && OrderPlanning.submissionDrafts canceled
                /= Nothing
            )
        , expect "leaving unload square selection discards the truck plan and partial exits"
            (List.isEmpty (OrderPlanning.orders (OrderPlanning.setSelection Nothing depotFirstExit))
                && OrderPlanning.unloadPlanning (OrderPlanning.setSelection Nothing depotFirstExit)
                == Nothing
                && List.isEmpty (OrderPlanning.orders (OrderPlanning.setSelection Nothing exits))
            )
        , expect "passenger exits free freight berths while preserving the unload plan"
            (choosingCrates depotCompleted
                && List.any hasTwoFreightBerths depotCargoContext.units
                && List.concatMap PlannedOrder.unloads (OrderPlanning.orders depotCompleted)
                == List.concatMap PlannedOrder.unloads (OrderPlanning.orders completed)
                && choosingCrates
                    (OrderPlanning.skipUnloading
                        depotCargoContext.map
                        depotCargoContext.units
                        depotCargoContext.supplyCrates
                        depotCargoContext.buildings
                        depotFirstExit
                        |> fixtureValue
                    )
                && List.concatMap PlannedOrder.unloads
                    (OrderPlanning.orders
                        (OrderPlanning.skipUnloading
                            depotCargoContext.map
                            depotCargoContext.units
                            depotCargoContext.supplyCrates
                            depotCargoContext.buildings
                            depotFirstExit
                            |> fixtureValue
                        )
                    )
                == [ { unitId = infantryId, destination = { x = 3, y = 2 } } ]
            )
        , expect "crate unloading on a depot completes without offering incompatible loading"
            (not (choosingCrates depotCrateUnloaded)
                && List.concatMap PlannedOrder.crateUnloads (OrderPlanning.orders depotCrateUnloaded)
                == [ { cargoIndex = 0, destination = { x = 3, y = 2 } } ]
            )
        , expect "crate loading dialog preserves drafts and blocks submission until dismissed"
            (OrderPlanning.selectNextUnorderedUnit context.map context.units context.ownPlayer crateChoice
                == crateChoice
                && OrderPlanning.orders crateChoice
                == OrderPlanning.orders saved
                && OrderPlanning.submissionDrafts crateChoice
                == Nothing
                && OrderPlanning.orders dismissedCrates
                == OrderPlanning.orders saved
                && OrderPlanning.submissionDrafts dismissedCrates
                /= Nothing
            )
        , expect "Enter on the initial attack route and selecting the same infantry both choose a facing"
            (OrderPlanning.choosingDirection aimAtOrigin
                && (reselectInfantry attackContext choosingAttack == aimAtOrigin)
                && (OrderPlanning.orders (attackAtOrigin attackContext attacking)
                        == [ attackInPlace infantryId { x = 1, y = 1 } ]
                   )
            )
        , expect "attack move traces and saves an occupied enemy destination without creating loading holds"
            (List.map PlannedOrder.path (OrderPlanning.orders attackSaved) == [ [ { x = 1, y = 1 }, { x = 2, y = 1 }, { x = 3, y = 1 } ] ] && List.all PlannedOrder.isAttackMove (OrderPlanning.orders attackSaved) && OrderPlanning.pathPreview attackSaved == Nothing)
        , expect "attack route awaits direction and blocks submission before saving"
            (OrderPlanning.choosingDirection attackAiming
                && List.isEmpty (OrderPlanning.orders attackAiming)
                && OrderPlanning.submissionDrafts attackAiming
                == Nothing
            )
        , expect "attack move cannot preview or save a facing back along its final segment"
            (OrderPlanning.previewDirection DirectionEnum.West attackAiming
                == attackAiming
                && (OrderPlanning.saveDirection
                        attackContext.map
                        attackContext.units
                        attackContext.ownPlayer
                        DirectionEnum.West
                        >> fixtureValue
                   )
                    attackAiming
                == attackAiming
            )
        , expect "attack facing restriction follows the last segment of a turning route"
            (Direction.reversesPath [ { x = 1, y = 1 }, { x = 2, y = 1 }, { x = 2, y = 2 } ] DirectionEnum.North
                && not (Direction.reversesPath [ { x = 1, y = 1 }, { x = 2, y = 1 }, { x = 2, y = 2 } ] DirectionEnum.West)
            )
        , expect "attack move previews reserve readiness and firing supplies"
            (OrderPlanning.pathPreview lowSupplyAttack |> Maybe.map (\option -> option.path == [ { x = 1, y = 1 }, { x = 2, y = 1 } ]) |> Maybe.withDefault False)
        , expect "an attack in place needs upkeep, readiness and one shot without a movement charge"
            (let
                canAttack : Int -> Bool
                canAttack remaining =
                    UnitOrder.canUse context.map
                        []
                        (infantryWithSupplies remaining)
                        UnitOrder.AttackMove
             in
             canAttack 5 && not (canAttack 4)
            )
        , expect "attack move cannot board an allied truck"
            (List.isEmpty (OrderPlanning.orders attackLoading) && OrderPlanning.destinationFeedback attackLoading == DestinationUnavailable)
        , expect "saved orders can be revoked from inspection or an order menu"
            (OrderPlanning.canRevokeOrder context.map context.units context.ownPlayer infantryId saved
                && OrderPlanning.canRevokeOrder
                    context.map
                    context.units
                    context.ownPlayer
                    infantryId
                    ((OrderPlanning.restoreOrderMenu
                        context.map
                        context.units
                        context.ownPlayer
                        >> fixtureValue
                     )
                        saved
                    )
                && not (OrderPlanning.canRevokeOrder context.map context.units context.ownPlayer truckId saved)
                && revocationBlocked context infantryId attackRevoked
            )
        , expect "unfinished action selection blocks both revoke controls and revoke events"
            (List.all previewRevocationBlocked
                [ moving
                , attacking
                , attackAiming
                , aiming
                , choosingStandGround
                , (OrderPlanning.applyOrder []
                    context.map
                    context.units
                    context.ownPlayer
                    context.movementRules
                    context.supplyCrates
                    context.buildings
                    UnitOrder.Ambush
                    >> fixtureValue
                  )
                    reopenedOrders
                ]
            )
        , expect "dialogs and unfinished unloading cannot be revoked through a stale event"
            (revocationBlocked context infantryId (OrderPlanning.showSubmissionWarning saved)
                && revocationBlocked context truckId crateChoice
                && revocationBlocked cargoContext truckId checklist
                && revocationBlocked cargoContext infantryId exits
            )
        , expect "enemy units and aboard passengers cannot revoke saved orders"
            (revocationBlocked { context | ownPlayer = PlayerNumber.Player2 } infantryId saved
                && revocationBlocked cargoContext infantryId saved
            )
        , expect "revoking retains inspection without orders or movement previews"
            (List.isEmpty (OrderPlanning.orders attackRevoked)
                && OrderPlanning.selection attackRevoked
                == Just (Inspecting (UnitInspection infantryId))
                && OrderPlanning.orderMenuUnit attackContext.map attackContext.units attackRevoked
                == Nothing
                && OrderPlanning.pathPreview attackRevoked
                == Nothing
            )
        , expect "cancel order clears selection, previews, and menus while preserving saved orders"
            (let
                cancelsSelection : BoardFixture -> OrderPlanning.Model -> Bool
                cancelsSelection boardFixture planning =
                    let
                        canceled : OrderPlanning.Model
                        canceled =
                            OrderPlanning.cancelInteraction boardFixture.map boardFixture.units planning
                                |> fixtureValue
                    in
                    (OrderPlanning.selection canceled == Nothing)
                        && (OrderPlanning.pathPreview canceled == Nothing)
                        && (OrderPlanning.orderMenuUnit boardFixture.map boardFixture.units canceled == Nothing)
                        && (OrderPlanning.orders canceled == OrderPlanning.orders planning)
             in
             List.all (cancelsSelection context) [ moving, aiming, choosingStandGround, saved ]
                && List.all (cancelsSelection attackContext) [ attacking, attackAiming, attackSaved ]
            )
        , expect "clicking the revoked unit reopens orders and clicking again deselects"
            (OrderPlanning.orderMenuUnit attackContext.map attackContext.units reopenedOrders
                == Just infantry
                && OrderPlanning.selection
                    ((OrderPlanning.selectUnit
                        attackContext.map
                        attackContext.units
                        attackContext.ownPlayer
                        attackContext.movementRules
                        attackContext.supplyCrates
                        attackContext.buildings
                        infantryId
                        >> fixtureValue
                     )
                        reopenedOrders
                    )
                == Nothing
            )
        , expect "clicking a selected unit with a saved order still deselects without revoking"
            (OrderPlanning.selection
                ((OrderPlanning.selectUnit
                    attackContext.map
                    attackContext.units
                    attackContext.ownPlayer
                    attackContext.movementRules
                    attackContext.supplyCrates
                    attackContext.buildings
                    infantryId
                    >> fixtureValue
                 )
                    attackSaved
                )
                == Nothing
                && OrderPlanning.orders
                    ((OrderPlanning.selectUnit
                        attackContext.map
                        attackContext.units
                        attackContext.ownPlayer
                        attackContext.movementRules
                        attackContext.supplyCrates
                        attackContext.buildings
                        infantryId
                        >> fixtureValue
                     )
                        attackSaved
                    )
                == OrderPlanning.orders attackSaved
            )
        , expect "indirect fire chooses tiles without movement or occupancy restrictions"
            (OrderPlanning.choosingIndirectFire aiming
                && List.member { x = 3, y = 3 }
                    (OrderPlanning.indirectTargets
                        indirectContext.map
                        aiming
                    )
                && OrderPlanning.orders bombardment
                == [ aimedOrder { x = 3, y = 3 } ]
                && List.map PlannedOrder.path (OrderPlanning.orders bombardment)
                == [ [ { x = 1, y = 1 } ] ]
                && List.isEmpty
                    (OrderPlanning.orders
                        ((OrderPlanning.revokeSelectedOrder
                            indirectContext.map
                            indirectContext.units
                            indirectContext.ownPlayer
                            >> fixtureValue
                         )
                            bombardment
                        )
                    )
            )
        , expect "target previews are legal, transient, and do not save orders"
            (OrderPlanning.indirectTargetPreview aiming
                == Nothing
                && OrderPlanning.indirectTargetPreview
                    (OrderPlanning.previewTile
                        indirectContext.map
                        indirectContext.units
                        indirectContext.ownPlayer
                        indirectContext.movementRules
                        { x = 3, y = 3 }
                        aiming
                    )
                == Just { x = 3, y = 3 }
                && List.isEmpty
                    (OrderPlanning.orders
                        (OrderPlanning.previewTile
                            indirectContext.map
                            indirectContext.units
                            indirectContext.ownPlayer
                            indirectContext.movementRules
                            { x = 3, y = 3 }
                            aiming
                        )
                    )
                && OrderPlanning.indirectTargetPreview
                    (OrderPlanning.clearTargetPreview
                        (OrderPlanning.previewTile
                            indirectContext.map
                            indirectContext.units
                            indirectContext.ownPlayer
                            indirectContext.movementRules
                            { x = 3, y = 3 }
                            aiming
                        )
                    )
                == Nothing
                && OrderPlanning.indirectTargetPreview
                    (OrderPlanning.previewTile
                        outOfRangeContext.map
                        outOfRangeContext.units
                        outOfRangeContext.ownPlayer
                        outOfRangeContext.movementRules
                        { x = 11, y = 1 }
                        (OrderPlanning.previewTile
                            outOfRangeContext.map
                            outOfRangeContext.units
                            outOfRangeContext.ownPlayer
                            outOfRangeContext.movementRules
                            { x = 10, y = 1 }
                            edgeAim
                        )
                    )
                == Nothing
                && OrderPlanning.indirectTargetPreview bombardment
                == Nothing
            )
        , expect "indirect fire on occupied tiles retains the firing gun"
            (OrderPlanning.orders
                ((OrderPlanning.selectUnit
                    indirectContext.map
                    indirectContext.units
                    indirectContext.ownPlayer
                    indirectContext.movementRules
                    indirectContext.supplyCrates
                    indirectContext.buildings
                    truckId
                    >> fixtureValue
                 )
                    aiming
                )
                == [ aimedOrder { x = 3, y = 1 } ]
            )
        , expect "indirect fire accepts the firing gun's own tile"
            (OrderPlanning.orders selfBombardment == [ aimedOrder { x = 1, y = 1 } ])
        , expect "indirect fire rejects out-of-range tiles without leaving targeting"
            ((OrderPlanning.selectTile
                outOfRangeContext.map
                outOfRangeContext.units
                outOfRangeContext.ownPlayer
                outOfRangeContext.movementRules
                outOfRangeContext.supplyCrates
                outOfRangeContext.buildings
                { x = 11, y = 1 }
                >> fixtureValue
             )
                edgeAim
                == edgeAim
            )
        , expect "indirect fire includes the circular range boundary"
            (List.member { x = 10, y = 1 }
                (OrderPlanning.indirectTargets
                    outOfRangeContext.map
                    edgeAim
                )
                && not
                    (List.member { x = 10, y = 2 }
                        (OrderPlanning.indirectTargets
                            outOfRangeContext.map
                            edgeAim
                        )
                    )
            )
        , expect "indirect fire reserves upkeep, readiness and the indirect shot cost"
            (not (canBombard 8) && canBombard 9)
        , expect "indirect fire excludes other kinds, passengers, and insufficient supplies"
            (not (UnitOrder.canUse context.map [] infantry UnitOrder.IndirectFire)
                && not (UnitOrder.canUse context.map [] truck UnitOrder.IndirectFire)
                && not
                    (UnitOrder.canUse context.map
                        []
                        (fieldGun
                            |> Unit.setLocation (Location.Aboard truckId)
                        )
                        UnitOrder.IndirectFire
                    )
                && not
                    (UnitOrder.canUse context.map
                        []
                        (insufficientReadiness
                            |> Unit.setKind Kind.FieldGun
                        )
                        UnitOrder.IndirectFire
                    )
            )
        , expect "stand ground chooses direction before saving and can be revoked"
            (OrderPlanning.choosingDirection choosingStandGround
                && List.isEmpty (OrderPlanning.orders choosingStandGround)
                && OrderPlanning.orders standingGround
                == [ { unitId = infantryId, action = PlannedOrder.StandGround { position = { x = 1, y = 1 }, direction = DirectionEnum.West } } ]
                && List.isEmpty
                    (OrderPlanning.orders
                        ((OrderPlanning.revokeSelectedOrder
                            context.map
                            context.units
                            context.ownPlayer
                            >> fixtureValue
                         )
                            standingGround
                        )
                    )
            )
        , expect "dig in saves a stationary order and can be revoked"
            (OrderPlanning.orders diggingIn
                == [ { unitId = infantryId, action = PlannedOrder.DigIn { x = 1, y = 1 } } ]
                && List.isEmpty (OrderPlanning.orders (OrderPlanning.revokeSelectedOrder context.map context.units context.ownPlayer diggingIn |> fixtureValue))
            )
        , expect "dig in excludes entrenched infantry, dismounts, field guns, trucks and insufficient supplies"
            (not
                (UnitOrder.canUse context.map
                    []
                    (infantry
                        |> Unit.setEntrenchment Entrenchment.Entrenched
                    )
                    UnitOrder.DigIn
                )
                && not
                    (UnitOrder.canUse context.map
                        []
                        (infantry
                            |> Unit.setLocation (Location.dismounting { x = 1, y = 1 })
                        )
                        UnitOrder.DigIn
                    )
                && not (UnitOrder.canUse context.map [] insufficientReadiness UnitOrder.DigIn)
                && not (UnitOrder.canUse context.map [] fieldGun UnitOrder.DigIn)
                && not (UnitOrder.canUse context.map [] truck UnitOrder.DigIn)
                && not (List.member UnitOrder.DigIn (UnitOrder.available [] fieldGun))
            )
        , expect "stand ground requires readiness supplies and excludes trucks and passengers"
            (not (UnitOrder.canUse context.map [] insufficientReadiness UnitOrder.StandGround)
                && not (List.member UnitOrder.StandGround (UnitOrder.available [] truck))
                && not
                    (List.member UnitOrder.StandGround
                        (UnitOrder.available []
                            (infantry
                                |> Unit.setLocation (Location.Aboard truckId)
                            )
                        )
                    )
            )
        , expect "ambush direction preview saves a stationary ambush instead of rotation"
            (OrderPlanning.orders ambushing == [ { unitId = infantryId, action = PlannedOrder.Ambush { position = { x = 1, y = 1 }, direction = DirectionEnum.East } } ])
        , expect "ambush can be revoked and trucks cannot ambush"
            (List.isEmpty
                (OrderPlanning.orders
                    ((OrderPlanning.revokeSelectedOrder
                        context.map
                        context.units
                        context.ownPlayer
                        >> fixtureValue
                     )
                        ambushing
                    )
                )
                && List.isEmpty (OrderPlanning.orders truckAmbush)
            )
        , expect "unordered selection cycles through eligible units and wraps"
            (OrderPlanning.orderMenuUnit
                context.map
                context.units
                firstUnordered
                == Just infantry
                && OrderPlanning.orderMenuUnit
                    context.map
                    context.units
                    secondUnordered
                == Just truck
                && OrderPlanning.orderMenuUnit
                    context.map
                    context.units
                    wrappedUnordered
                == Just infantry
            )
        , expect "unordered selection leaves a preview without saving a move"
            (OrderPlanning.orderMenuUnit
                context.map
                context.units
                afterPreview
                == Just truck
                && List.isEmpty (OrderPlanning.orders afterPreview)
            )
        , expect "unordered selection skips saved orders and keeps the last eligible unit selected"
            (OrderPlanning.orderMenuUnit
                context.map
                context.units
                afterOrder
                == Just truck
                && OrderPlanning.orders afterOrder
                == OrderPlanning.orders saved
                && OrderPlanning.selectNextUnorderedUnit
                    context.map
                    context.units
                    context.ownPlayer
                    afterOrder
                == afterOrder
            )
        , expect "unordered selection does nothing when all on-board units have orders"
            (OrderPlanning.selectNextUnorderedUnit
                cargoContext.map
                cargoContext.units
                cargoContext.ownPlayer
                completed
                == completed
            )
        , expect "unordered selection cannot leave a submission or unload dialog"
            (OrderPlanning.selectNextUnorderedUnit
                context.map
                context.units
                context.ownPlayer
                (OrderPlanning.showSubmissionWarning firstUnordered)
                == OrderPlanning.showSubmissionWarning firstUnordered
                && OrderPlanning.selectNextUnorderedUnit
                    cargoContext.map
                    cargoContext.units
                    cargoContext.ownPlayer
                    checklist
                == checklist
            )
        , expect "path confirmation saves the traced route and closes editing"
            (List.map PlannedOrder.path (OrderPlanning.orders saved) == [ [ { x = 1, y = 1 }, { x = 1, y = 2 } ] ] && OrderPlanning.pathPreview saved == Nothing)
        , expect "a truck can pick up infantry at its saved destination without replacing its route"
            (List.length (OrderPlanning.orders reserved)
                == 2
                && List.all (\order -> List.member order (OrderPlanning.orders reserved)) (OrderPlanning.orders saved)
                && List.all (\order -> PlannedOrder.destination order == { x = 1, y = 2 }) (OrderPlanning.orders reserved)
            )
        , expect "a truck can move onto a departing infantry square without changing its order"
            (List.length (OrderPlanning.orders enteringVacated) == 2 && List.all PlannedOrder.isMoving (OrderPlanning.orders enteringVacated))
        , expect "revoking a departure also revokes the move depending on its freed square"
            (List.isEmpty (OrderPlanning.orders revokeDeparture))
        , expect "departure revocation clears a whole dependent chain"
            (List.length (OrderPlanning.orders chain) == 3 && List.isEmpty (OrderPlanning.orders revokedChain))
        , expect "moving onto a departing truck keeps both moves and creates no loading target"
            (List.length (OrderPlanning.orders enteringTruckOrigin)
                == 2
                && List.all PlannedOrder.isMoving (OrderPlanning.orders enteringTruckOrigin)
                && PlannedTransport.loadingTarget
                    context.units
                    infantry
                    { x = 3, y = 1 }
                    (OrderPlanning.orders enteringTruckOrigin)
                == Nothing
            )
        , expect "two arriving passengers preserve the moving truck route"
            (List.length (OrderPlanning.orders rendezvous) == 3 && List.all PlannedOrder.isMoving (OrderPlanning.orders rendezvous) && List.all (\plan -> PlannedOrder.destination plan == { x = 2, y = 2 }) (OrderPlanning.orders rendezvous))
        , expect "a moving truck can pick up a waiting unit and an arriving passenger together"
            (List.length (OrderPlanning.orders pickupRendezvous) == 3 && List.length (List.filter PlannedOrder.isMoving (OrderPlanning.orders pickupRendezvous)) == 2)
        , expect "freight capacity reserves arriving passengers at the moving truck destination"
            (List.length
                (PlannedTransport.boardingPassengers
                    rendezvousContext.units
                    truckId
                    (OrderPlanning.orders rendezvous)
                )
                == 2
            )
        , expect "freight capacity reserves waiting pickups as well as arriving passengers"
            (List.length
                (PlannedTransport.boardingPassengers
                    rendezvousContext.units
                    truckId
                    (OrderPlanning.orders pickupRendezvous)
                )
                == 2
            )
        , expect "a carried crate leaves only one berth at a moving truck destination"
            (List.length (OrderPlanning.orders freightRendezvous) == 2 && OrderPlanning.orders overfullRendezvous == OrderPlanning.orders freightRendezvous && OrderPlanning.destinationFeedback overfullRendezvous == DestinationUnavailable)
        , expect "revoking either on-map rider keeps the truck and the other rider"
            (keepsOtherRider infantryId && keepsOtherRider passengerId)
        , expect "revoking the moving truck clears both dependent boarding orders"
            (List.isEmpty (OrderPlanning.orders revokedRendezvous))
        , expect "loading saves the mover and a holding receiver"
            (List.length (OrderPlanning.orders loading)
                == 2
                && PlannedTransport.receivingLoad
                    context.units
                    truck
                    (OrderPlanning.orders loading)
            )
        , expect "a receiving truck is inspection only"
            (OrderPlanning.orderMenuUnit
                context.map
                context.units
                receiving
                == Nothing
                && OrderPlanning.selection receiving
                == Just (Inspecting (UnitInspection truckId))
            )
        , expect "revoking loading and receiver holds keeps the truck inspected without orders"
            (List.isEmpty (OrderPlanning.orders revoked)
                && OrderPlanning.orderMenuUnit context.map context.units revoked
                == Nothing
                && OrderPlanning.selection revoked
                == Just (Inspecting (UnitInspection truckId))
            )
        , expect "holding a loaded truck opens its stationary unload checklist"
            (OrderPlanning.unloadChoice checklist /= Nothing)
        , expect "each unload exit reserves its square for the next passenger"
            (OrderPlanning.orders firstExit == OrderPlanning.orders rejectedExit && OrderPlanning.destinationFeedback rejectedExit == DestinationUnavailable)
        , expect "stationary unloading completes with both passengers and releases the workflow"
            (List.concatMap PlannedOrder.unloads (OrderPlanning.orders completed) == [ { unitId = infantryId, destination = { x = 3, y = 2 } }, { unitId = passengerId, destination = { x = 4, y = 1 } } ] && OrderPlanning.unloadPlanning completed == Nothing)
        , expect "moving truck exits use the planned truck destination"
            (List.concatMap PlannedOrder.unloads (OrderPlanning.orders truckMove) == [ { unitId = infantryId, destination = { x = 5, y = 1 } } ])
        , expect "dismounted infantry needs an order while other cargo receives holds for submission"
            (List.map .id
                (OrderPlanning.missingOrders
                    cargoContext.map
                    cargoContext.units
                    cargoContext.ownPlayer
                    (OrderPlanning.orders completed)
                )
                == [ infantryId ]
                && Result.map List.length ordersForSubmission
                == Ok 3
            )
        , expect "saving the first infantry order opens orders for the second dismount"
            (OrderPlanning.orderMenuUnit
                twoInfantryContext.map
                twoInfantryContext.units
                secondInfantryOrder
                |> Maybe.map .id
                |> (==) (Just passengerId)
            )
        , expect "both dismounted infantry can save independent orders"
            (List.isEmpty
                (OrderPlanning.missingOrders
                    twoInfantryContext.map
                    twoInfantryContext.units
                    twoInfantryContext.ownPlayer
                    (OrderPlanning.orders bothInfantryOrdered)
                )
                && OrderPlanning.orderMenuUnit twoInfantryContext.map twoInfantryContext.units bothInfantryOrdered
                == Nothing
                && List.length (OrderPlanning.orders bothInfantryOrdered)
                == 3
            )
        , expect "completing exits lists infantry in the picker and skips field guns"
            (List.map (.unit >> .id) (OrderPlanning.dismountedInfantryChoices cargoContext.units completed)
                == [ infantryId ]
            )
        , expect "dismounted attack tracing begins at the exit and saves normally"
            (OrderPlanning.orders dismountAttack
                |> List.any (\order -> order.unitId == infantryId && PlannedOrder.isAttackMove order && List.head (PlannedOrder.path order) == Just { x = 3, y = 2 })
            )
        , expect "selecting the dismounted infantry again saves a stationary attack at its exit"
            (attackAtOrigin cargoContext choosingDismountAttack
                |> OrderPlanning.orders
                |> List.member (attackInPlace infantryId { x = 3, y = 2 })
            )
        , expect "dismounted hold uses the exit and clears the missing order"
            (List.isEmpty
                (OrderPlanning.missingOrders
                    cargoContext.map
                    cargoContext.units
                    cargoContext.ownPlayer
                    (OrderPlanning.orders dismountHold)
                )
                && List.any (\order -> order.unitId == infantryId && PlannedOrder.path order == [ { x = 3, y = 2 } ]) (OrderPlanning.orders dismountHold)
            )
        , expect "revoking transport also revokes its dismounted infantry order"
            (not (List.any (\order -> order.unitId == infantryId) (OrderPlanning.orders revokedDismount)))
        , expect "explicit crate loading reserves the truck berths against later boarding drafts"
            (List.map .unitId (OrderPlanning.orders tryingFullTruck) == [ truckId ])
        , expect "boarding into a spare berth preserves an explicit crate-loading order"
            (List.member mixedFreight (OrderPlanning.orders boardingWithFreight) && List.length (OrderPlanning.orders boardingWithFreight) == 2)
        , expect "units can move onto planned crate exits"
            (List.length (OrderPlanning.orders tryingCrateExit) == 2)
        , expect "mixed cargo can unload a crate then a passenger in one stationary order"
            (List.concatMap PlannedOrder.crateUnloads (OrderPlanning.orders mixedComplete)
                == [ { cargoIndex = 0
                     , destination =
                        { x = 3
                        , y = 2
                        }
                     }
                   ]
                && List.concatMap PlannedOrder.unloads (OrderPlanning.orders mixedComplete)
                == [ { unitId = infantryId
                     , destination =
                        { x = 4
                        , y = 1
                        }
                     }
                   ]
                && OrderPlanning.unloadPlanning mixedComplete
                == Nothing
            )
        , expect "crate and passenger exits can share squares in either selection order"
            (List.member
                { x = 3
                , y = 2
                }
                (List.map .destination (OrderPlanning.moveOptions crateExit))
                && List.member
                    { x = 3
                    , y = 2
                    }
                    (List.map .destination (OrderPlanning.moveOptions passengerFirst))
            )
        , expect "trucks carrying only crates open the unload checklist after moving"
            (OrderPlanning.unloadChoice crateOnlyMove /= Nothing)
        , expect "a planned factory crate reserves its square against truck freight"
            reservedCrateExit
        , expect "existing ground crates block crate exits"
            (not
                (List.member
                    { x = 3
                    , y = 2
                    }
                    (List.map .destination
                        (OrderPlanning.moveOptions
                            ((OrderPlanning.confirmPassengers
                                blockedCrateContext.map
                                blockedCrateContext.units
                                blockedCrateContext.ownPlayer
                                blockedCrateContext.movementRules
                                blockedCrateContext.supplyCrates
                                blockedCrateContext.buildings
                                >> fixtureValue
                             )
                                (mixedChecklist
                                    |> OrderPlanning.toggleUnloadCargo (UnloadCargo.Crate 0) True
                                )
                            )
                        )
                    )
                )
            )
        , expect "unchecking one crate preserves the selected original cargo slot"
            (List.concatMap PlannedOrder.crateUnloads (OrderPlanning.orders selectedSecondCrate)
                == [ { cargoIndex = 1
                     , destination =
                        { x = 3
                        , y = 2
                        }
                     }
                   ]
                && OrderPlanning.unloadPlanning selectedSecondCrate
                == Nothing
            )
        , expect "declining mixed unloading preserves an ordinary hold"
            (List.map .action
                (OrderPlanning.orders
                    ((OrderPlanning.confirmPassengers
                        mixedContext.map
                        mixedContext.units
                        mixedContext.ownPlayer
                        mixedContext.movementRules
                        mixedContext.supplyCrates
                        mixedContext.buildings
                        >> fixtureValue
                     )
                        mixedChecklist
                    )
                )
                == [ PlannedOrder.Hold
                        { x = 3
                        , y = 1
                        }
                   ]
            )
        , expect "lifecycle gating prevents editing submitted drafts"
            (TurnLifecycle.mapPlanning
                (OrderPlanning.selectTile
                    context.map
                    context.units
                    context.ownPlayer
                    context.movementRules
                    context.supplyCrates
                    context.buildings
                    { x = 2, y = 2 }
                    >> fixtureValue
                )
                submitted
                == submitted
            )
        ]


{-| Test setup only. Each planning operation receives the individual fixture
fields it uses.
-}
type alias BoardFixture =
    { map : Map
    , units : List Unit
    , ownPlayer : PlayerNumber.PlayerNumber
    , movementRules : List Movement.Rule
    , supplyCrates : List Supply.GroundCrate
    , buildings : List Building
    }


board : List Unit -> BoardFixture
board units =
    { map = Map.fromFeatures { width = 7, height = 7, baseTile = Terrain.Plain, theme = Theme.GreenForest, features = [] }
    , units = units
    , movementRules = List.map movementRule [ Kind.Infantry, Kind.Truck, Kind.FieldGun ]
    , buildings = []
    , supplyCrates = []
    , ownPlayer = PlayerNumber.Player1
    }


fixtureMove :
    UnitId
    -> Coordinate
    -> Coordinate
    -> PlannedOrder.PlannedOrder
fixtureMove id origin destination =
    { unitId = id
    , action =
        PlannedOrder.Move
            { move =
                { destination = destination
                , path = [ origin, destination ]
                , cost = 2
                }
            , unloads = []
            }
    }


fixtureReinforcement :
    List QueuedUnit
    -> Plan.Deployment
    -> Maybe Factory.Reinforcement
fixtureReinforcement queue =
    let
        preview : QueuedUnit -> Maybe Unit
        preview queued =
            Just (unit queued.id queued.kind (Location.OnMap queued.factory))
    in
    Factory.reinforcement queue preview


submissionContext : BoardFixture -> OrderPlanning.SubmissionContext
submissionContext fixture =
    { map = fixture.map
    , units = fixture.units
    , ownPlayer = fixture.ownPlayer
    , movementRules = fixture.movementRules
    , reinforcement = fixtureReinforcement []
    }


movementRule : UnitKind -> Movement.Rule
movementRule kind =
    { kind = kind, budget = 12, terrainCosts = [ { terrain = Terrain.Plain, cost = 2 } ], roadFuelPerTile = 5, roadFuelPerCargoSlot = 0 }


unit : UnitId -> UnitKind -> Location -> Unit
unit id kind location =
    let
        vehicle : Bool
        vehicle =
            kind == Kind.Truck

        direction : Maybe DirectionEnum.Direction
        direction =
            if vehicle then
                Nothing

            else
                Just DirectionEnum.North

        fuel : Maybe Fuel.Fuel
        fuel =
            if vehicle then
                Just { current = 64, maximum = 64, movementPerTile = 1, movementPerCargoSlot = 0 }

            else
                Nothing

        capacity : Int
        capacity =
            if vehicle then
                2

            else
                0
    in
    { id = id
    , playerNumber = PlayerNumber.Player1
    , entrenchment = Entrenchment.Exposed
    , spriteFacing = SpriteFacing.Right
    , kind = kind
    , direction = direction
    , destroyed = False
    , combatFacing = Nothing
    , combatState = Nothing
    , combatRules =
        { range = 1
        , indirectRange = 0
        , shape = AmbushShape.Line
        , readinessCost = 2
        , digInCost = 16
        , shotCost = 2
        , indirectShotCost = 0
        }
    , cargoCapacity = capacity
    , location = location
    , resources =
        Just
            { exhaustionTurnsRemaining = Nothing
            , supplyCargo = []
            , hitPoints =
                { current = 16
                , maximum = 16
                }
            , supplies =
                { current = 64
                , maximum = 64
                , upkeepPerTurn = 1
                , roughTerrainSurcharge = 0
                , movementPerTile = 1
                }
            , fuel = fuel
            }
    }


expect : String -> Bool -> List String
expect label condition =
    if condition then
        []

    else
        [ label ]


{-| Retain fixture continuation values. Tests that exercise broken assumptions
assert the diagnostic separately; application code must resolve both together.
-}
fixtureValue : InvariantCheck error value -> value
fixtureValue checked =
    let
        retainFixture : Maybe error -> value -> value
        retainFixture _ usable =
            usable
    in
    IC.resolve retainFixture checked
