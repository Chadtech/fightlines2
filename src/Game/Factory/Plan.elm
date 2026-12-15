module Game.Factory.Plan exposing
    ( CrateDeployment
    , Deployment
    , Plan
    , Product(..)
    , Purchase
    , addCrateDeployment
    , addDeployment
    , addPurchase
    , crateDeployments
    , deploymentFor
    , deployments
    , empty
    , finalPosition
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
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.InputObject as Input
import Api.Object
import Api.Object.FactoryCrateDeployment as CrateDeploymentApi
import Api.Object.FactoryDeployment as DeploymentApi
import Api.Object.FactoryOrders as OrdersApi
import Api.Object.FactoryPurchase as PurchaseApi
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.UnitId as UnitId exposing (UnitId)
import Graphql.OptionalArgument exposing (OptionalArgument(..))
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
    , path : List Coordinate
    , attackDirection : Maybe Direction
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


finalPosition : Deployment -> Coordinate
finalPosition deployment =
    deployment.path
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

        deploymentSelection : SelectionSet Deployment Api.Object.FactoryDeployment
        deploymentSelection =
            SS.succeed Deployment
                |> SS.with (SS.mapOrFail UnitId.parse DeploymentApi.unitId)
                |> SS.with (DeploymentApi.destination Coordinate.selection)
                |> SS.with (DeploymentApi.path Coordinate.selection)
                |> SS.with DeploymentApi.attackDirection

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

        deploymentInput : Deployment -> Input.FactoryDeploymentInput
        deploymentInput deployment =
            Input.buildFactoryDeploymentInput
                { unitId = UnitId.toString deployment.unitId
                , destination = Input.buildCoordinateInput deployment.destination
                }
                (\optionals ->
                    { optionals
                        | path =
                            case deployment.path of
                                [] ->
                                    Absent

                                path ->
                                    Present (List.map Input.buildCoordinateInput path)
                        , attackDirection =
                            Maybe.map Present deployment.attackDirection
                                |> Maybe.withDefault Absent
                    }
                )
    in
    Input.buildFactoryOrdersInput
        { purchases = List.map purchaseInput plan.purchases
        , deployments = List.map deploymentInput plan.deployments
        }
        (\optionals -> { optionals | crateDeployments = placements })
