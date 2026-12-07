module Game.Factory.QueuedUnit exposing
    ( QueuedUnit
    , atFactory
    , findReady
    , isReady
    , selection
    )

import Api.Enum.UnitKind exposing (UnitKind)
import Api.Object
import Api.Object.FactoryUnit as UnitApi
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.UnitId as UnitId exposing (UnitId)
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Util.List as ListUtil


type alias QueuedUnit =
    { id : UnitId
    , factory : Coordinate
    , kind : UnitKind
    , turnsLeft : Int
    }


atFactory : Coordinate -> QueuedUnit -> Bool
atFactory position unit =
    unit.factory == position


isReady : QueuedUnit -> Bool
isReady unit =
    unit.turnsLeft == 0


findReady : Coordinate -> UnitId -> List QueuedUnit -> Maybe QueuedUnit
findReady position id =
    ListUtil.find
        (\unit -> (unit.id == id) && atFactory position unit && isReady unit)


selection : SelectionSet QueuedUnit Api.Object.FactoryUnit
selection =
    SS.succeed QueuedUnit
        |> SS.with (SS.mapOrFail UnitId.parse UnitApi.id)
        |> SS.with (UnitApi.factory Coordinate.selection)
        |> SS.with UnitApi.kind
        |> SS.with UnitApi.turnsLeft
