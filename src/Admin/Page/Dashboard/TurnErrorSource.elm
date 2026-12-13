module Admin.Page.Dashboard.TurnErrorSource exposing
    ( TurnErrorSource
    , label
    , selection
    )

import Api.Object exposing (PlanningErrorRecord)
import Api.Object.PlanningErrorRecord as ReportApi
import Game.UnitId as UnitId exposing (UnitId)
import Graphql.SelectionSet as SS exposing (SelectionSet)


type TurnErrorSource
    = BrowserPlanning String
    | TurnResolution UnitId


selection : SelectionSet TurnErrorSource PlanningErrorRecord
selection =
    let
        decode :
            Maybe String
            -> Maybe String
            -> Result String TurnErrorSource
        decode clientVersion unitId =
            case ( clientVersion, unitId ) of
                ( Just version, Nothing ) ->
                    Ok (BrowserPlanning version)

                ( Nothing, Just id ) ->
                    UnitId.parse id |> Result.map TurnResolution

                _ ->
                    Err "a turn error requires exactly one of client version or unit id"
    in
    SS.succeed decode
        |> SS.with ReportApi.clientVersion
        |> SS.with ReportApi.unitId
        |> SS.mapOrFail identity


label : TurnErrorSource -> String
label source =
    case source of
        BrowserPlanning version ->
            "browser planning · client v" ++ version

        TurnResolution id ->
            "turn resolution · unit " ++ UnitId.toString id
