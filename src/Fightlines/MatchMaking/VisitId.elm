module Fightlines.MatchMaking.VisitId exposing
    ( VisitId
    , decoder
    , generator
    , toInt
    )

import Json.Decode as Decode exposing (Decoder)
import Random



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


{-| Identifies one frontend page visit so responses from earlier visits can be ignored.
-}
type VisitId
    = VisitId Int



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


generator : Random.Generator VisitId
generator =
    Random.map VisitId (Random.int 0 Random.maxInt)


decoder : Decoder VisitId
decoder =
    Decode.map VisitId Decode.int


toInt : VisitId -> Int
toInt (VisitId value) =
    value
