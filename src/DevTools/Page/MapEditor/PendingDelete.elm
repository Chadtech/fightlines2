module DevTools.Page.MapEditor.PendingDelete exposing
    ( DeleteRequestId
    , PendingDelete
    , generator
    )

import Api.Scalar exposing (MapId)
import Random



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type DeleteRequestId
    = DeleteRequestId Int


type alias PendingDelete =
    { mapType : MapId
    , requestId : DeleteRequestId
    , feedback : Maybe String
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


generator : MapId -> Random.Generator PendingDelete
generator mapType =
    let
        pending : Int -> PendingDelete
        pending value =
            { mapType = mapType
            , requestId = DeleteRequestId value
            , feedback = Nothing
            }
    in
    Random.int 0 Random.maxInt
        |> Random.map pending
