module Game.Factory.Plan exposing
    ( CrateDeployment
    , Deployment
    , DeploymentOrder(..)
    , Plan
    , Preload
    , Product(..)
    , Purchase
    , addCrateDeployment
    , addDeployment
    , addPurchase
    , attackDirection
    , crateDeployments
    , deploymentFor
    , deployments
    , drumFuel
    , empty
    , finalPosition
    , passengerIds
    , path
    , preloadedPassengers
    , purchases
    , reservedSquares
    , revokeCrateDeployment
    , revokeDeployment
    , revokeDeploymentsAt
    , revokePurchase
    , routeWithGroundPickup
    , selection
    , toInput
    )

import Api.Enum.Direction exposing (Direction)
import Api.Enum.ExitCrate exposing (ExitCrate)
import Api.Enum.FactoryProduct as FactoryProduct exposing (FactoryProduct)
import Api.Enum.ResourceKind exposing (ResourceKind)
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.InputObject as Input
import Api.Object
import Api.Object.DeploymentCargo as CargoApi
import Api.Object.FactoryCrateDeployment as CrateDeploymentApi
import Api.Object.FactoryDeployment as DeploymentApi
import Api.Object.FactoryOrders as OrdersApi
import Api.Object.FactoryPurchase as PurchaseApi
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder, RefineryLoad)
import Game.UnitId as UnitId exposing (UnitId)
import Graphql.OptionalArgument as OptionalArgument exposing (OptionalArgument(..))
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Util.List as ListUtil


type Plan
    = Plan
        { purchases : List Purchase
        , deployments : List Deployment
        , crateDeployments : List CrateDeployment
        }


type alias Purchase =
    { factory : Coordinate
    , product : Product
    }


type Product
    = UnitProduct UnitKind
    | SupplyCrate


type alias Deployment =
    { unitId : UnitId
    , destination : Coordinate
    , exitCrate : Maybe ExitCrate
    , preload : Maybe Preload
    , order : DeploymentOrder
    }


type alias Preload =
    { crates : Int
    , passengers : List UnitId
    , drums : List Int
    }


passengerIds : Maybe Preload -> List UnitId
passengerIds =
    Maybe.map .passengers >> Maybe.withDefault []


preloadedPassengers : Plan -> List UnitId
preloadedPassengers plan =
    deployments plan |> List.concatMap (.preload >> passengerIds)


drumFuel : Maybe Preload -> Int
drumFuel =
    Maybe.map (.drums >> List.sum) >> Maybe.withDefault 0


type DeploymentOrder
    = Hold
    | Move (List Coordinate)
    | AttackMove (List Coordinate) Direction
    | LoadDepot (List Coordinate) Int (Maybe ResourceKind)
    | LoadDrums (List Coordinate) RefineryLoad (Maybe ResourceKind)
    | PickUpGroundFreight (List Coordinate) ResourceKind


type alias AcceptedDeploymentOrder =
    { route : List Coordinate
    , direction : Maybe Direction
    , loadCount : Int
    , fuel : Maybe Int
    , ground : Maybe ResourceKind
    }


type alias CrateDeployment =
    { factory : Coordinate
    , destination : Coordinate
    }


empty : Plan
empty =
    Plan
        { purchases = []
        , deployments = []
        , crateDeployments = []
        }


purchases : Plan -> List Purchase
purchases (Plan plan) =
    plan.purchases


deployments : Plan -> List Deployment
deployments (Plan plan) =
    plan.deployments


crateDeployments : Plan -> List CrateDeployment
crateDeployments (Plan plan) =
    plan.crateDeployments


routeWithGroundPickup :
    List Coordinate
    -> Maybe ResourceKind
    -> DeploymentOrder
routeWithGroundPickup route ground =
    case ground of
        Just kind ->
            PickUpGroundFreight route kind

        Nothing ->
            case route of
                [] ->
                    Hold

                _ ->
                    Move route


path : Deployment -> List Coordinate
path deployment =
    case deployment.order of
        Move route ->
            route

        AttackMove route _ ->
            route

        LoadDepot route _ _ ->
            route

        LoadDrums route _ _ ->
            route

        PickUpGroundFreight route _ ->
            route

        Hold ->
            []


attackDirection : Deployment -> Maybe Direction
attackDirection deployment =
    case deployment.order of
        AttackMove _ direction ->
            Just direction

        _ ->
            Nothing


finalPosition : Deployment -> Coordinate
finalPosition deployment =
    path deployment
        |> List.reverse
        |> List.head
        |> Maybe.withDefault deployment.destination


reservedSquares : List Deployment -> List Coordinate
reservedSquares =
    List.concatMap (\deployment -> [ deployment.destination, finalPosition deployment ])


deploymentFor : UnitId -> Plan -> Maybe Deployment
deploymentFor id (Plan plan) =
    ListUtil.find
        (\deployment -> deployment.unitId == id)
        plan.deployments


addPurchase : Purchase -> Plan -> Plan
addPurchase purchase (Plan plan) =
    Plan { plan | purchases = plan.purchases ++ [ purchase ] }


addDeployment : Deployment -> Plan -> Plan
addDeployment deployment (Plan plan) =
    Plan { plan | deployments = plan.deployments ++ [ deployment ] }


addCrateDeployment : CrateDeployment -> Plan -> Plan
addCrateDeployment deployment (Plan plan) =
    Plan
        { plan
            | crateDeployments =
                plan.crateDeployments ++ [ deployment ]
        }


revokeCrateDeployment : CrateDeployment -> Plan -> Plan
revokeCrateDeployment deployment (Plan plan) =
    let
        clearChoice : Deployment -> Deployment
        clearChoice unit =
            if unit.destination == deployment.destination then
                { unit | exitCrate = Nothing }

            else
                unit
    in
    Plan
        { plan
            | deployments = List.map clearChoice plan.deployments
            , crateDeployments =
                List.filter ((/=) deployment) plan.crateDeployments
        }


{-| Indices refer to the full plan across all factories. Recheck crate
availability here so a stale refund cannot invalidate an existing order.
-}
revokePurchase :
    { factory : Coordinate
    , index : Int
    , refundableCrates : List Int
    }
    -> Plan
    -> Plan
revokePurchase request (Plan plan) =
    let
        keepPurchase : Int -> Purchase -> Maybe Purchase
        keepPurchase purchaseIndex purchase =
            if
                (purchaseIndex == request.index)
                    && (purchase.factory == request.factory)
                    && ((purchase.product /= SupplyCrate)
                            || List.member purchaseIndex request.refundableCrates
                       )
            then
                Nothing

            else
                Just purchase

        remaining : List Purchase
        remaining =
            plan.purchases
                |> List.indexedMap keepPurchase
                |> List.filterMap identity
    in
    Plan { plan | purchases = remaining }


revokeDeployment : UnitId -> Plan -> Plan
revokeDeployment id (Plan plan) =
    let
        remaining : List Deployment
        remaining =
            List.filter
                (\deployment -> deployment.unitId /= id)
                plan.deployments
    in
    Plan { plan | deployments = remaining }


revokeDeploymentsAt : List Coordinate -> Plan -> Plan
revokeDeploymentsAt occupied (Plan plan) =
    let
        available : Deployment -> Bool
        available deployment =
            not
                (List.member deployment.destination occupied
                    || List.member (finalPosition deployment) occupied
                )

        remaining : List Deployment
        remaining =
            List.filter available plan.deployments
    in
    Plan { plan | deployments = remaining }


fromApiProduct : FactoryProduct -> Product
fromApiProduct product =
    case product of
        FactoryProduct.Infantry ->
            UnitProduct UnitKind.Infantry

        FactoryProduct.Truck ->
            UnitProduct UnitKind.Truck

        FactoryProduct.FieldGun ->
            UnitProduct UnitKind.FieldGun

        FactoryProduct.Tank ->
            UnitProduct UnitKind.Tank

        FactoryProduct.SupplyCrate ->
            SupplyCrate


toApiProduct : Product -> FactoryProduct
toApiProduct product =
    case product of
        UnitProduct UnitKind.Infantry ->
            FactoryProduct.Infantry

        UnitProduct UnitKind.Truck ->
            FactoryProduct.Truck

        UnitProduct UnitKind.FieldGun ->
            FactoryProduct.FieldGun

        UnitProduct UnitKind.Tank ->
            FactoryProduct.Tank

        SupplyCrate ->
            FactoryProduct.SupplyCrate


deploymentOrder : AcceptedDeploymentOrder -> Result String DeploymentOrder
deploymentOrder accepted =
    let
        hasPickup : Bool
        hasPickup =
            (accepted.loadCount /= 0)
                || (accepted.fuel /= Nothing)
                || (accepted.ground /= Nothing)
    in
    case ( accepted.route, accepted.direction ) of
        ( route, Nothing ) ->
            case ( accepted.loadCount, accepted.fuel ) of
                ( 0, Nothing ) ->
                    Ok (routeWithGroundPickup route accepted.ground)

                ( count, Just fuel ) ->
                    if (count > 0) && (fuel > 0) then
                        LoadDrums route
                            (RefineryLoad count fuel)
                            accepted.ground
                            |> Ok

                    else
                        Err "a refinery load requires fuel and drums."

                ( count, Nothing ) ->
                    if count > 0 then
                        Ok (LoadDepot route count accepted.ground)

                    else
                        Err "a depot load requires a positive count."

        ( [], Just _ ) ->
            Err "a factory attack move needs a route."

        ( route, Just facing ) ->
            if hasPickup then
                Err "an attack move cannot pick up cargo."

            else
                Ok (AttackMove route facing)


selection : SelectionSet Plan Api.Object.FactoryOrders
selection =
    let
        fromOrders :
            List Purchase
            -> List Deployment
            -> List CrateDeployment
            -> Plan
        fromOrders orderedPurchases orderedDeployments crates =
            Plan
                { purchases = orderedPurchases
                , deployments = orderedDeployments
                , crateDeployments = crates
                }

        crateSelection : SelectionSet CrateDeployment Api.Object.FactoryCrateDeployment
        crateSelection =
            SS.succeed CrateDeployment
                |> SS.with (CrateDeploymentApi.factory Coordinate.selection)
                |> SS.with (CrateDeploymentApi.destination Coordinate.selection)

        orderSelection : SelectionSet DeploymentOrder Api.Object.FactoryDeployment
        orderSelection =
            SS.succeed AcceptedDeploymentOrder
                |> SS.with (DeploymentApi.path Coordinate.selection)
                |> SS.with DeploymentApi.attackDirection
                |> SS.with DeploymentApi.loadCrates
                |> SS.with DeploymentApi.refineryFuel
                |> SS.with DeploymentApi.pickupGroundFreight
                |> SS.mapOrFail deploymentOrder

        parsePassengers : List String -> Result String (List UnitId)
        parsePassengers =
            List.foldr
                (\raw ids -> Result.map2 (::) (UnitId.parse raw) ids)
                (Ok [])

        cargoSelection : SelectionSet Preload Api.Object.DeploymentCargo
        cargoSelection =
            SS.succeed Preload
                |> SS.with CargoApi.crates
                |> SS.with (SS.mapOrFail parsePassengers CargoApi.passengers)
                |> SS.with CargoApi.drums

        deploymentSelection : SelectionSet Deployment Api.Object.FactoryDeployment
        deploymentSelection =
            SS.succeed Deployment
                |> SS.with (SS.mapOrFail UnitId.parse DeploymentApi.unitId)
                |> SS.with (DeploymentApi.destination Coordinate.selection)
                |> SS.with DeploymentApi.exitCrate
                |> SS.with (DeploymentApi.preload cargoSelection)
                |> SS.with orderSelection

        purchaseSelection : SelectionSet Purchase Api.Object.FactoryPurchase
        purchaseSelection =
            SS.succeed Purchase
                |> SS.with (PurchaseApi.factory Coordinate.selection)
                |> SS.with (SS.map fromApiProduct PurchaseApi.product)
    in
    SS.succeed fromOrders
        |> SS.with (OrdersApi.purchases purchaseSelection)
        |> SS.with (OrdersApi.deployments deploymentSelection)
        |> SS.with (OrdersApi.crateDeployments crateSelection)


toInput : List PlannedOrder -> Plan -> Input.FactoryOrdersInput
toInput orders (Plan plan) =
    let
        purchaseInput : Purchase -> Input.FactoryPurchaseInput
        purchaseInput purchase =
            Input.buildFactoryPurchaseInput
                { factory = Input.buildCoordinateInput purchase.factory
                , product = toApiProduct purchase.product
                }

        crateInput :
            CrateDeployment
            -> Input.FactoryCrateDeploymentInput
        crateInput deployment =
            Input.buildFactoryCrateDeploymentInput
                { factory = Input.buildCoordinateInput deployment.factory
                , destination = Input.buildCoordinateInput deployment.destination
                }

        placements : OptionalArgument (List Input.FactoryCrateDeploymentInput)
        placements =
            case plan.crateDeployments of
                [] ->
                    Absent

                crates ->
                    Present (List.map crateInput crates)

        cargoInput : Preload -> Input.DeploymentCargoInput
        cargoInput cargo =
            Input.buildDeploymentCargoInput
                { crates = cargo.crates
                , passengers = List.map UnitId.toString cargo.passengers
                , drums = cargo.drums
                }

        orderInput :
            Deployment
            -> Input.FactoryDeploymentInputOptionalFields
            -> Input.FactoryDeploymentInputOptionalFields
        orderInput deployment defaults =
            let
                exits : Input.FactoryDeploymentInputOptionalFields
                exits =
                    case ListUtil.find (\order -> order.unitId == deployment.unitId) orders of
                        Just truck ->
                            let
                                input : Input.UnitOrderInput
                                input =
                                    PlannedOrder.toInput truck
                            in
                            { defaults | unloads = input.unloads, crateUnloads = input.crateUnloads }

                        Nothing ->
                            defaults

                fields : Input.FactoryDeploymentInputOptionalFields
                fields =
                    { exits
                        | exitCrate = OptionalArgument.fromMaybe deployment.exitCrate
                        , preload = OptionalArgument.fromMaybe (Maybe.map cargoInput deployment.preload)
                    }

                routed : Input.FactoryDeploymentInputOptionalFields
                routed =
                    case path deployment of
                        [] ->
                            fields

                        route ->
                            { fields
                                | path =
                                    List.map Input.buildCoordinateInput route
                                        |> Present
                            }
            in
            case deployment.order of
                AttackMove _ direction ->
                    { routed | attackDirection = Present direction }

                LoadDepot _ count ground ->
                    { routed
                        | loadCrates = Present count
                        , pickupGroundFreight = OptionalArgument.fromMaybe ground
                    }

                LoadDrums _ load ground ->
                    { routed
                        | loadCrates = Present load.drums
                        , refineryFuel = Present load.fuel
                        , pickupGroundFreight = OptionalArgument.fromMaybe ground
                    }

                PickUpGroundFreight _ kind ->
                    { routed | pickupGroundFreight = Present kind }

                _ ->
                    routed

        deploymentInput : Deployment -> Input.FactoryDeploymentInput
        deploymentInput deployment =
            Input.buildFactoryDeploymentInput
                { unitId = UnitId.toString deployment.unitId
                , destination = Input.buildCoordinateInput deployment.destination
                }
                (orderInput deployment)
    in
    Input.buildFactoryOrdersInput
        { purchases = List.map purchaseInput plan.purchases
        , deployments = List.map deploymentInput plan.deployments
        }
        (\optionals -> { optionals | crateDeployments = placements })
