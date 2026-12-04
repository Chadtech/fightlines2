module EditableMap exposing
    ( BuildingPlacement
    , Definition
    , NamedMap
    , SaveMode(..)
    , UnitPlacement
    , map
    , name
    , namedSelection
    , reconnectRoads
    , saveMutation
    , setBuildings
    , setFeatures
    , setUnits
    )

import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Api.Enum.Direction as Direction exposing (Direction)
import Api.Enum.MapReleaseStatus exposing (MapReleaseStatus)
import Api.Enum.MapTheme as MapTheme exposing (MapTheme)
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Api.InputObject as Input
import Api.Mutation as Mutation
import Api.Object
import Api.Object.BuildingPlacement as BuildingApi
import Api.Object.MapDefinition as DefinitionApi
import Api.Object.NamedMap as NamedApi
import Api.Object.TerrainPlacement as TerrainApi
import Api.Object.UnitPlacement as UnitApi
import Api.Scalar exposing (MapId)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.Map as Map exposing (Map)
import Game.MapId as MapId
import Game.Road as Road
import Game.Terrain as Terrain exposing (Terrain)
import Game.TerrainFeature as TerrainFeature exposing (TerrainFeature)
import Graphql.Operation exposing (RootMutation)
import Graphql.OptionalArgument as Optional
import Graphql.SelectionSet as SS exposing (SelectionSet)


type alias Definition =
    { description : String
    , releaseStatus : MapReleaseStatus
    , matchMaking : Bool
    , width : Int
    , height : Int
    , theme : MapTheme
    , features : List TerrainFeature
    , buildings : List BuildingPlacement
    , units : List UnitPlacement
    }


type alias BuildingPlacement =
    { position : Coordinate
    , kind : BuildingKind
    , owner : Maybe PlayerNumber
    }


type alias UnitPlacement =
    { id : Int
    , position : Coordinate
    , playerNumber : PlayerNumber
    , kind : UnitKind
    , direction : Maybe Direction
    }


type alias NamedMap =
    { mapType : MapId
    , definition : Definition
    , thumbnailUrl : String
    }


type SaveMode
    = CreateMap
    | UpdateMap


setFeatures : List TerrainFeature -> Definition -> Definition
setFeatures features model =
    { model | features = features }


setUnits : List UnitPlacement -> Definition -> Definition
setUnits units model =
    { model | units = units }


setBuildings : List BuildingPlacement -> Definition -> Definition
setBuildings buildings model =
    { model | buildings = buildings }


map : Definition -> Map
map definition =
    Map.fromFeatures
        { width = definition.width
        , height = definition.height
        , theme = definition.theme
        , baseTile = Terrain.Plain
        , features = definition.features
        }


{-| Update only road cells touched by terrain painting or their neighbors.
This belongs to authoring: saved maps already contain each explicit road shape.
-}
reconnectRoads : List Coordinate -> Definition -> Definition
reconnectRoads changed definition =
    let
        board : Map
        board =
            map definition

        affected : Coordinate -> Bool
        affected position =
            List.any (Coordinate.inRange position 1) changed

        roadNeighbor : Coordinate -> Direction -> Bool
        roadNeighbor position direction =
            let
                neighbor : Coordinate
                neighbor =
                    Direction.step position direction

                inBounds : Bool
                inBounds =
                    (neighbor.x >= 0) && (neighbor.y >= 0) && (neighbor.x < board.width) && (neighbor.y < board.height)
            in
            inBounds && Terrain.isRoad (Map.terrainAt board neighbor)

        reconnect : TerrainFeature -> TerrainFeature
        reconnect feature =
            if Terrain.isRoad feature.terrain && affected feature.position then
                { feature
                    | terrain =
                        Direction.all
                            |> List.filter (roadNeighbor feature.position)
                            |> Road.fromConnections
                            |> Terrain.Road
                }

            else
                feature
    in
    definition
        |> setFeatures
            (List.map reconnect definition.features)


namedSelection : SelectionSet NamedMap Api.Object.NamedMap
namedSelection =
    SS.succeed NamedMap
        |> SS.with NamedApi.mapType
        |> SS.with (NamedApi.definition definitionSelection)
        |> SS.with NamedApi.thumbnailUrl


definitionSelection : SelectionSet Definition Api.Object.MapDefinition
definitionSelection =
    SS.succeed Definition
        |> SS.with DefinitionApi.description
        |> SS.with DefinitionApi.releaseStatus
        |> SS.with DefinitionApi.matchMaking
        |> SS.with DefinitionApi.width
        |> SS.with DefinitionApi.height
        |> SS.with DefinitionApi.theme
        |> SS.with (DefinitionApi.features terrainSelection)
        |> SS.with (DefinitionApi.buildings buildingSelection)
        |> SS.with (DefinitionApi.units unitSelection)


terrainSelection : SelectionSet TerrainFeature Api.Object.TerrainPlacement
terrainSelection =
    SS.succeed TerrainFeature
        |> SS.with (TerrainApi.position Coordinate.selection)
        |> SS.with (SS.map Terrain.fromApi TerrainApi.terrain)


buildingSelection : SelectionSet BuildingPlacement Api.Object.BuildingPlacement
buildingSelection =
    SS.succeed BuildingPlacement
        |> SS.with (BuildingApi.position Coordinate.selection)
        |> SS.with BuildingApi.kind
        |> SS.with BuildingApi.owner


unitSelection : SelectionSet UnitPlacement Api.Object.UnitPlacement
unitSelection =
    SS.succeed UnitPlacement
        |> SS.with UnitApi.id
        |> SS.with (UnitApi.position Coordinate.selection)
        |> SS.with UnitApi.playerNumber
        |> SS.with UnitApi.kind
        |> SS.with UnitApi.direction


saveMutation : SaveMode -> MapId -> Definition -> String -> SelectionSet () RootMutation
saveMutation mode mapType definition thumbnail =
    let
        mutation :
            (Mutation.CreateMapOptionalArguments -> Mutation.CreateMapOptionalArguments)
            -> Mutation.CreateMapRequiredArguments
            -> SelectionSet () Api.Object.NamedMap
            -> SelectionSet () RootMutation
        mutation =
            case mode of
                CreateMap ->
                    Mutation.createMap

                UpdateMap ->
                    Mutation.saveMap
    in
    mutation
        (\options -> { options | thumbnail = Optional.Present thumbnail })
        { mapType = mapType
        , definition = definitionInput definition
        }
        (SS.map (always ()) NamedApi.mapType)


positionInput : Coordinate -> Input.PositionInput
positionInput position =
    Input.buildPositionInput
        { x = position.x
        , y = position.y
        }


definitionInput : Definition -> Input.MapDefinitionInput
definitionInput definition =
    let
        optionalFields : Input.MapDefinitionInputOptionalFields -> Input.MapDefinitionInputOptionalFields
        optionalFields fields =
            { fields | matchMaking = Optional.Present definition.matchMaking }
    in
    Input.buildMapDefinitionInput
        { description = definition.description
        , releaseStatus = definition.releaseStatus
        , width = definition.width
        , height = definition.height
        , theme = definition.theme
        , features = List.map terrainInput definition.features
        , buildings = List.map buildingInput definition.buildings
        , units = List.map unitInput definition.units
        }
        optionalFields


terrainInput : TerrainFeature -> Input.TerrainPlacementInput
terrainInput feature =
    Input.buildTerrainPlacementInput
        { position = positionInput feature.position
        , terrain = Terrain.toApi feature.terrain
        }


buildingInput : BuildingPlacement -> Input.BuildingPlacementInput
buildingInput building =
    Input.buildBuildingPlacementInput
        { position = positionInput building.position
        , kind = building.kind
        }
        (\options ->
            { options
                | owner =
                    Maybe.map Optional.Present building.owner
                        |> Maybe.withDefault Optional.Absent
            }
        )


unitInput : UnitPlacement -> Input.UnitPlacementInput
unitInput unit =
    Input.buildUnitPlacementInput
        { id = unit.id
        , position = positionInput unit.position
        , playerNumber = unit.playerNumber
        , kind = unit.kind
        }
        (\optionals ->
            { optionals
                | direction =
                    Maybe.map Optional.Present unit.direction
                        |> Maybe.withDefault Optional.Null
            }
        )


name : MapId -> String
name kind =
    MapId.toString kind
