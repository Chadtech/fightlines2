module Game.Factory.Price exposing
    ( Price
    , costOf
    , selection
    )

import Api.Enum.UnitKind exposing (UnitKind)
import Api.Object
import Api.Object.FactoryPrice as PriceApi
import Game.Dollars as Dollars exposing (Dollars)
import Graphql.SelectionSet as SS exposing (SelectionSet)
import Util.List as ListUtil


type alias Price =
    { kind : UnitKind
    , cost : Dollars
    }


costOf : UnitKind -> List Price -> Maybe Dollars
costOf kind catalog =
    ListUtil.find (\price -> price.kind == kind) catalog
        |> Maybe.map .cost


selection : SelectionSet Price Api.Object.FactoryPrice
selection =
    SS.succeed Price
        |> SS.with PriceApi.kind
        |> SS.with (SS.map Dollars.fromInt PriceApi.cost)
