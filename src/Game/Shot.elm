module Game.Shot exposing
    ( Shot
    , selection
    , setAttackerHealth
    , setTargetHealth
    )

import Api.Enum.AmbushBonus exposing (AmbushBonus)
import Api.Enum.CombatKind exposing (CombatKind)
import Api.Object
import Api.Object.Shot as ShotApi
import Game.CombatHealth as CombatHealth exposing (CombatHealth)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Unit exposing (Unit)
import Graphql.SelectionSet as SS exposing (SelectionSet)


type alias Shot =
    { kind : CombatKind
    , origin : Coordinate
    , destination : Coordinate
    , attacker : Unit
    , target : Unit
    , damage : Int
    , flankBonus : Bool
    , ambushBonus : AmbushBonus
    , attackerHealth : CombatHealth
    , targetHealth : CombatHealth
    }


selection : SelectionSet Unit Api.Object.Unit -> SelectionSet Shot Api.Object.Shot
selection unit =
    SS.succeed Shot
        |> SS.with ShotApi.kind
        |> SS.with (ShotApi.origin Coordinate.selection)
        |> SS.with (ShotApi.destination Coordinate.selection)
        |> SS.with (ShotApi.attacker unit)
        |> SS.with (ShotApi.target unit)
        |> SS.with ShotApi.damage
        |> SS.with ShotApi.flankBonus
        |> SS.with ShotApi.ambushBonus
        |> SS.with (ShotApi.attackerHealth CombatHealth.selection)
        |> SS.with (ShotApi.targetHealth CombatHealth.selection)


setAttackerHealth : CombatHealth -> Shot -> Shot
setAttackerHealth attackerHealth shot =
    { shot | attackerHealth = attackerHealth }


setTargetHealth : CombatHealth -> Shot -> Shot
setTargetHealth targetHealth shot =
    { shot | targetHealth = targetHealth }
