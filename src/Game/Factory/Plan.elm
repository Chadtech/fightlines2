module Game.Factory.Plan exposing
    ( CrateDeployment
    , Deployment
    , DeploymentOrder(..)
    , Plan
    , Product(..)
    , Purchase
    , addCrateDeployment
    , addDeployment
    , addPurchase
    , attackDirection
    , crateDeployments
    , deploymentFor
    , deployments
    , empty
    , finalPosition
    , path
    , pickupOrder
    , purchases
    , reservedSquares
    , revokeCrateDeployment
    , revokeDeployment
    , revokeDeploymentsAt
    , revokePurchase
    , selection
    , toInput
    )

import Api.Enum.Direction exposing (Direction)
import Api.Enum.FactoryProduct as FactoryProduct exposing (FactoryProduct)
import Api.Enum.ResourceKind exposing (ResourceKind)
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.InputObject as Input
import Api.Object
import Api.Object.FactoryCrateDeployment as CrateDeploymentApi
import Api.Object.FactoryDeployment as DeploymentApi
import Api.Object.FactoryOrders as OrdersApi
import Api.Object.FactoryPurchase as PurchaseApi
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.PlannedOrder exposing (RefineryLoad)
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
    , order : DeploymentOrder
    }


type DeploymentOrder
    = Hold
    | Move (List Coordinate)
    | AttackMove (List Coordinate) Direction
    | LoadDrums (List Coordinate) RefineryLoad (Maybe ResourceKind)
    | PickUpGroundFreight (List Coordinate) ResourceKind


type alias AcceptedDeploymentOrder =
    { route : List Coordinate
    , direction : Maybe Direction
    , drums : Int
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


pickupOrder :
    List Coordinate
    -> Maybe RefineryLoad
    -> Maybe ResourceKind
    -> DeploymentOrder
pickupOrder route drums ground =
    case ( drums, ground ) of
        ( Just load, _ ) ->
            LoadDrums route load ground

        ( Nothing, Just kind ) ->
            PickUpGroundFreight route kind

        ( Nothing, Nothing ) ->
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
    Plan
        { plan
            | crateDeployments =
                List.filter ((/=) deployment) plan.crateDeployments
        }


{-| The index is the purchase's position in the plan across all factories.
-}
revokePurchase : Coordinate -> Int -> Plan -> Plan
revokePurchase factory index (Plan plan) =
    let
        keepPurchase : Int -> Purchase -> Maybe Purchase
        keepPurchase purchaseIndex purchase =
            if
                (purchaseIndex == index)
                    && (purchase.factory == factory)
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
            (accepted.drums /= 0)
                || (accepted.fuel /= Nothing)
                || (accepted.ground /= Nothing)
    in
    case ( accepted.route, accepted.direction ) of
        ( route, Nothing ) ->
            case ( accepted.drums, accepted.fuel ) of
                ( 0, Nothing ) ->
                    Ok (pickupOrder route Nothing accepted.ground)

                ( count, Just fuel ) ->
                    if (count > 0) && (fuel > 0) then
                        LoadDrums route
                            (RefineryLoad count fuel)
                            accepted.ground
                            |> Ok

                    else
                        Err "a refinery load requires fuel and drums."

                ( _, Nothing ) ->
                    Err "a deployment cannot load empty drums."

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

        deploymentSelection : SelectionSet Deployment Api.Object.FactoryDeployment
        deploymentSelection =
            SS.succeed Deployment
                |> SS.with (SS.mapOrFail UnitId.parse DeploymentApi.unitId)
                |> SS.with (DeploymentApi.destination Coordinate.selection)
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


toInput : Plan -> Input.FactoryOrdersInput
toInput (Plan plan) =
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

        orderInput :
            Deployment
            -> Input.FactoryDeploymentInputOptionalFields
            -> Input.FactoryDeploymentInputOptionalFields
        orderInput deployment fields =
            let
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
