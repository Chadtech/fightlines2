module Game.Building exposing
    ( Building
    , Hp
    , LoadingSource
    , description
    , destroyedImage
    , hpSelection
    , image
    , intactImage
    , isDestroyed
    , kindImage
    , kindLabel
    , label
    , loadingSource
    , placementLabel
    , requiresOwner
    , resourceKind
    , selection
    , stockDescription
    )

import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.ResourceKind as ResourceKind exposing (ResourceKind)
import Api.Object
import Api.Object.Building as BuildingApi
import Api.Object.BuildingHp as HpApi
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.PlayerNumber as Side
import Game.Supply as Supply
import Graphql.SelectionSet as SS exposing (SelectionSet)


type alias Building =
    { kind : BuildingKind
    , owner : Maybe PlayerNumber
    , position : Coordinate
    , stock : Maybe Supply.Stock
    , hp : Hp
    }


type alias Hp =
    { current : Int
    , maximum : Int
    }


{-| A surviving depot that can load freight from its own stock.
-}
type alias LoadingSource =
    { kind : ResourceKind
    , stock : Maybe Supply.Stock
    }


selection : SelectionSet Building Api.Object.Building
selection =
    SS.succeed Building
        |> SS.with BuildingApi.kind
        |> SS.with BuildingApi.owner
        |> SS.with (BuildingApi.position Coordinate.selection)
        |> SS.with (BuildingApi.stock Supply.stockSelection)
        |> SS.with (BuildingApi.hp hpSelection)


hpSelection : SelectionSet Hp Api.Object.BuildingHp
hpSelection =
    SS.succeed Hp
        |> SS.with HpApi.current
        |> SS.with HpApi.maximum


requiresOwner : BuildingKind -> Bool
requiresOwner kind =
    case kind of
        BuildingKind.City ->
            True

        BuildingKind.Factory ->
            True

        BuildingKind.Refinery ->
            True

        _ ->
            False


isDestroyed : Building -> Bool
isDestroyed building =
    building.hp.current == 0


resourceKind : Building -> Maybe ResourceKind
resourceKind building =
    case building.kind of
        BuildingKind.Supply ->
            Just ResourceKind.Supply

        BuildingKind.Fuel ->
            Just ResourceKind.Fuel

        BuildingKind.Fortress ->
            Nothing

        BuildingKind.City ->
            Nothing

        BuildingKind.Factory ->
            Nothing

        BuildingKind.Refinery ->
            Just ResourceKind.Fuel


loadingSource : Building -> Maybe LoadingSource
loadingSource building =
    let
        source : ResourceKind -> LoadingSource
        source kind =
            { kind = kind
            , stock = building.stock
            }
    in
    -- Refinery loading requires an owner check and a known local stock.
    if isDestroyed building || (building.kind == BuildingKind.Refinery) then
        Nothing

    else
        resourceKind building
            |> Maybe.map source


label : Building -> String
label building =
    if isDestroyed building then
        "destroyed " ++ placementLabel building

    else
        placementLabel building


placementLabel :
    { building | kind : BuildingKind, owner : Maybe PlayerNumber }
    -> String
placementLabel building =
    case building.owner of
        Just owner ->
            Side.label owner ++ " " ++ kindLabel building.kind

        Nothing ->
            kindLabel building.kind


kindLabel : BuildingKind -> String
kindLabel kind =
    case kind of
        BuildingKind.Supply ->
            "supply depot"

        BuildingKind.Fuel ->
            "fuel depot"

        BuildingKind.Fortress ->
            "fortress"

        BuildingKind.City ->
            "city"

        BuildingKind.Factory ->
            "factory"

        BuildingKind.Refinery ->
            "refinery"


image : Building -> String
image building =
    if isDestroyed building then
        destroyedImage building

    else
        intactImage building


intactImage : { building | kind : BuildingKind, owner : Maybe PlayerNumber } -> String
intactImage building =
    case ( building.kind, building.owner ) of
        ( BuildingKind.City, Just PlayerNumber.Player1 ) ->
            "assets/city-central-tower-v2-red.png"

        ( BuildingKind.City, Just PlayerNumber.Player2 ) ->
            "assets/city-central-tower-v2-blue.png"

        ( BuildingKind.Factory, Just PlayerNumber.Player1 ) ->
            "assets/factory-flat-pitched-roof-red.png"

        ( BuildingKind.Factory, Just PlayerNumber.Player2 ) ->
            "assets/factory-flat-pitched-roof-blue.png"

        ( BuildingKind.Refinery, Just PlayerNumber.Player1 ) ->
            "assets/refinery-left-flare-red.png"

        ( BuildingKind.Refinery, Just PlayerNumber.Player2 ) ->
            "assets/refinery-left-flare-blue.png"

        _ ->
            kindImage building.kind


kindImage : BuildingKind -> String
kindImage kind =
    case kind of
        BuildingKind.Supply ->
            "assets/supply-depot-illustrated-v1.png"

        BuildingKind.Fuel ->
            "assets/fuel-depot-illustrated-v4.png"

        BuildingKind.Fortress ->
            "assets/fortress-illustrated-v2.png"

        BuildingKind.City ->
            "assets/city-central-tower-v2.png"

        BuildingKind.Factory ->
            "assets/factory-flat-pitched-roof.png"

        BuildingKind.Refinery ->
            "assets/refinery-left-flare.png"


description : Building -> String
description building =
    case building.kind of
        BuildingKind.Supply ->
            "a neutral supply source for either player. position units on or next to supply depots and they will be replenished from it at the end of the turn. trucks can load up supply crates from supply depots too."

        BuildingKind.Fuel ->
            "a neutral fuel source for either player. position units on or next to fuel depots and they will be replenished from it at the end of the turn. trucks can load up fuel drums from fuel depots too."

        BuildingKind.Fortress ->
            "a neutral defensive position for either player. units occupying its square take 75% less damage from direct and indirect fire."

        BuildingKind.City ->
            "while this city stands, its owner's units on this square take 25% less damage from direct and indirect fire before the damage cap. each turn it pays its owner $512 and gives each friendly unit here 1 supply before upkeep. resting here costs 3 supplies per turn. indirect fire and sabotage by infantry or tanks can destroy it. units that sabotage the city refill their supplies before upkeep."

        BuildingKind.Factory ->
            "a factory keeps its starting owner. it can build four units at once. each takes two turns, then stays in storage until you deploy it. supply crates go straight into storage. friendly refineries one square from the factory, even diagonally, fuel new vehicles as they deploy. vehicles can move right away from any exit if they have enough fuel. indirect fire and sabotage by infantry or tanks can destroy the factory."

        BuildingKind.Refinery ->
            "friendly trucks can load drums here. at turn end, this refinery produces 64 fuel and refuels friendly vehicles here or one square north, south, east or west. if a friendly factory is one square away, even diagonally, its vehicles draw stored fuel here as they deploy from any exit. destroying the refinery destroys its stored fuel."


stockDescription : ResourceKind -> String
stockDescription kind =
    case kind of
        ResourceKind.Supply ->
            "finite stock, shared by both players. delivery and loading crates draw from these supplies."

        ResourceKind.Fuel ->
            "finite stock, shared by both players. vehicle refilling and loading fuel drums draw from this fuel."


destroyedImage :
    { building | kind : BuildingKind, owner : Maybe PlayerNumber }
    -> String
destroyedImage building =
    case ( building.kind, building.owner ) of
        ( BuildingKind.City, Just PlayerNumber.Player1 ) ->
            "assets/city-central-tower-destroyed-v1-red.png"

        ( BuildingKind.City, Just PlayerNumber.Player2 ) ->
            "assets/city-central-tower-destroyed-v1-blue.png"

        ( BuildingKind.City, Nothing ) ->
            "assets/city-central-tower-destroyed-v1.png"

        _ ->
            "assets/destroyed-depot-illustrated-v1.png"
