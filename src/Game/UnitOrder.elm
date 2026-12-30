module Game.UnitOrder exposing
    ( Availability(..)
    , Choice
    , MenuOption(..)
    , Order(..)
    , all
    , assetName
    , available
    , blockedByFuel
    , canUse
    , enabledOptions
    , enabledOrders
    , image
    , isImplemented
    , isMoveOrHold
    , label
    , shortcut
    )

import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.UnitKind as Kind
import Game.Building as Building exposing (Building)
import Game.Map as Map exposing (Map)
import Game.Terrain as Terrain
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Location as Location
import Game.UnitResources as UnitResources exposing (UnitResources)


type Order
    = StandGround
    | HoldPosition
    | Move
    | AttackMove
    | IndirectFire
    | Sabotage
    | DigIn
    | Ambush


type MenuOption
    = OrderOption Order
    | CancelOption


type alias Choice =
    { order : Order
    , availability : Availability
    }


type Availability
    = Enabled
    | Disabled
    | NoMoveDestination
    | NoAttackDestination


enabledOrders : List Choice -> List Order
enabledOrders choices =
    choices
        |> List.filter (\choice -> choice.availability == Enabled)
        |> List.map .order


all : List Order
all =
    [ Move, AttackMove, Ambush, HoldPosition, IndirectFire, StandGround, DigIn, Sabotage ]


isMoveOrHold : Order -> Bool
isMoveOrHold order =
    List.member order [ Move, AttackMove, HoldPosition ]


enabledOptions : List Choice -> List MenuOption
enabledOptions choices =
    let
        orders : List MenuOption
        orders =
            List.map OrderOption (enabledOrders choices)
    in
    orders ++ [ CancelOption ]


available : List Building -> Unit -> List Order
available depots unit =
    if Unit.carrierId unit /= Nothing then
        []

    else
        case unit.kind of
            Kind.Infantry ->
                [ Move, AttackMove, Ambush, HoldPosition, StandGround, DigIn ]
                    ++ sabotageOrders depots unit

            Kind.Tank ->
                [ Move, AttackMove, Ambush, HoldPosition, StandGround ]
                    ++ sabotageOrders depots unit

            Kind.Truck ->
                [ Move, HoldPosition ]

            Kind.FieldGun ->
                [ Move, Ambush, HoldPosition, IndirectFire, StandGround ]


isImplemented : Order -> Bool
isImplemented order =
    case order of
        IndirectFire ->
            True

        AttackMove ->
            True

        Move ->
            True

        StandGround ->
            True

        Ambush ->
            True

        HoldPosition ->
            True

        Sabotage ->
            True

        DigIn ->
            True


label : Order -> String
label order =
    case order of
        StandGround ->
            "stand ground"

        HoldPosition ->
            "hold position"

        Move ->
            "move"

        AttackMove ->
            "attack move"

        IndirectFire ->
            "indirect fire"

        Sabotage ->
            "sabotage"

        DigIn ->
            "dig in"

        Ambush ->
            "ambush"


shortcut : Order -> String
shortcut order =
    case order of
        Move ->
            "m"

        HoldPosition ->
            "h"

        AttackMove ->
            "a"

        Ambush ->
            "b"

        StandGround ->
            "g"

        IndirectFire ->
            "i"

        DigIn ->
            "d"

        Sabotage ->
            "x"


assetName : Order -> String
assetName order =
    case order of
        StandGround ->
            "stand-ground"

        HoldPosition ->
            "hold-position"

        Move ->
            "move"

        AttackMove ->
            "attack-move"

        IndirectFire ->
            "indirect-fire"

        Sabotage ->
            "sabotage"

        DigIn ->
            "dig-in"

        Ambush ->
            "ambush"


blockedByFuel : Unit -> Order -> Bool
blockedByFuel unit order =
    let
        remaining : Maybe Int
        remaining =
            unit.resources
                |> Maybe.andThen .fuel
                |> Maybe.map .current
    in
    (order == Move) && (remaining == Just 0)


canAffordShot : Int -> Unit -> Bool
canAffordShot shotCost unit =
    let
        affordable : UnitResources -> Bool
        affordable resources =
            resources.supplies.current
                >= (resources.supplies.upkeepPerTurn
                        + unit.combatRules.readinessCost
                        + shotCost
                   )
    in
    Maybe.map affordable unit.resources
        |> Maybe.withDefault False


canUse : Map -> List Building -> Unit -> Order -> Bool
canUse map depots unit order =
    if blockedByFuel unit order then
        False

    else if order == Sabotage then
        let
            affordable : Bool
            affordable =
                unit.resources
                    |> Maybe.map
                        (\resources ->
                            resources.supplies.current >= resources.supplies.upkeepPerTurn
                        )
                    |> Maybe.withDefault False
        in
        List.member Sabotage (sabotageOrders depots unit) && affordable

    else if order == DigIn then
        let
            affordable : Bool
            affordable =
                unit.resources
                    |> Maybe.map
                        (\resources ->
                            resources.supplies.current >= resources.supplies.upkeepPerTurn + unit.combatRules.digInCost
                        )
                    |> Maybe.withDefault False
        in
        case unit.location of
            Location.OnMap position ->
                let
                    hasBuilding : Bool
                    hasBuilding =
                        List.any (\depot -> depot.position == position) depots
                in
                (unit.kind == Kind.Infantry)
                    && (unit.entrenchment == Entrenchment.Exposed)
                    && affordable
                    && not (Terrain.isRoad (Map.terrainAt map position))
                    && not hasBuilding

            Location.Aboard _ ->
                False

            Location.Dismounting _ ->
                False

    else if order == IndirectFire then
        (unit.kind == Kind.FieldGun)
            && Unit.onMap unit
            && canAffordShot unit.combatRules.indirectShotCost unit

    else if (order == Ambush) || (order == StandGround) then
        let
            eligibleLocation : Bool
            eligibleLocation =
                case unit.location of
                    Location.OnMap _ ->
                        True

                    Location.Dismounting _ ->
                        order == StandGround

                    Location.Aboard _ ->
                        False

            affordable : Bool
            affordable =
                unit.resources
                    |> Maybe.map
                        (\resources -> resources.supplies.current >= resources.supplies.upkeepPerTurn + unit.combatRules.readinessCost)
                    |> Maybe.withDefault False
        in
        (unit.direction /= Nothing) && eligibleLocation && affordable

    else if order == AttackMove then
        List.member unit.kind [ Kind.Infantry, Kind.Tank ]
            && Unit.onMap unit
            && canAffordShot unit.combatRules.shotCost unit

    else
        isImplemented order


sabotageOrders : List Building -> Unit -> List Order
sabotageOrders depots unit =
    case unit.location of
        Location.OnMap position ->
            let
                survivingDepot : Building -> Bool
                survivingDepot depot =
                    (depot.position == position) && not (Building.isDestroyed depot)

                eligible : Bool
                eligible =
                    List.member unit.kind [ Kind.Infantry, Kind.Tank ]
                        && List.any survivingDepot depots
            in
            if eligible then
                [ Sabotage ]

            else
                []

        _ ->
            []


image : Order -> String
image order =
    "assets/orders-anime-v1/" ++ assetName order ++ ".png"
