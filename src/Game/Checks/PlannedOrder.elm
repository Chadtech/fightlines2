port module Game.Checks.PlannedOrder exposing (main)

import Api.Enum.Direction as Direction
import Api.Enum.ResourceKind as ResourceKind
import Api.InputObject
    exposing
        ( FactoryCargoInput
        , UnitOrderInput
        )
import Game.AcceptedUnitOrder as AcceptedUnitOrder
import Game.Coordinate exposing (Coordinate)
import Game.PlannedOrder as PlannedOrder exposing (Action(..), PlannedOrder)
import Game.UnitId as UnitId exposing (UnitId)
import Graphql.Document
import Graphql.OptionalArgument exposing (OptionalArgument(..))
import Json.Decode as Decode
import Platform


port results : List String -> Cmd msg


main : Program () () Never
main =
    Platform.worker
        { init = \_ -> ( (), results checks )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


checks : List String
checks =
    case ( UnitId.parse "1", UnitId.parse "2" ) of
        ( Ok unitId, Ok passengerId ) ->
            orderChecks unitId passengerId
                ++ stationaryAttackChecks
                ++ mixedPickupChecks passengerId

        _ ->
            [ "could not construct order fixture IDs" ]


orderChecks : UnitId -> UnitId -> List String
orderChecks unitId passengerId =
    let
        hold : PlannedOrder
        hold =
            { unitId = unitId, action = Hold { x = 1, y = 1 } }

        diggingIn : PlannedOrder
        diggingIn =
            { unitId = unitId, action = DigIn { x = 1, y = 1 } }

        sabotaging : PlannedOrder
        sabotaging =
            { unitId = unitId, action = Sabotage { x = 1, y = 1 } }

        standingGround : PlannedOrder
        standingGround =
            { unitId = unitId, action = StandGround { position = { x = 1, y = 1 }, direction = Direction.West } }

        ambush : PlannedOrder
        ambush =
            { unitId = unitId
            , action =
                Ambush
                    { position = { x = 1, y = 1 }
                    , direction = Direction.East
                    }
            }

        move : PlannedOrder
        move =
            { unitId = unitId
            , action =
                Move
                    { move = { path = [ { x = 1, y = 1 }, { x = 2, y = 1 } ], destination = { x = 2, y = 1 }, cost = 2 }
                    , unloads = [ { unitId = passengerId, destination = { x = 2, y = 2 } } ]
                    }
            }

        attackMove : PlannedOrder
        attackMove =
            { unitId = unitId, action = AttackMove { move = { path = [ { x = 1, y = 1 }, { x = 2, y = 1 } ], destination = { x = 2, y = 1 }, cost = 2 }, direction = Direction.North } }

        stationaryUnload : PlannedOrder
        stationaryUnload =
            { unitId = unitId
            , action =
                Unload
                    { position = { x = 1, y = 1 }
                    , unloads = [ { unitId = passengerId, destination = { x = 1, y = 2 } } ]
                    }
            }

        freight : PlannedOrder
        freight =
            { unitId = unitId
            , action =
                SupplyTransfer
                    { route =
                        [ { x = 1
                          , y = 1
                          }
                        , { x = 2
                          , y = 1
                          }
                        ]
                    , destination =
                        { x = 2
                        , y = 1
                        }
                    , handling =
                        PlannedOrder.UnloadingCrates
                            [ { cargoIndex = 1
                              , destination =
                                    { x = 2
                                    , y = 0
                                    }
                              }
                            ]
                            Nothing
                    , passengers =
                        [ { unitId = passengerId
                          , destination =
                                { x = 2
                                , y = 2
                                }
                          }
                        ]
                    }
            }

        pickupInput : UnitOrderInput
        pickupInput =
            PlannedOrder.toInput
                { unitId = unitId
                , action =
                    SupplyTransfer
                        { route = [ { x = 1, y = 1 }, { x = 2, y = 1 } ]
                        , destination = { x = 2, y = 1 }
                        , handling =
                            PlannedOrder.PickingUpGroundFreight
                                ResourceKind.Fuel
                                Nothing
                        , passengers = []
                        }
                }

        indirectInput : UnitOrderInput
        indirectInput =
            PlannedOrder.toInput
                { unitId = unitId
                , action =
                    IndirectFire
                        { position =
                            { x = 1
                            , y = 1
                            }
                        , target =
                            { x = 8
                            , y = 9
                            }
                        }
                }
    in
    List.concat
        [ expect "sabotage serializes an exclusive stationary action"
            ((PlannedOrder.toInput sabotaging).sabotage
                == Present True
                && (PlannedOrder.toInput sabotaging).digIn
                == Present False
                && (PlannedOrder.toInput sabotaging).ambush
                == Present False
                && (PlannedOrder.toInput sabotaging).attackMove
                == Present False
                && (PlannedOrder.toInput sabotaging).indirectFire
                == Absent
                && PlannedOrder.path sabotaging
                == [ { x = 1, y = 1 } ]
                && not (PlannedOrder.isMoving sabotaging)
                && List.isEmpty (PlannedOrder.unloads sabotaging)
            )
        , expect "ground pickup serializes its resource without requesting depot loads"
            (pickupInput.pickupGroundFreight
                == Present ResourceKind.Fuel
                && pickupInput.loadCrates
                == Present 0
                && pickupInput.refineryFuel
                == Absent
                && pickupInput.crateUnloads
                == Present []
            )
        , expect "ground pickup cannot accompany a freight exit"
            (PlannedOrder.supplyHandling
                (Just ResourceKind.Fuel)
                (PlannedOrder.crateUnloads freight)
                (Just (PlannedOrder.LoadingCrates 1))
                == Nothing
            )
        , expect "digging serializes an exclusive stationary action"
            ((PlannedOrder.toInput diggingIn).digIn
                == Present True
                && (PlannedOrder.toInput diggingIn).ambush
                == Present False
                && (PlannedOrder.toInput diggingIn).path
                == [ { x = 1, y = 1 } ]
                && not (PlannedOrder.isMoving diggingIn)
            )
        , expect "supply runs preserve movement, passenger exits, and original crate slots in submission"
            (PlannedOrder.toInput freight
                == { pickupGroundFreight = Absent
                   , factoryCargo = Absent
                   , loadCrates = Present 0
                   , refineryFuel = Absent
                   , crateUnloads =
                        Present
                            [ { cargoIndex = 1
                              , destination =
                                    { x = 2
                                    , y = 0
                                    }
                              }
                            ]
                   , attackMove = Present False
                   , digIn = Present False
                   , sabotage = Present False
                   , standGround = Present False
                   , ambush = Present False
                   , unitId = UnitId.toString unitId
                   , path =
                        [ { x = 1
                          , y = 1
                          }
                        , { x = 2
                          , y = 1
                          }
                        ]
                   , indirectFire = Absent
                   , direction = Absent
                   , unloads =
                        Present
                            [ { unitId = UnitId.toString passengerId
                              , destination =
                                    { x = 2
                                    , y = 2
                                    }
                              }
                            ]
                   }
                && PlannedOrder.isMoving freight
            )
        , expect "indirect fire serializes a stationary route and a separate target"
            ((indirectInput.path == [ { x = 1, y = 1 } ])
                && (indirectInput.indirectFire == Present { x = 8, y = 9 })
                && (indirectInput.direction == Absent)
                && (indirectInput.ambush == Present False)
            )
        , expect "attack move preserves its route and sends its chosen final facing without unloading"
            (PlannedOrder.toInput attackMove
                == { pickupGroundFreight = Absent
                   , factoryCargo = Absent
                   , loadCrates = Present 0
                   , refineryFuel = Absent
                   , crateUnloads = Present []
                   , attackMove = Present True
                   , digIn = Present False
                   , sabotage = Present False
                   , standGround = Present False
                   , ambush = Present False
                   , unitId = UnitId.toString unitId
                   , path =
                        [ { x = 1
                          , y = 1
                          }
                        , { x = 2
                          , y = 1
                          }
                        ]
                   , indirectFire = Absent
                   , direction = Present Direction.North
                   , unloads = Present []
                   }
                && PlannedOrder.isMoving attackMove
                && PlannedOrder.unloads attackMove
                == []
            )
        , expect "stand ground submits chosen facing and defensive readiness without combat, movement, or cargo"
            (PlannedOrder.toInput standingGround
                == { unitId = UnitId.toString unitId
                   , path = [ { x = 1, y = 1 } ]
                   , indirectFire = Absent
                   , direction = Present Direction.West
                   , digIn = Present False
                   , sabotage = Present False
                   , standGround = Present True
                   , ambush = Present False
                   , attackMove = Present False
                   , unloads = Present []
                   , loadCrates = Present 0
                   , refineryFuel = Absent
                   , pickupGroundFreight = Absent
                   , factoryCargo = Absent
                   , crateUnloads = Present []
                   }
                && not (PlannedOrder.isMoving standingGround)
            )
        , expect "ambush submission must carry combat readiness and chosen facing without movement"
            (PlannedOrder.toInput ambush
                == { pickupGroundFreight = Absent
                   , factoryCargo = Absent
                   , loadCrates = Present 0
                   , refineryFuel = Absent
                   , crateUnloads = Present []
                   , attackMove = Present False
                   , digIn = Present False
                   , sabotage = Present False
                   , standGround = Present False
                   , ambush = Present True
                   , unitId = UnitId.toString unitId
                   , path =
                        [ { x = 1
                          , y = 1
                          }
                        ]
                   , indirectFire = Absent
                   , direction = Present Direction.East
                   , unloads = Present []
                   }
                && not (PlannedOrder.isMoving ambush)
            )
        , expect "hold submission must have one coordinate and no rotation or unloads"
            (PlannedOrder.toInput hold
                == { pickupGroundFreight = Absent
                   , factoryCargo = Absent
                   , loadCrates = Present 0
                   , refineryFuel = Absent
                   , crateUnloads = Present []
                   , attackMove = Present False
                   , digIn = Present False
                   , sabotage = Present False
                   , standGround = Present False
                   , ambush = Present False
                   , unitId = UnitId.toString unitId
                   , path =
                        [ { x = 1
                          , y = 1
                          }
                        ]
                   , indirectFire = Absent
                   , direction = Absent
                   , unloads = Present []
                   }
            )
        , expect "move submission must preserve the route and passenger exit without adding rotation"
            (PlannedOrder.toInput move
                == { pickupGroundFreight = Absent
                   , factoryCargo = Absent
                   , loadCrates = Present 0
                   , refineryFuel = Absent
                   , crateUnloads = Present []
                   , attackMove = Present False
                   , digIn = Present False
                   , sabotage = Present False
                   , standGround = Present False
                   , ambush = Present False
                   , unitId = UnitId.toString unitId
                   , path =
                        [ { x = 1
                          , y = 1
                          }
                        , { x = 2
                          , y = 1
                          }
                        ]
                   , indirectFire = Absent
                   , direction = Absent
                   , unloads =
                        Present
                            [ { unitId = UnitId.toString passengerId
                              , destination =
                                    { x = 2
                                    , y = 2
                                    }
                              }
                            ]
                   }
            )
        , expect "only a traversed move may consume a boarding berth or count as a moving receiver"
            (not (PlannedOrder.isMoving hold) && not (PlannedOrder.isMoving ambush) && PlannedOrder.isMoving move && not (PlannedOrder.isMoving stationaryUnload))
        , expect "stationary trucks must retain their unload choices"
            (PlannedOrder.toInput stationaryUnload
                == { pickupGroundFreight = Absent
                   , factoryCargo = Absent
                   , loadCrates = Present 0
                   , refineryFuel = Absent
                   , crateUnloads = Present []
                   , attackMove = Present False
                   , digIn = Present False
                   , sabotage = Present False
                   , standGround = Present False
                   , ambush = Present False
                   , unitId = UnitId.toString unitId
                   , path =
                        [ { x = 1
                          , y = 1
                          }
                        ]
                   , indirectFire = Absent
                   , direction = Absent
                   , unloads =
                        Present
                            [ { unitId = UnitId.toString passengerId
                              , destination =
                                    { x = 1
                                    , y = 2
                                    }
                              }
                            ]
                   }
            )
        , expect "reservations must use the order destination and transport unload exits"
            (PlannedOrder.destination move == { x = 2, y = 1 } && PlannedOrder.destination ambush == { x = 1, y = 1 } && PlannedOrder.destination stationaryUnload == { x = 1, y = 1 } && PlannedOrder.unloads hold == [] && PlannedOrder.unloads ambush == [] && List.length (PlannedOrder.unloads move) == 1)
        ]


stationaryAttackChecks : List String
stationaryAttackChecks =
    let
        submitted : String
        submitted =
            """
            {"data":{
                "unitId":"1","kind":"ATTACK_MOVE","path":[{"x":2,"y":3}],
                "movementCost":0,"direction":"WEST","target":null,
                "unloads":[],"crateUnloads":[],"loadCrates":0,
                "pickupGroundFreight":null,"refineryFuel":null,"factoryCargo":null
            }}
            """

        decoder : Decode.Decoder PlannedOrder
        decoder =
            Graphql.Document.decoder AcceptedUnitOrder.selection

        position : Coordinate
        position =
            { x = 2, y = 3 }
    in
    case Decode.decodeString decoder submitted of
        Err error ->
            [ Decode.errorToString error ]

        Ok order ->
            let
                input : UnitOrderInput
                input =
                    PlannedOrder.toInput order
            in
            expect "a stationary attack does not count as a departure after refresh"
                (not (PlannedOrder.isMoving order)
                    && (PlannedOrder.destination order == position)
                )
                ++ expect "a stationary attack keeps its facing and single-square path on resubmission"
                    ((input.attackMove == Present True)
                        && (input.direction == Present Direction.West)
                        && (input.path == [ position ])
                    )


mixedPickupChecks : UnitId -> List String
mixedPickupChecks passengerId =
    let
        withCrate : Maybe Int -> String
        withCrate reservation =
            let
                fuel : String
                fuel =
                    reservation
                        |> Maybe.map String.fromInt
                        |> Maybe.withDefault "null"
            in
            """
            {"data":{
                "unitId":"1","kind":"MOVE",
                "path":[{"x":1,"y":1},{"x":2,"y":1}],
                "movementCost":2,"direction":null,"target":null,
                "unloads":[],"crateUnloads":[],
                "pickupGroundFreight":"SUPPLY","loadCrates":1,
                "refineryFuel":""" ++ fuel ++ """,
                "factoryCargo":null
            }}
            """

        factory : String
        factory =
            """
            {"data":{
                "unitId":"1","kind":"HOLD","path":[{"x":1,"y":1}],
                "movementCost":0,"direction":null,"target":null,
                "unloads":[],"crateUnloads":[],
                "pickupGroundFreight":"FUEL","loadCrates":0,
                "refineryFuel":null,
                "factoryCargo":{"crates":0,"passengers":["2"]}
            }}
            """

        decoder : Decode.Decoder PlannedOrder
        decoder =
            Graphql.Document.decoder AcceptedUnitOrder.selection

        check :
            String
            -> (PlannedOrder -> UnitOrderInput -> List String)
            -> List String
        check fixture checkInput =
            case Decode.decodeString decoder fixture of
                Err error ->
                    [ Decode.errorToString error ]

                Ok order ->
                    case order.action of
                        SupplyTransfer plan ->
                            expect "mixed pickup reserves both berths"
                                (PlannedOrder.loadingBerths plan == 2)
                                ++ checkInput order (PlannedOrder.toInput order)

                        _ ->
                            [ "accepted mixed pickup lost its cargo" ]

        depotInput :
            PlannedOrder
            -> UnitOrderInput
            -> List String
        depotInput order input =
            expect "a depot load reserves no refinery fuel"
                ((PlannedOrder.refineryFuel order == Nothing)
                    && (input.loadCrates == Present 1)
                    && (input.refineryFuel == Absent)
                )

        refineryInput :
            PlannedOrder
            -> UnitOrderInput
            -> List String
        refineryInput order input =
            expect "accepted refinery pickup preserves the route, partial drum and ground crate"
                (PlannedOrder.isMoving order
                    && (input.loadCrates == Present 1)
                    && (PlannedOrder.refineryFuel order == Just 512)
                    && (input.refineryFuel == Present 512)
                    && (input.pickupGroundFreight == Present ResourceKind.Supply)
                    && (input.factoryCargo == Absent)
                )

        factoryInput :
            PlannedOrder
            -> UnitOrderInput
            -> List String
        factoryInput order input =
            let
                cargo : FactoryCargoInput
                cargo =
                    Api.InputObject.buildFactoryCargoInput
                        { crates = 0
                        , passengers = [ UnitId.toString passengerId ]
                        }
            in
            expect "accepted factory pickup reserves its passenger alongside the ground drum"
                ((PlannedOrder.factoryPassengers order == [ passengerId ])
                    && (input.factoryCargo == Present cargo)
                    && (input.loadCrates == Present 0)
                    && (input.refineryFuel == Absent)
                    && (input.pickupGroundFreight == Present ResourceKind.Fuel)
                )
    in
    List.concat
        [ check (withCrate (Just 512)) refineryInput
        , check (withCrate Nothing) depotInput
        , check factory factoryInput
        , expect "an empty refinery drum cannot be accepted"
            (case Decode.decodeString decoder (withCrate (Just 0)) of
                Err _ ->
                    True

                Ok _ ->
                    False
            )
        ]


expect : String -> Bool -> List String
expect message condition =
    if condition then
        []

    else
        [ message ]
