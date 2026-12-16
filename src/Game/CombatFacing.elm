module Game.CombatFacing exposing (CombatFacing, label, openingDirections, selection)

import Api.Enum.Direction exposing (Direction)
import Api.Object
import Api.Object.CombatFacing as FacingApi
import Game.Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Graphql.SelectionSet as SS exposing (SelectionSet)


type alias CombatFacing =
    { attackMove : Bool
    , directions : List Direction
    }


selection : SelectionSet CombatFacing Api.Object.CombatFacing
selection =
    SS.succeed CombatFacing
        |> SS.with FacingApi.attackMove
        |> SS.with FacingApi.directions


{-| An attack in place starts with the chosen final facing. A staircase
starts diagonally, and a single corner starts with a cardinal marker.
-}
openingDirections : List Coordinate -> Direction -> List Direction
openingDirections path finalFacing =
    case path of
        start :: first :: second :: third :: _ ->
            let
                forward : Maybe Direction
                forward =
                    Direction.between start first

                diagonal : Bool
                diagonal =
                    (abs (start.x - second.x) == 1)
                        && (abs (start.y - second.y) == 1)
                        && (forward == Direction.between second third)
            in
            if diagonal then
                List.filterMap identity [ forward, Direction.between first second ]

            else
                Maybe.map List.singleton forward |> Maybe.withDefault []

        start :: first :: _ ->
            Direction.between start first
                |> Maybe.map List.singleton
                |> Maybe.withDefault []

        [ _ ] ->
            [ finalFacing ]

        [] ->
            []


label : CombatFacing -> String
label facing =
    let
        action : String
        action =
            if facing.attackMove then
                "attack move facing "

            else
                "standing ground facing "
    in
    action ++ String.join " and " (List.map Direction.label facing.directions)
