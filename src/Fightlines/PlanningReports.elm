module Fightlines.PlanningReports exposing
    ( PlanningReport
    , PlanningReports
    , hasPending
    , init
    , nextTurn
    , record
    , takeBatch
    )

import Game.OrderPlanning exposing (InvariantViolation)
import Time



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias PlanningReports =
    { seen : List InvariantViolation
    , pending : List PlanningReport
    , nextSendAt : Maybe Time.Posix
    }


type alias PlanningReport =
    { turnNumber : Int
    , violation : InvariantViolation
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


init : PlanningReports
init =
    { seen = []
    , pending = []
    , nextSendAt = Nothing
    }


nextTurn : PlanningReports -> PlanningReports
nextTurn reports =
    { reports | seen = [] }


{-| Return a new state for the first occurrence of each failure in a turn.
Once the outgoing queue is full, the caller can still record a local error.
-}
record :
    Int
    -> InvariantViolation
    -> PlanningReports
    -> Maybe PlanningReports
record turnNumber failure reports =
    if List.member failure reports.seen then
        Nothing

    else
        let
            pending : List PlanningReport
            pending =
                if List.length reports.pending < 8 then
                    { turnNumber = turnNumber, violation = failure }
                        :: reports.pending

                else
                    reports.pending
        in
        Just
            { reports
                | seen = failure :: reports.seen
                , pending = pending
            }


hasPending : PlanningReports -> Bool
hasPending reports =
    not (List.isEmpty reports.pending)


takeBatch :
    Time.Posix
    -> PlanningReports
    -> Maybe { entries : List PlanningReport, remaining : PlanningReports }
takeBatch now reports =
    let
        millis : Int
        millis =
            Time.posixToMillis now

        coolingDown : Bool
        coolingDown =
            reports.nextSendAt
                |> Maybe.map (\deadline -> millis < Time.posixToMillis deadline)
                |> Maybe.withDefault False
    in
    if not coolingDown && hasPending reports then
        Just
            { entries = List.reverse reports.pending
            , remaining =
                { reports
                    | pending = []
                    , nextSendAt = Just (Time.millisToPosix (millis + 60000))
                }
            }

    else
        Nothing
