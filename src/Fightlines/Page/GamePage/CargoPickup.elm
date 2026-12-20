module Fightlines.Page.GamePage.CargoPickup exposing
    ( CargoSelection
    , Context
    , canConfirm
    , hasFactoryCargo
    , isValid
    , pickerDetails
    , preload
    , preloadSelection
    , selection
    )

import Api.Enum.PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind exposing (ResourceKind)
import Api.Enum.UnitKind as UnitKind
import Fightlines.View.CargoPicker as CargoPicker
import Game.CargoChoice as CargoChoice exposing (CargoChoice)
import Game.Coordinate exposing (Coordinate)
import Game.Factory as Factory
import Game.Factory.DeploymentFuel as DeploymentFuel
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Factory.QueuedUnit as QueuedUnit exposing (QueuedUnit)
import Game.OrderPlanning as OrderPlanning
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.PlannedTransport as PlannedTransport
import Game.Supply as Supply
import Game.Unit as Unit exposing (Unit)
import Game.UnitId exposing (UnitId)
import Game.UnitStats exposing (UnitStats)
import Util.List as ListUtil



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Context =
    { units : List Unit
    , factory : Factory.Snapshot
    , factoryPlan : Plan
    , reinforcements : List Factory.Reinforcement
    , supplyRules : Supply.Rules
    , unitStats : List UnitStats
    }


type alias FreightLoadingDetails =
    { kind : ResourceKind
    , available : Maybe Int
    }


type alias FactoryPickupOptions =
    { crates : Int
    , passengers : List QueuedUnit
    }


type alias CargoOption =
    { id : CargoChoice
    , cargo : CargoPicker.Cargo
    }


type alias CargoSelection =
    { title : String
    , source : Maybe CargoPicker.Source
    , room : Int
    , selected : List CargoChoice
    , available : List CargoOption
    }


type alias Pickup =
    { room : Int
    , selected : List CargoChoice
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


selection :
    PlayerNumber
    -> Context
    -> OrderPlanning.Model
    -> Maybe CargoSelection
selection player context planning =
    case planning of
        OrderPlanning.ChoosingExitCrate draft freight choices ->
            groundSelection freight
                { room = draft.unit.cargoCapacity - Unit.occupiedCargoSlots context.units draft.unit
                , selected = choices
                }
                |> Just

        OrderPlanning.ChoosingDeploymentCargo pickup ->
            let
                -- Passengers can meet a new truck at the refinery.
                truck : Unit
                truck =
                    Unit.setOnMap
                        (Plan.finalPosition pickup.deployment)
                        pickup.unit

                projected : Factory.Transport
                projected =
                    Factory.transport context.reinforcements
                        (truck :: context.units)
                        pickup.orders

                draft : Pickup
                draft =
                    { room =
                        PlannedTransport.cargoRoom
                            projected.units
                            truck
                            projected.orders
                    , selected = pickup.choices
                    }
            in
            freightSelection context.supplyRules
                draft
                (CargoPicker.Refinery pickup.stock)
                |> includeGroundFreight pickup.ground
                |> Just

        OrderPlanning.ChoosingCargo id source pickup ->
            let
                orders : List PlannedOrder
                orders =
                    pickup.drafts.orders

                projected : Factory.Transport
                projected =
                    Factory.transport context.reinforcements context.units orders

                draft : Pickup
                draft =
                    { room = truckCargoRoom player projected.units projected.orders id
                    , selected = pickup.choices
                    }
            in
            case source of
                OrderPlanning.GroundOnly freight ->
                    Just (groundSelection freight draft)

                OrderPlanning.AtBuilding target ground ->
                    buildingSelection player context orders draft target
                        |> includeGroundFreight ground
                        |> Just

        _ ->
            Nothing


{-| Each drum is a separate choice. A partially filled drum retains
its displayed amount even when it is the only one checked.
-}
preloadSelection :
    PlayerNumber
    -> Context
    -> List PlannedOrder
    -> Coordinate
    -> { room : Int, fuel : Int, selected : List CargoChoice }
    -> CargoSelection
preloadSelection player context orders factory draft =
    let
        factoryCargo : CargoSelection
        factoryCargo =
            factorySelection player
                context
                orders
                factory
                { room = draft.room, selected = draft.selected }

        capacity : Int
        capacity =
            context.supplyRules.fuelDrumCapacity

        drum : Int -> Maybe CargoOption
        drum index =
            let
                amount : Int
                amount =
                    min capacity (draft.fuel - (index - 1) * capacity)
            in
            if amount > 0 then
                Just
                    { id = CargoChoice.FactoryDrum { index = index, fuel = amount }
                    , cargo =
                        CargoPicker.FreightLoad
                            { kind = ResourceKind.Fuel
                            , stock = Just { current = amount, maximum = capacity }
                            , onGround = False
                            }
                    }

            else
                Nothing

        drums : List CargoOption
        drums =
            List.range 1 draft.room |> List.filterMap drum
    in
    { factoryCargo
        | title = "load & deploy truck"
        , available = factoryCargo.available ++ drums
    }


preload : List CargoChoice -> Maybe Plan.Preload
preload choices =
    let
        add : CargoChoice -> Plan.Preload -> Plan.Preload
        add choice cargo =
            case choice of
                CargoChoice.FactoryPassenger id ->
                    { cargo | passengers = id :: cargo.passengers }

                CargoChoice.StockLoad _ ->
                    { cargo | crates = cargo.crates + 1 }

                CargoChoice.FactoryDrum drum ->
                    { cargo | drums = drum.fuel :: cargo.drums }

                CargoChoice.GroundLoad ->
                    cargo
    in
    case choices of
        [] ->
            Nothing

        _ ->
            Just (List.foldr add (Plan.Preload 0 [] []) choices)


hasFactoryCargo :
    Factory.Snapshot
    -> Plan
    -> List PlannedOrder
    -> Coordinate
    -> Bool
hasFactoryCargo factory plan orders position =
    let
        options : FactoryPickupOptions
        options =
            factoryPickupOptions factory plan orders position
    in
    (options.crates > 0) || not (List.isEmpty options.passengers)


isValid : CargoSelection -> List CargoChoice -> Bool
isValid cargoSelection choices =
    let
        available : CargoChoice -> Bool
        available choice =
            List.any (\option -> option.id == choice) cargoSelection.available
    in
    CargoChoice.fits cargoSelection.room choices && List.all available choices


canConfirm : CargoSelection -> Bool
canConfirm cargoSelection =
    not (List.isEmpty cargoSelection.selected)
        && isValid cargoSelection cargoSelection.selected


pickerDetails : CargoSelection -> CargoPicker.Details
pickerDetails cargoSelection =
    let
        choice : CargoOption -> CargoPicker.Choice
        choice option =
            let
                checked : Bool
                checked =
                    List.member option.id cargoSelection.selected
            in
            { id = option.id
            , cargo = option.cargo
            , checked = checked
            , enabled =
                checked
                    || CargoChoice.fits
                        cargoSelection.room
                        (option.id :: cargoSelection.selected)
            }
    in
    { title = cargoSelection.title
    , source = cargoSelection.source
    , room = cargoSelection.room
    , choices = List.map choice cargoSelection.available
    }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


truckCargoRoom : PlayerNumber -> List Unit -> List PlannedOrder -> UnitId -> Int
truckCargoRoom player units orders truckId =
    let
        isTruck : Unit -> Bool
        isTruck unit =
            (unit.id == truckId)
                && OrderPlanning.isOwnUnit player unit
    in
    units
        |> ListUtil.find isTruck
        |> Maybe.map (\unit -> PlannedTransport.cargoRoom units unit orders)
        |> Maybe.withDefault 0


factoryPickupOptions :
    Factory.Snapshot
    -> Plan
    -> List PlannedOrder
    -> Coordinate
    -> FactoryPickupOptions
factoryPickupOptions factory plan orders position =
    let
        reserved : List UnitId
        reserved =
            List.concatMap PlannedOrder.factoryPassengers orders ++ Plan.preloadedPassengers plan

        readyPassenger : QueuedUnit -> Bool
        readyPassenger unit =
            QueuedUnit.atFactory position unit
                && QueuedUnit.isReady unit
                && List.member unit.kind [ UnitKind.Infantry, UnitKind.FieldGun ]
                && (Plan.deploymentFor unit.id plan == Nothing)
                && not (List.member unit.id reserved)
    in
    { crates = (Factory.cratesAt position factory plan orders).available
    , passengers = List.filter readyPassenger factory.units
    }


buildingSelection :
    PlayerNumber
    -> Context
    -> List PlannedOrder
    -> Pickup
    -> OrderPlanning.LoadingTarget
    -> CargoSelection
buildingSelection player context orders draft target =
    case target of
        OrderPlanning.FactoryLoading position ->
            factorySelection player context orders position draft

        OrderPlanning.DepotLoading depot ->
            freightSelection context.supplyRules
                draft
                (CargoPicker.Depot depot)

        OrderPlanning.RefineryLoading stock ->
            freightSelection context.supplyRules
                draft
                (CargoPicker.Refinery stock)


includeGroundFreight :
    Maybe Supply.GroundCrate
    -> CargoSelection
    -> CargoSelection
includeGroundFreight ground cargo =
    case ground of
        Nothing ->
            cargo

        Just freight ->
            { cargo
                | title = "load cargo"
                , available = groundCargoOption freight :: cargo.available
            }


factorySelection :
    PlayerNumber
    -> Context
    -> List PlannedOrder
    -> Coordinate
    -> Pickup
    -> CargoSelection
factorySelection player context orders position pickup =
    let
        options : FactoryPickupOptions
        options =
            factoryPickupOptions
                context.factory
                context.factoryPlan
                orders
                position

        passengerOption : QueuedUnit -> Maybe CargoOption
        passengerOption passenger =
            Factory.previewUnit
                player
                context.unitStats
                DeploymentFuel.empty
                passenger
                |> Maybe.map
                    (CargoPicker.Passenger
                        >> CargoOption (CargoChoice.FactoryPassenger passenger.id)
                    )

        passengers : List CargoOption
        passengers =
            List.filterMap passengerOption options.passengers

        capacity : Int
        capacity =
            Supply.cargoCapacity context.supplyRules ResourceKind.Supply

        crates : List CargoOption
        crates =
            stockOptions
                { kind = ResourceKind.Supply
                , available = Just (options.crates * capacity)
                }
                capacity
                pickup.room
                pickup.selected
    in
    { title = "load factory cargo"
    , source = Nothing
    , room = pickup.room
    , selected = pickup.selected
    , available = passengers ++ crates
    }


groundSelection : Supply.GroundCrate -> Pickup -> CargoSelection
groundSelection freight draft =
    { title = "pick up " ++ Supply.cargoLabel freight.stock.kind
    , source = Nothing
    , room = draft.room
    , selected = draft.selected
    , available = [ groundCargoOption freight ]
    }


groundCargoOption : Supply.GroundCrate -> CargoOption
groundCargoOption freight =
    { id = CargoChoice.GroundLoad
    , cargo =
        CargoPicker.FreightLoad
            { kind = freight.stock.kind
            , stock =
                Just
                    { current = freight.stock.current
                    , maximum = freight.stock.maximum
                    }
            , onGround = True
            }
    }


freightSelection :
    Supply.Rules
    -> Pickup
    -> CargoPicker.Source
    -> CargoSelection
freightSelection rules pickup source =
    let
        details : FreightLoadingDetails
        details =
            case source of
                CargoPicker.Depot depot ->
                    { kind = depot.kind
                    , available = Maybe.map .current depot.stock
                    }

                CargoPicker.Refinery stock ->
                    { kind = ResourceKind.Fuel
                    , available = Just stock.current
                    }

        capacity : Int
        capacity =
            Supply.cargoCapacity rules details.kind
    in
    { title = "load " ++ Supply.cargoPlural details.kind
    , source = Just source
    , room = pickup.room
    , selected = pickup.selected
    , available = stockOptions details capacity pickup.room pickup.selected
    }


stockOptions :
    FreightLoadingDetails
    -> Int
    -> Int
    -> List CargoChoice
    -> List CargoOption
stockOptions details capacity room selected =
    let
        count : Int
        count =
            details.available
                |> Maybe.map (\stock -> (stock + capacity - 1) // capacity)
                |> Maybe.withDefault room

        selectionIndices : List Int
        selectionIndices =
            CargoChoice.stockIndices selected

        option : Int -> CargoOption
        option index =
            let
                selectedBefore : Int
                selectedBefore =
                    List.length (List.filter (\selectedIndex -> selectedIndex < index) selectionIndices)

                -- A lone selection receives the first load even on a later card.
                priorLoads : Int
                priorLoads =
                    if List.member index selectionIndices then
                        selectedBefore

                    else
                        List.length selectionIndices + index - 1 - selectedBefore

                stock : Maybe Supply.Stock
                stock =
                    details.available
                        |> Maybe.map
                            (\amount ->
                                { maximum = capacity
                                , current = clamp 0 capacity (amount - priorLoads * capacity)
                                }
                            )
            in
            { id = CargoChoice.StockLoad index
            , cargo =
                CargoPicker.FreightLoad
                    { kind = details.kind
                    , stock = stock
                    , onGround = False
                    }
            }
    in
    List.map option (List.range 1 count)
