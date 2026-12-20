module Game.Movement exposing
    ( FuelBudget
    , InvariantViolation(..)
    , Option
    , Rule
    , TerrainCost
    , anyDestination
    , canAffordFuel
    , canStop
    , fuelForCargo
    , options
    , optionsAvoiding
    , planningOptions
    , planningRule
    , pointsLabel
    , preview
    , ruleFor
    , ruleSelection
    , start
    , supplyCost
    , tileLimit
    , trace
    )

import Api.Enum.UnitKind exposing (UnitKind)
import Api.Object
import Api.Object.MovementRule as MovementRuleApi
import Api.Object.TerrainMovementCost as MovementCostApi
import Dict exposing (Dict)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Map as Map exposing (Map)
import Game.Terrain as Terrain exposing (Terrain)
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Fuel as Fuel exposing (Fuel)
import Game.Unit.Supplies as Supplies exposing (Supplies)
import Game.UnitId exposing (UnitId)
import Game.UnitResources as UnitResources exposing (UnitResources)
import Graphql.SelectionSet as SS exposing (SelectionSet)
import InvariantCheck as IC exposing (InvariantCheck)
import Util.List as ListUtil


{-| The cost to enter a terrain square, as supplied by Rust's movement rules.
A movement point is a unit of the unit's travel budget: entering a square spends
that terrain's cost. For example, infantry has a budget of 2 movement points;
plain, hills, and forest each cost 1; mountains cost 2. Nonpositive entry costs
mean that terrain cannot be crossed.

The integers store twice the displayed value so half-point costs stay exact:
a plain cost of 1 is stored as 2, and a hill cost of 1.5 is stored as 3.

-}
type alias TerrainCost =
    { terrain : Terrain
    , cost : Int
    }


type alias Rule =
    { kind : UnitKind
    , budget : Int
    , terrainCosts : List TerrainCost
    , roadFuelPerTile : Int
    , roadFuelPerCargoSlot : Int
    }


type alias FuelBudget =
    { current : Int
    , ordinaryPerTile : Int
    , roadPerTile : Int
    }


type alias ResourceLimit =
    { tiles : Maybe Int
    , fuel : Maybe FuelBudget
    }


type alias Option =
    { destination : Coordinate
    , cost : Int
    , path : List Coordinate
    }


type SearchGoal
    = AllDestinations
    | ToDestination Coordinate
    | FirstMatching (Option -> Bool)


type InvariantViolation
    = RuleNotFound { unitId : UnitId, kind : UnitKind }


ruleSelection : SelectionSet Rule Api.Object.MovementRule
ruleSelection =
    let
        terrainCostSelection : SelectionSet TerrainCost Api.Object.TerrainMovementCost
        terrainCostSelection =
            SS.succeed TerrainCost
                |> SS.with (SS.map Terrain.fromApi MovementCostApi.terrain)
                |> SS.with MovementCostApi.cost
    in
    SS.succeed Rule
        |> SS.with MovementRuleApi.kind
        |> SS.with MovementRuleApi.budget
        |> SS.with (MovementRuleApi.terrainCosts terrainCostSelection)
        |> SS.with MovementRuleApi.roadFuelPerTile
        |> SS.with MovementRuleApi.roadFuelPerCargoSlot


pointsLabel : Int -> String
pointsLabel points =
    String.fromInt (points // 2)
        ++ (if modBy 2 points == 0 then
                ""

            else
                ".5"
           )


options : List Coordinate -> List Rule -> Map -> List Unit -> Unit -> List Option
options reserved rules map units unit =
    optionsAvoiding [] rules map units unit
        |> List.filter (canStop reserved units unit)


optionsAvoiding :
    List Coordinate
    -> List Rule
    -> Map
    -> List Unit
    -> Unit
    -> List Option
optionsAvoiding blocked rules map units unit =
    case ruleFor unit.kind rules of
        Just rule ->
            affordableRoutes AllDestinations blocked rule map units unit

        Nothing ->
            []


{-| Planning requires a rule for the selected unit's kind. A valid rule can
still yield no legal routes.
-}
planningOptions :
    List Rule
    -> Map
    -> List Unit
    -> Unit
    -> InvariantCheck InvariantViolation (List Option)
planningOptions rules map units unit =
    case planningRule rules unit of
        Ok rule ->
            IC.happy
                (affordableRoutes AllDestinations [] rule map units unit)

        Err violation ->
            IC.violated violation []


{-| Check for an affordable stop away from the origin.
An unavailable square may still be crossed to reach a legal one.
-}
anyDestination :
    (Option -> Bool)
    -> Rule
    -> Map
    -> List Unit
    -> Unit
    -> Bool
anyDestination accepts rule map units unit =
    affordableRoutes (FirstMatching accepts) [] rule map units unit
        |> List.isEmpty
        |> not


planningRule : List Rule -> Unit -> Result InvariantViolation Rule
planningRule rules unit =
    case ruleFor unit.kind rules of
        Just rule ->
            Ok rule

        Nothing ->
            Err (RuleNotFound { unitId = unit.id, kind = unit.kind })


ruleFor : UnitKind -> List Rule -> Maybe Rule
ruleFor kind =
    ListUtil.find (\rule -> rule.kind == kind)


affordableRoutes :
    SearchGoal
    -> List Coordinate
    -> Rule
    -> Map
    -> List Unit
    -> Unit
    -> List Option
affordableRoutes goal blocked rule map units unit =
    case Unit.physicalPosition units unit of
        Just origin ->
            let
                limit : ResourceLimit
                limit =
                    resourceLimit rule units unit
            in
            search goal
                limit
                unit
                rule
                map
                blocked
                [ start origin ]
                (Dict.singleton (searchKey limit map unit (start origin)) 0)
                []
                |> List.filter (\option -> option.destination /= origin)
                |> List.foldl (cheapestDestination limit map) Dict.empty
                |> Dict.values

        Nothing ->
            []


{-| An upper bound using the cheapest exported fuel entry cost. Actual paths
also track fuel and terrain supply expenditure independently.
-}
tileLimit : List Rule -> List Unit -> Unit -> Maybe Int
tileLimit rules units unit =
    ruleFor unit.kind rules
        |> Maybe.andThen (\rule -> (resourceLimit rule units unit).tiles)


{-| Use the cargo at departure. Pickups and unloads at the end
of a route do not change the trip's fuel cost.
-}
fuelForCargo : Rule -> Int -> Fuel -> FuelBudget
fuelForCargo rule occupied fuel =
    { current = fuel.current
    , ordinaryPerTile =
        fuel.movementPerTile + occupied * fuel.movementPerCargoSlot
    , roadPerTile =
        rule.roadFuelPerTile + occupied * rule.roadFuelPerCargoSlot
    }


resourceLimit : Rule -> List Unit -> Unit -> ResourceLimit
resourceLimit rule units unit =
    let
        supplyLimit : Maybe Int
        supplyLimit =
            unit.resources |> Maybe.andThen (.supplies >> Unit.supplyMovementLimit)

        fuelBudget : Maybe FuelBudget
        fuelBudget =
            unit.resources
                |> Maybe.andThen .fuel
                |> Maybe.map (fuelForCargo rule (Unit.occupiedCargoSlots units unit))

        fuelLimit : Maybe Int
        fuelLimit =
            fuelBudget |> Maybe.map (\fuel -> fuel.current // max 1 (min fuel.ordinaryPerTile fuel.roadPerTile))

        tiles : Maybe Int
        tiles =
            if Unit.carrierId unit /= Nothing then
                Just (min 1 (Maybe.withDefault 1 supplyLimit))

            else
                case ( fuelLimit, supplyLimit ) of
                    ( Just fuel, Just supplies ) ->
                        Just (min fuel supplies)

                    ( Just fuel, Nothing ) ->
                        Just fuel

                    ( Nothing, supplies ) ->
                        supplies
    in
    { tiles = tiles, fuel = fuelBudget }


fuelCost : ResourceLimit -> Map -> List Coordinate -> Int
fuelCost limit map path =
    let
        entry : FuelBudget -> Coordinate -> Int
        entry fuel position =
            if Terrain.isRoad (Map.terrainAt map position) then
                fuel.roadPerTile

            else
                fuel.ordinaryPerTile
    in
    limit.fuel
        |> Maybe.map (\fuel -> List.drop 1 path |> List.map (entry fuel) |> List.sum)
        |> Maybe.withDefault 0


canAffordFuel :
    List Rule
    -> Map
    -> List Unit
    -> Unit
    -> List Coordinate
    -> Bool
canAffordFuel rules map units unit path =
    case ruleFor unit.kind rules of
        Just rule ->
            not (exceedsFuel (resourceLimit rule units unit) map path)

        Nothing ->
            List.length path <= 1


exceedsFuel : ResourceLimit -> Map -> List Coordinate -> Bool
exceedsFuel limit map path =
    limit.fuel
        |> Maybe.map (\fuel -> fuelCost limit map path > fuel.current)
        |> Maybe.withDefault False


cheapestDestination : ResourceLimit -> Map -> Option -> Dict ( Int, Int ) Option -> Dict ( Int, Int ) Option
cheapestDestination limit map option best =
    case Dict.get (key option.destination) best of
        Just previous ->
            let
                previousIsBetter : Bool
                previousIsBetter =
                    previous.cost
                        < option.cost
                        || (previous.cost == option.cost && ( fuelCost limit map previous.path, List.length previous.path ) <= ( fuelCost limit map option.path, List.length option.path ))
            in
            if previousIsBetter then
                best

            else
                Dict.insert (key option.destination) option best

        Nothing ->
            Dict.insert (key option.destination) option best


searchKey : ResourceLimit -> Map -> Unit -> Option -> ( ( Int, Int ), ( Int, Int ) )
searchKey limit map unit option =
    ( key option.destination
    , ( fuelCost limit map option.path
      , unit.resources |> Maybe.map (\resources -> supplyCost map resources.supplies option.path) |> Maybe.withDefault 0
      )
    )


key : Coordinate -> ( Int, Int )
key position =
    ( position.x, position.y )


neighbors : Coordinate -> List Coordinate
neighbors position =
    [ { x = position.x, y = position.y - 1 }
    , { x = position.x - 1, y = position.y }
    , { x = position.x + 1, y = position.y }
    , { x = position.x, y = position.y + 1 }
    ]


{-| Search affordable routes. Keys include position, fuel spent, and supply expenditure.
Units without fuel use zero for the fuel component.
Keeping distinct resource expenditures preserves affordable road detours.
Costs are stored in half movement points, independently of fuel.
-}
search :
    SearchGoal
    -> ResourceLimit
    -> Unit
    -> Rule
    -> Map
    -> List Coordinate
    -> List Option
    -> Dict ( ( Int, Int ), ( Int, Int ) ) Int
    -> List Option
    -> List Option
search goal limit unit rule map blocked frontier costs reached =
    case List.sortBy .cost frontier of
        [] ->
            List.reverse reached

        current :: remaining ->
            if Dict.get (searchKey limit map unit current) costs /= Just current.cost then
                search
                    goal
                    limit
                    unit
                    rule
                    map
                    blocked
                    remaining
                    costs
                    reached

            else if matchesDestination goal current then
                [ current ]

            else if targetCostSettled goal reached current then
                List.reverse reached

            else
                let
                    -- The accumulator pairs pending routes with their best movement costs.
                    -- Dict keys are ((x, y), (fuel spent, supplies spent)); keeping
                    -- resource usage separate preserves routes that remain affordable.
                    visit :
                        Coordinate
                        -> ( List Option, Dict ( ( Int, Int ), ( Int, Int ) ) Int )
                        -> ( List Option, Dict ( ( Int, Int ), ( Int, Int ) ) Int )
                    visit position ( pending, best ) =
                        let
                            leftOfMap : Bool
                            leftOfMap =
                                position.x < 0

                            aboveMap : Bool
                            aboveMap =
                                position.y < 0

                            rightOfMap : Bool
                            rightOfMap =
                                position.x >= map.width

                            belowMap : Bool
                            belowMap =
                                position.y >= map.height

                            outsideMap : Bool
                            outsideMap =
                                leftOfMap || aboveMap || rightOfMap || belowMap

                            alreadyInPath : Bool
                            alreadyInPath =
                                List.member position blocked
                        in
                        if outsideMap || alreadyInPath then
                            ( pending, best )

                        else
                            case
                                rule.terrainCosts
                                    |> ListUtil.find (\entry -> entry.terrain == Map.terrainAt map position)
                            of
                                Nothing ->
                                    ( pending, best )

                                Just entry ->
                                    let
                                        cost : Int
                                        cost =
                                            current.cost + entry.cost

                                        impassableTerrain : Bool
                                        impassableTerrain =
                                            entry.cost <= 0

                                        exceedsBudget : Bool
                                        exceedsBudget =
                                            cost > rule.budget

                                        candidate : Option
                                        candidate =
                                            { destination = position, cost = cost, path = current.path ++ [ position ] }

                                        exceedsSupplies : Bool
                                        exceedsSupplies =
                                            unit.resources
                                                |> Maybe.map
                                                    (\resources ->
                                                        supplyCost
                                                            map
                                                            resources.supplies
                                                            candidate.path
                                                            > max
                                                                0
                                                                (resources.supplies.current - resources.supplies.upkeepPerTurn)
                                                    )
                                                |> Maybe.withDefault False

                                        exceedsResources : Bool
                                        exceedsResources =
                                            (limit.tiles
                                                |> Maybe.map (\available -> List.length candidate.path - 1 > available)
                                                |> Maybe.withDefault False
                                            )
                                                || exceedsSupplies
                                                || exceedsFuel limit map candidate.path

                                        alreadyReachedAtLowerOrEqualCost : Bool
                                        alreadyReachedAtLowerOrEqualCost =
                                            Dict.get (searchKey limit map unit candidate) best
                                                |> Maybe.map (\previous -> previous <= cost)
                                                |> Maybe.withDefault False
                                    in
                                    if
                                        impassableTerrain
                                            || exceedsBudget
                                            || exceedsResources
                                            || alreadyReachedAtLowerOrEqualCost
                                    then
                                        ( pending, best )

                                    else
                                        ( candidate :: pending
                                        , Dict.insert (searchKey limit map unit candidate) cost best
                                        )

                    ( next, nextCosts ) =
                        List.foldl visit ( remaining, costs ) (neighbors current.destination)
                in
                search
                    goal
                    limit
                    unit
                    rule
                    map
                    blocked
                    next
                    nextCosts
                    (recordReached goal current reached)


matchesDestination : SearchGoal -> Option -> Bool
matchesDestination goal current =
    case goal of
        FirstMatching accepts ->
            (List.head current.path /= Just current.destination)
                && accepts current

        _ ->
            False


{-| Positive entry costs make the frontier's movement cost a lower bound.
Finish the entire winning cost layer: another resource state may reach the
same destination at equal cost with fewer tiles. Keeping the existing stable
frontier order also preserves the first route when cost and length both tie.
-}
targetCostSettled : SearchGoal -> List Option -> Option -> Bool
targetCostSettled goal reached current =
    case ( goal, reached ) of
        ( ToDestination _, best :: _ ) ->
            current.cost > best.cost

        _ ->
            False


recordReached : SearchGoal -> Option -> List Option -> List Option
recordReached goal current reached =
    case goal of
        AllDestinations ->
            current :: reached

        FirstMatching _ ->
            reached

        ToDestination destination ->
            if current.destination == destination then
                current :: reached

            else
                reached


start : Coordinate -> Option
start position =
    { destination = position
    , cost = 0
    , path = [ position ]
    }


trace : List Rule -> Map -> List Unit -> Unit -> Option -> Coordinate -> Maybe Option
trace rules map units unit current destination =
    let
        costAt : Rule -> Coordinate -> Maybe Int
        costAt movementRule position =
            movementRule.terrainCosts
                |> ListUtil.find (\entry -> entry.terrain == Map.terrainAt map position)
                |> Maybe.map .cost

        prefix : List Coordinate
        prefix =
            takeThrough destination current.path
    in
    case ruleFor unit.kind rules of
        Nothing ->
            Nothing

        Just movementRule ->
            if List.member destination current.path then
                Just
                    { destination = destination
                    , cost = List.drop 1 prefix |> List.filterMap (costAt movementRule) |> List.sum
                    , path = prefix
                    }

            else
                let
                    remainingRule : Rule
                    remainingRule =
                        { movementRule | budget = movementRule.budget - current.cost }

                    remainingUnit : Unit
                    remainingUnit =
                        unit
                            |> Unit.mapResources (remainingResources (resourceLimit movementRule units unit) map current)
                            |> Unit.setOnMap current.destination

                    extendPath : Option -> Option
                    extendPath extension =
                        { destination = destination
                        , cost = current.cost + extension.cost
                        , path = current.path ++ List.drop 1 extension.path
                        }
                in
                -- Fill mouse-event gaps from the current tip, keeping every traced
                -- square. Never silently replace the prefix with a cheaper route.
                affordableRoutes
                    (ToDestination destination)
                    current.path
                    remainingRule
                    map
                    units
                    remainingUnit
                    |> ListUtil.find (\option -> option.destination == destination)
                    |> Maybe.map extendPath
                    |> Maybe.andThen (withinResources (resourceLimit movementRule units unit) map)


supplyCost : Map -> Supplies -> List Coordinate -> Int
supplyCost map supplies path =
    let
        entryCost : Coordinate -> Int
        entryCost position =
            case Map.terrainAt map position of
                Terrain.Hills ->
                    supplies.movementPerTile + supplies.roughTerrainSurcharge

                Terrain.Forest ->
                    supplies.movementPerTile + supplies.roughTerrainSurcharge

                Terrain.Mountains ->
                    supplies.movementPerTile + supplies.roughTerrainSurcharge

                _ ->
                    supplies.movementPerTile
    in
    path
        |> List.drop 1
        |> List.map entryCost
        |> List.sum


remainingResources : ResourceLimit -> Map -> Option -> UnitResources -> UnitResources
remainingResources limit map current resources =
    let
        supplies : Supplies
        supplies =
            resources.supplies

        remainingFuel : Fuel -> Fuel
        remainingFuel fuel =
            Fuel.setCurrent (fuel.current - fuelCost limit map current.path) fuel
    in
    (resources
        |> UnitResources.setFuel
            (Maybe.map remainingFuel resources.fuel)
    )
        |> UnitResources.setSupplies
            (Supplies.setCurrent
                (supplies.current - supplyCost map supplies current.path)
                supplies
            )


takeThrough : Coordinate -> List Coordinate -> List Coordinate
takeThrough destination path =
    case path of
        [] ->
            []

        position :: rest ->
            if position == destination then
                [ position ]

            else
                position :: takeThrough destination rest


canStop : List Coordinate -> List Unit -> Unit -> Option -> Bool
canStop reserved units mover option =
    let
        occupied : Bool
        occupied =
            List.any (\unit -> Unit.mapPosition unit == Just option.destination) units

        canLoad : Bool
        canLoad =
            Unit.loadingTarget units mover option.destination /= Nothing

        reservedDestination : Bool
        reservedDestination =
            List.member option.destination reserved
    in
    option.cost > 0 && not reservedDestination && (not occupied || canLoad)


preview : List Rule -> Map -> List Unit -> Unit -> Option -> Coordinate -> Maybe Option
preview rules map units unit current destination =
    case trace rules map units unit current destination of
        Just path ->
            Just path

        Nothing ->
            Unit.physicalPosition units unit
                |> Maybe.andThen (\origin -> trace rules map units unit (start origin) destination)


withinResources : ResourceLimit -> Map -> Option -> Maybe Option
withinResources limit map option =
    let
        exceedsLimit : Bool
        exceedsLimit =
            limit.tiles
                |> Maybe.map (\available -> List.length option.path - 1 > available)
                |> Maybe.withDefault False
    in
    if exceedsLimit || exceedsFuel limit map option.path then
        Nothing

    else
        Just option
