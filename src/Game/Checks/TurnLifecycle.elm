port module Game.Checks.TurnLifecycle exposing (main)

import Api.Enum.BuildingKind as BuildingKind
import Api.Enum.Direction as Direction
import Api.Enum.FactoryProduct as FactoryProduct
import Api.Enum.InactivityRenewalReason exposing (InactivityRenewalReason)
import Api.Enum.PlayerNumber as PlayerNumber
import Api.Enum.ResourceKind as ResourceKind
import Api.Enum.UnitKind as UnitKind
import Game.Building exposing (Building)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.CurrentTurn as CurrentTurn
import Game.DestinationFeedback exposing (DestinationFeedback(..))
import Game.Factory.Plan as Plan exposing (Plan)
import Game.Inactivity as Inactivity exposing (Inactivity)
import Game.Inspection as Inspection exposing (Inspection(..))
import Game.MovePlanning as MovePlanning
import Game.Movement as Movement
import Game.OrderPlanning as OrderPlanning exposing (Model(..))
import Game.Outcome as GameOutcome exposing (GameOutcome)
import Game.PlannedOrder as PlannedOrder
import Game.Selection
    exposing
        ( Selection(..)
        , UnitInteraction(..)
        )
import Game.Turn as Turn
import Game.TurnLifecycle as TurnLifecycle exposing (Phase(..))
import Game.TurnPlayback as TurnPlayback
import Game.UnitId as UnitId
import Game.UnloadCargo as UnloadCargo
import Game.UnloadPlanning as UnloadPlanning exposing (UnloadChoice, UnloadPlanning)
import Game.UnloadingTruck as UnloadingTruck
import Graphql.Document
import Graphql.OptionalArgument as OptionalArgument
import Graphql.SelectionSet as SS
import InvariantCheck as IC exposing (InvariantCheck)
import Json.Decode as JD
import Json.Encode as JE
import Platform
import Time


port results : List String -> Cmd msg


setTurnNumber : Int -> Turn.Snapshot -> Turn.Snapshot
setTurnNumber number model =
    { model | number = number }


setTurnSubmitted : Bool -> Turn.Snapshot -> Turn.Snapshot
setTurnSubmitted submitted model =
    { model | submitted = submitted }


setTurnOpponentSubmitted : Bool -> Turn.Snapshot -> Turn.Snapshot
setTurnOpponentSubmitted opponentSubmitted model =
    { model | opponentSubmitted = opponentSubmitted }


setTurnOutcome : Maybe GameOutcome -> Turn.Snapshot -> Turn.Snapshot
setTurnOutcome outcome model =
    { model | outcome = outcome }


setObservationTurn : Turn.Snapshot -> CurrentTurn.Observation -> CurrentTurn.Observation
setObservationTurn turn model =
    { model
        | turn = turn
        , acceptedPlan =
            if turn.submitted then
                model.acceptedPlan

            else
                Nothing
    }


main : Program () () Never
main =
    Platform.worker
        { init = \_ -> ( (), results (checks ++ combatEnterChecks ++ unloadChecks ++ currentTurnChecks ++ outcomeChecks ++ activityChecks) )
        , update = \_ model -> ( model, Cmd.none )
        , subscriptions = \_ -> Sub.none
        }


combatEnterChecks : List String
combatEnterChecks =
    let
        building : Int -> Building
        building x =
            { kind = BuildingKind.Fortress
            , owner = Nothing
            , position = { x = x, y = 1 }
            , stock = Nothing
            , hp = { current = 16, maximum = 16 }
            }

        before : TurnPlayback.Frame
        before =
            { depots = [ building 1, building 2 ]
            , supplyCrates = []
            , departures = []
            , collisions = []
            , losses = []
            , sabotages = []
            , indirectImpacts = []
            , shots = []
            , durationMs = 180
            , units = []
            , visibleTiles = []
            }

        after : TurnPlayback.Frame
        after =
            { before | sabotages = [ { x = 1, y = 1 }, { x = 2, y = 1 } ] }

        advance : Float -> Phase -> Maybe Phase
        advance delta phase =
            TurnLifecycle.tick delta phase |> Maybe.map .phase

        showing : Maybe Phase
        showing =
            TurnLifecycle.startTurn Nothing [ before, after ]
                |> advance 180
                |> Maybe.andThen (advance 300)

        held : Maybe Phase
        held =
            showing |> Maybe.map (TurnLifecycle.setCombatEnterHeld True)

        nextEncounter : Maybe Phase
        nextEncounter =
            held |> Maybe.andThen TurnLifecycle.continueCombat |> Maybe.map .phase

        finished : Maybe Phase
        finished =
            nextEncounter
                |> Maybe.andThen (advance 300)
                |> Maybe.map (TurnLifecycle.setCombatEnterHeld True)
                |> Maybe.andThen TurnLifecycle.continueCombat
                |> Maybe.map .phase
                |> Maybe.andThen (advance 1000)
    in
    List.concat
        [ expect "combat enter is held only during an open combat panel"
            ((Maybe.map TurnLifecycle.combatEnterHeld held == Just True)
                && not (TurnLifecycle.combatEnterHeld (TurnLifecycle.setCombatEnterHeld True (TurnLifecycle.beginPlanning OrderPlanning.init)))
                && not (TurnLifecycle.combatEnterHeld (TurnLifecycle.setCombatEnterHeld True (TurnLifecycle.startTurn Nothing [ before, after ])))
            )
        , expect "combat enter survives animation within the same encounter"
            (held |> Maybe.andThen (advance 1) |> Maybe.map TurnLifecycle.combatEnterHeld |> (==) (Just True))
        , expect "continuing to another encounter clears the previous enter press"
            (Maybe.map TurnLifecycle.combatEnterHeld nextEncounter == Just False)
        , expect "finishing playback discards combat enter state"
            (Maybe.map TurnLifecycle.combatEnterHeld finished == Just False)
        ]


activityChecks : List String
activityChecks =
    let
        decodeInactivity : JE.Value -> Result JD.Error Inactivity
        decodeInactivity value =
            JE.object
                [ ( "data", JE.object [ ( "inactivity", value ) ] )
                ]
                |> JD.decodeValue (Graphql.Document.decoder Inactivity.selection)

        context : { turnNumber : Int, presentation : Maybe InactivityRenewalReason }
        context =
            { turnNumber = 1, presentation = Nothing }

        initial : Inactivity.Model
        initial =
            Inactivity.init (Time.millisToPosix 0) (Inactivity.Enabled (Just 60))

        ( sending, request ) =
            initial |> Inactivity.recordInteraction |> Inactivity.beginReport (Time.millisToPosix 0) context
    in
    case request of
        Nothing ->
            [ "interaction did not report activity" ]

        Just report ->
            let
                acknowledged : Inactivity.Model
                acknowledged =
                    Inactivity.succeeded (Time.millisToPosix 0) report (Inactivity.Enabled Nothing) sending

                failed : Inactivity.Model
                failed =
                    Inactivity.failed report "offline" sending

                ( duplicate, duplicateRequest ) =
                    Inactivity.beginReport (Time.millisToPosix 0) context (Inactivity.recordInteraction sending)

                ( throttled, throttledRequest ) =
                    acknowledged
                        |> Inactivity.recordInteraction
                        |> Inactivity.beginReport (Time.millisToPosix 5000) context

                ( _, subsequentRequest ) =
                    throttled
                        |> Inactivity.beginReport (Time.millisToPosix 10000) context

                ( _, disabledRequest ) =
                    Inactivity.init (Time.millisToPosix 0) Inactivity.Disabled
                        |> Inactivity.recordInteraction
                        |> Inactivity.beginReport (Time.millisToPosix 0) context

                ( _, passiveRequest ) =
                    Inactivity.init (Time.millisToPosix 0) (Inactivity.Enabled Nothing)
                        |> Inactivity.beginReport (Time.millisToPosix 0) context

                recovered : Inactivity.Model
                recovered =
                    Inactivity.succeeded (Time.millisToPosix 0) report (Inactivity.Enabled Nothing) (Inactivity.nextTurn sending)
            in
            List.concat
                [ expect "disabled inactivity decodes directly from null"
                    (decodeInactivity JE.null == Ok Inactivity.Disabled)
                , expect "enabled inactivity without a warning remains distinct from disabled"
                    (decodeInactivity (JE.object [ ( "warningSecondsRemaining", JE.null ) ]) == Ok (Inactivity.Enabled Nothing))
                , expect "an enabled warning decodes with its remaining seconds"
                    (decodeInactivity (JE.object [ ( "warningSecondsRemaining", JE.int 42 ) ]) == Ok (Inactivity.Enabled (Just 42)))
                , expect "disabling inactivity drops countdown and reporting state"
                    (let
                        disabled : Inactivity.Model
                        disabled =
                            Inactivity.observe (Time.millisToPosix 0) (Inactivity.sequence acknowledged) Inactivity.Disabled acknowledged
                     in
                     (Inactivity.countdownSeconds (Time.millisToPosix 0) disabled == Nothing) && not (Inactivity.pending disabled)
                    )
                , expect "activity countdown uses elapsed time, including delayed ticks"
                    (Inactivity.countdownSeconds (Time.millisToPosix 9500) initial == Just 51)
                , expect "pending activity blocks duplicate requests and stale polls"
                    (Inactivity.pending duplicate && (duplicateRequest == Nothing) && (Inactivity.countdownSeconds (Time.millisToPosix 0) (Inactivity.observe (Time.millisToPosix 0) (Inactivity.sequence sending) (Inactivity.Enabled (Just 40)) sending) == Just 60))
                , expect "acknowledged activity clears the warning and rejects all earlier polls"
                    ((Inactivity.countdownSeconds (Time.millisToPosix 0) acknowledged == Nothing)
                        && (Inactivity.countdownSeconds (Time.millisToPosix 0) (Inactivity.observe (Time.millisToPosix 0) (Inactivity.sequence sending) (Inactivity.Enabled (Just 40)) acknowledged) == Nothing)
                    )
                , expect "activity reporting is throttled without discarding later interactions"
                    ((throttledRequest == Nothing) && (subsequentRequest /= Nothing))
                , expect "a scheduled report waits only for the remaining throttle interval"
                    (Inactivity.reportDelay
                        (Time.millisToPosix 5000)
                        Nothing
                        throttled
                        == Just 5000
                    )
                , expect "a pending report needs no wake-up"
                    (Inactivity.reportDelay
                        (Time.millisToPosix 10000)
                        Nothing
                        duplicate
                        == Nothing
                    )
                , expect "a failed interaction report can retry during the warning"
                    (Inactivity.reportDelay
                        (Time.millisToPosix 1000)
                        Nothing
                        failed
                        == Just 0
                    )
                , expect "passive clocks and exempt games do not report interaction"
                    ((disabledRequest == Nothing) && (passiveRequest == Nothing))
                , expect "activity failures retain the countdown and expose the error"
                    ((Inactivity.error failed == Just "offline") && (Inactivity.countdownSeconds (Time.millisToPosix 0) failed == Just 60) && not (Inactivity.pending failed))
                , expect "late activity acknowledgments cannot reopen a previous turn's warning"
                    (Inactivity.countdownSeconds (Time.millisToPosix 0) recovered == Nothing)
                ]


checks : List String
checks =
    case ( UnitId.parse "1", UnitId.parse "2" ) of
        ( Ok unitId, Ok readyUnitId ) ->
            let
                drafts : List PlannedOrder.PlannedOrder
                drafts =
                    [ { unitId = unitId, action = PlannedOrder.Hold { x = 1, y = 1 } } ]

                selection : Selection
                selection =
                    UnitSelection
                        { id = unitId
                        , interaction =
                            ChoosingMove
                                { routes = MovePlanning.NormalRoutes []
                                , preview = Movement.start { x = 1, y = 1 }
                                , destinationFeedback = DestinationUnavailable
                                }
                        }

                inspectedTile : Selection
                inspectedTile =
                    Inspecting (TileInspection { x = 2, y = 3 })

                choosingMove : Phase
                choosingMove =
                    TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = drafts, selection = Just selection })

                pending : Phase
                pending =
                    Submitting { turnNumber = 1, orders = drafts, factoryPlan = Plan.empty, inspection = Just (UnitInspection unitId) }

                acceptedPlan : TurnLifecycle.AcceptedPlan
                acceptedPlan =
                    { orders = [ { unitId = unitId, action = PlannedOrder.DigIn { x = 1, y = 1 } } ]
                    , factoryPlan = Plan.addPurchase { factory = { x = 3, y = 1 }, product = Plan.UnitProduct UnitKind.Truck } Plan.empty
                    }

                confirmed : Phase
                confirmed =
                    TurnLifecycle.observeSubmission (Just acceptedPlan) pending

                frames : List TurnPlayback.Frame
                frames =
                    [ { depots = []
                      , supplyCrates = []
                      , departures = []
                      , collisions = []
                      , losses = []
                      , sabotages = []
                      , indirectImpacts = []
                      , shots = []
                      , durationMs = 180
                      , units = []
                      , visibleTiles = []
                      }
                    , { depots = []
                      , supplyCrates = []
                      , departures = []
                      , collisions = []
                      , losses = []
                      , sabotages = []
                      , indirectImpacts = []
                      , shots = []
                      , durationMs = 180
                      , units = []
                      , visibleTiles =
                            [ { x = 1
                              , y = 1
                              }
                            ]
                      }
                    ]

                playing : Phase
                playing =
                    TurnLifecycle.startTurn Nothing frames

                framedPlayback : Phase
                framedPlayback =
                    case playing of
                        Playing state ->
                            Playing { state | camera = Just { camera = { offset = { x = 48, y = 24 }, zoom = 1.25 }, target = { offset = { x = 48, y = 24 }, zoom = 1.25 }, pan = Nothing } }

                        _ ->
                            playing

                alreadySubmittedPlayback : Phase
                alreadySubmittedPlayback =
                    TurnLifecycle.startTurn (Just acceptedPlan) frames
            in
            List.concat
                [ factoryOrderChecks
                , factoryDraftChecks readyUnitId drafts frames
                , expect "playback camera survives inspection changes and intermediate frames"
                    (case TurnLifecycle.tick 1 (TurnLifecycle.setSelection (Just inspectedTile) framedPlayback) of
                        Just { phase } ->
                            case ( phase, framedPlayback ) of
                                ( Playing next, Playing original ) ->
                                    next.camera == original.camera

                                _ ->
                                    False

                        Nothing ->
                            False
                    )
                , expect "finishing playback discards its camera in planning or waiting"
                    (TurnLifecycle.tick 1000 framedPlayback
                        == TurnLifecycle.tick 1000 playing
                        && TurnLifecycle.tick 1000 (TurnLifecycle.observeSubmission (Just acceptedPlan) framedPlayback)
                        == TurnLifecycle.tick 1000 alreadySubmittedPlayback
                    )
                , expect "starting submission must lock editing and retain the inspected unit"
                    (TurnLifecycle.startSubmission 1 choosingMove == pending)
                , expect "starting submission again must not alter any locked phase"
                    (TurnLifecycle.startSubmission 2 pending
                        == pending
                        && TurnLifecycle.startSubmission 2 confirmed
                        == confirmed
                        && TurnLifecycle.startSubmission 2 playing
                        == playing
                    )
                , expect "inspection can change or clear during every locked phase"
                    (TurnLifecycle.selection (TurnLifecycle.setSelection (Just inspectedTile) pending)
                        == Just inspectedTile
                        && TurnLifecycle.selection (TurnLifecycle.setSelection (Just inspectedTile) confirmed)
                        == Just inspectedTile
                        && TurnLifecycle.selection (TurnLifecycle.setSelection (Just inspectedTile) playing)
                        == Just inspectedTile
                        && TurnLifecycle.selection (TurnLifecycle.setSelection Nothing pending)
                        == Nothing
                        && TurnLifecycle.selection (TurnLifecycle.setSelection Nothing confirmed)
                        == Nothing
                        && TurnLifecycle.selection (TurnLifecycle.setSelection Nothing playing)
                        == Nothing
                    )
                , expect "a failed submission must preserve inspection changed while the request was pending"
                    (TurnLifecycle.selection (TurnLifecycle.finishSubmission 1 (TurnLifecycle.setSelection (Just inspectedTile) pending)) == Just inspectedTile)
                , expect "poll confirmation must preserve inspection changed while submitting"
                    (TurnLifecycle.selection (TurnLifecycle.observeSubmission (Just acceptedPlan) (TurnLifecycle.setSelection (Just inspectedTile) pending)) == Just inspectedTile)
                , expect "playback completion must preserve inspection chosen during animation"
                    (Maybe.map (.phase >> TurnLifecycle.selection) (TurnLifecycle.tick 1000 (TurnLifecycle.setSelection (Just inspectedTile) playing))
                        == Just (Just inspectedTile)
                        && Maybe.map (.phase >> TurnLifecycle.selection) (TurnLifecycle.tick 1000 (TurnLifecycle.setSelection (Just inspectedTile) alreadySubmittedPlayback))
                        == Just (Just inspectedTile)
                    )
                , expect "a new turn must start without carrying selection from the previous turn"
                    (TurnLifecycle.selection (TurnLifecycle.startTurn Nothing frames)
                        == Nothing
                        && TurnLifecycle.selection (TurnLifecycle.startTurn (Just acceptedPlan) [])
                        == Nothing
                    )
                , expect "editing an order must preserve the active planning interaction"
                    (TurnLifecycle.setOrders [] choosingMove == TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = [], selection = Just selection }))
                , expect "submission confirmed by polling must discard editable interactions"
                    (TurnLifecycle.observeSubmission (Just acceptedPlan) choosingMove == WaitingForOpponent { acceptedPlan = acceptedPlan, inspection = Just (UnitInspection unitId) })
                , expect "unsubmitted polling must preserve the active planning interaction"
                    (TurnLifecycle.observeSubmission Nothing choosingMove == choosingMove)
                , expect "locked phases must reject attempts to open an editable interaction"
                    (TurnLifecycle.setSelection (Just selection) pending
                        == pending
                        && TurnLifecycle.setSelection (Just selection) confirmed
                        == confirmed
                        && TurnLifecycle.setSelection (Just selection) playing
                        == playing
                    )
                , expect "submission failure must recover drafts as inspection without reopening an order or preview"
                    (TurnLifecycle.selection (TurnLifecycle.finishSubmission 1 pending) == Just (Inspecting (UnitInspection unitId)))
                , expect "playback without a selected object must finish with no selection"
                    (Maybe.map (.phase >> TurnLifecycle.selection) (TurnLifecycle.tick 1000 playing) == Just Nothing)
                , expect "submission failure must restore the exact drafts"
                    (TurnLifecycle.finishSubmission 1 pending == TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = drafts, selection = Just (Inspecting (UnitInspection unitId)) }))
                , expect "an older request must not finish a newer submission"
                    (TurnLifecycle.finishSubmission 0 pending == pending)
                , expect "poll confirmation must lock drafts before the submit request finishes"
                    (confirmed == WaitingForOpponent { acceptedPlan = acceptedPlan, inspection = Just (UnitInspection unitId) })
                , expect "late failure must not unlock a turn already confirmed by polling"
                    (TurnLifecycle.finishSubmission 1 confirmed == confirmed)
                , expect "an unsubmitted poll must not regress waiting or pending submission"
                    (TurnLifecycle.observeSubmission Nothing confirmed == confirmed && TurnLifecycle.observeSubmission Nothing pending == pending)
                , expect "order edits are allowed only during planning"
                    (TurnLifecycle.setOrders [] (TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = drafts, selection = Nothing })) == TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = [], selection = Nothing }) && TurnLifecycle.setOrders [] pending == pending && TurnLifecycle.setOrders [] confirmed == confirmed)
                , expect "polling remains available in planning and waiting, but not submitting or playback"
                    (TurnLifecycle.canPoll (TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = drafts, selection = Nothing })) && TurnLifecycle.canPoll confirmed && not (TurnLifecycle.canPoll pending) && not (TurnLifecycle.canPoll playing))
                , expect "late submission completion must not interrupt playback or restore old drafts"
                    (TurnLifecycle.finishSubmission 1 playing == playing && TurnLifecycle.orders playing == [])
                , expect "same-turn submission flags must not interrupt playback"
                    (TurnLifecycle.playback (TurnLifecycle.observeSubmission (Just acceptedPlan) playing) == TurnLifecycle.playback playing)
                , expect "playback completion must open a fresh planning turn and use the final frame"
                    (TurnLifecycle.tick 1000 playing
                        == Just
                            { phase =
                                TurnLifecycle.beginPlanning
                                    (OrdinaryPlanning
                                        { orders = []
                                        , selection = Nothing
                                        }
                                    )
                            , frame =
                                { depots = []
                                , supplyCrates = []
                                , departures = []
                                , collisions = []
                                , losses = []
                                , sabotages = []
                                , indirectImpacts = []
                                , shots = []
                                , durationMs = 180
                                , units = []
                                , visibleTiles =
                                    [ { x = 1
                                      , y = 1
                                      }
                                    ]
                                }
                            }
                    )
                , expect "playback completion must retain submission of a turn submitted elsewhere"
                    (TurnLifecycle.tick 1000 alreadySubmittedPlayback
                        == Just
                            { phase =
                                WaitingForOpponent
                                    { acceptedPlan = acceptedPlan
                                    , inspection = Nothing
                                    }
                            , frame =
                                { depots = []
                                , supplyCrates = []
                                , departures = []
                                , collisions = []
                                , losses = []
                                , sabotages = []
                                , indirectImpacts = []
                                , shots = []
                                , durationMs = 180
                                , units = []
                                , visibleTiles =
                                    [ { x = 1
                                      , y = 1
                                      }
                                    ]
                                }
                            }
                    )
                , expect "submission observed during playback must lock the completed turn"
                    (TurnLifecycle.tick 1000 (TurnLifecycle.observeSubmission (Just acceptedPlan) playing)
                        == Just
                            { phase =
                                WaitingForOpponent
                                    { acceptedPlan = acceptedPlan
                                    , inspection = Nothing
                                    }
                            , frame =
                                { depots = []
                                , supplyCrates = []
                                , departures = []
                                , collisions = []
                                , losses = []
                                , sabotages = []
                                , indirectImpacts = []
                                , shots = []
                                , durationMs = 180
                                , units = []
                                , visibleTiles =
                                    [ { x = 1
                                      , y = 1
                                      }
                                    ]
                                }
                            }
                    )
                , expect "turns without playback must enter planning or waiting immediately"
                    (TurnLifecycle.startTurn Nothing [] == TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = [], selection = Nothing }) && TurnLifecycle.startTurn (Just acceptedPlan) [] == WaitingForOpponent { acceptedPlan = acceptedPlan, inspection = Nothing })
                , expect "stray animation messages must not advance a planning or waiting turn"
                    (TurnLifecycle.tick 1000 (TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = drafts, selection = Nothing })) == Nothing && TurnLifecycle.tick 1000 confirmed == Nothing)
                ]

        _ ->
            [ "could not construct lifecycle fixture IDs" ]


factoryOrderChecks : List String
factoryOrderChecks =
    let
        submitted : String
        submitted =
            """
            {"data":{"deployments":[
                {"unitId":"2","destination":{"x":3,"y":1},
                 "path":[{"x":3,"y":1}],"attackDirection":"EAST",
                 "preload":null,"exitCrate":null,"loadCrates":0,"refineryFuel":null,"pickupGroundFreight":null},
                {"unitId":"3","destination":{"x":2,"y":1},
                 "path":[],"attackDirection":null,
                 "preload":null,"exitCrate":null,"loadCrates":1,"refineryFuel":640,"pickupGroundFreight":"SUPPLY"},
                {"unitId":"4","destination":{"x":2,"y":2},
                 "path":[],"attackDirection":null,
                 "preload":{"crates":0,"passengers":["5"],"drums":[512]},
                 "exitCrate":null,"loadCrates":0,"refineryFuel":null,"pickupGroundFreight":null}
            ],"crateDeployments":[
                {"factory":{"x":1,"y":1},"destination":{"x":1,"y":2}}
            ],"purchases":[
                {"factory":{"x":1,"y":1},"product":"SUPPLY_CRATE"},
                {"factory":{"x":3,"y":1},"product":"TRUCK"},
                {"factory":{"x":1,"y":1},"product":"SUPPLY_CRATE"}
            ]}}
            """

        west : Coordinate
        west =
            { x = 1
            , y = 1
            }

        east : Coordinate
        east =
            { x = 3
            , y = 1
            }

        deployment : Plan.CrateDeployment
        deployment =
            { factory = west
            , destination = { x = 1, y = 2 }
            }

        decoder : JD.Decoder Plan
        decoder =
            Graphql.Document.decoder Plan.selection
    in
    case JD.decodeString decoder submitted of
        Err error ->
            [ JD.errorToString error ]

        Ok plan ->
            expect "the waiting plan preserves mixed purchases across factories"
                (Plan.purchases plan
                    == [ Plan.Purchase west Plan.SupplyCrate
                       , Plan.Purchase east (Plan.UnitProduct UnitKind.Truck)
                       , Plan.Purchase west Plan.SupplyCrate
                       ]
                )
                ++ expect "a submitted crate placement survives refresh and resubmission"
                    ((Plan.crateDeployments plan == [ deployment ])
                        && ((Plan.toInput [] plan).crateDeployments
                                == OptionalArgument.Present [ deployment ]
                           )
                        && ((Plan.toInput [] Plan.empty).crateDeployments
                                == OptionalArgument.Absent
                           )
                    )
                ++ expect "attacks, refinery pickups and preloaded trucks survive refresh and resubmission"
                    ((Plan.toInput [] plan).deployments
                        == [ { unitId = "2"
                             , destination = east
                             , path = OptionalArgument.Present [ east ]
                             , attackDirection = OptionalArgument.Present Direction.East
                             , loadCrates = OptionalArgument.Absent
                             , refineryFuel = OptionalArgument.Absent
                             , exitCrate = OptionalArgument.Absent
                             , unloads = OptionalArgument.Absent
                             , crateUnloads = OptionalArgument.Absent
                             , preload = OptionalArgument.Absent
                             , pickupGroundFreight = OptionalArgument.Absent
                             }
                           , { unitId = "3"
                             , destination = { x = 2, y = 1 }
                             , path = OptionalArgument.Absent
                             , attackDirection = OptionalArgument.Absent
                             , loadCrates = OptionalArgument.Present 1
                             , refineryFuel = OptionalArgument.Present 640
                             , exitCrate = OptionalArgument.Absent
                             , unloads = OptionalArgument.Absent
                             , crateUnloads = OptionalArgument.Absent
                             , preload = OptionalArgument.Absent
                             , pickupGroundFreight = OptionalArgument.Present ResourceKind.Supply
                             }
                           , { unitId = "4"
                             , destination = { x = 2, y = 2 }
                             , path = OptionalArgument.Absent
                             , attackDirection = OptionalArgument.Absent
                             , loadCrates = OptionalArgument.Absent
                             , refineryFuel = OptionalArgument.Absent
                             , exitCrate = OptionalArgument.Absent
                             , unloads = OptionalArgument.Absent
                             , crateUnloads = OptionalArgument.Absent
                             , preload = OptionalArgument.Present { crates = 0, passengers = [ "5" ], drums = [ 512 ] }
                             , pickupGroundFreight = OptionalArgument.Absent
                             }
                           ]
                    )
                ++ expect "submitting a plan keeps duplicate crates in purchase order"
                    ((Plan.toInput [] plan).purchases
                        == [ { factory = west
                             , product = FactoryProduct.SupplyCrate
                             }
                           , { factory = east
                             , product = FactoryProduct.Truck
                             }
                           , { factory = west
                             , product = FactoryProduct.SupplyCrate
                             }
                           ]
                    )


factoryDraftChecks :
    UnitId.UnitId
    -> List PlannedOrder.PlannedOrder
    -> List TurnPlayback.Frame
    -> List String
factoryDraftChecks readyUnitId orders frames =
    let
        factoryPlan : Plan
        factoryPlan =
            Plan.empty
                |> Plan.addPurchase { factory = { x = 3, y = 1 }, product = Plan.UnitProduct UnitKind.Truck }
                |> Plan.addCrateDeployment
                    { factory = { x = 3, y = 1 }
                    , destination = { x = 2, y = 1 }
                    }
                |> Plan.addDeployment
                    { unitId = readyUnitId
                    , destination = { x = 3, y = 2 }
                    , exitCrate = Nothing
                    , preload = Nothing
                    , order = Plan.Hold
                    }

        initial : CurrentTurn.Model
        initial =
            CurrentTurn.init
                { turn = { number = 1, submitted = False, opponentSubmitted = False, outcome = Nothing, resolution = Nothing }
                , playbackFrames = frames
                , acceptedPlan = Nothing
                }

        planning : CurrentTurn.Model
        planning =
            initial
                |> CurrentTurn.mapPhase
                    (TurnLifecycle.setFactoryPlan factoryPlan
                        >> TurnLifecycle.setOrders orders
                        >> TurnLifecycle.mapPlanning OrderPlanning.showSubmissionWarning
                    )

        replayedPhase : Maybe Phase
        replayedPhase =
            CurrentTurn.replay planning
                |> Maybe.andThen (\replay -> TurnLifecycle.tick 1000 replay.currentTurn.phase)
                |> Maybe.map .phase
    in
    case CurrentTurn.startSubmission planning of
        Just { currentTurn, submission } ->
            let
                recovered : CurrentTurn.Model
                recovered =
                    CurrentTurn.submissionFailed 1 "offline" currentTurn

                confirmed : Phase
                confirmed =
                    TurnLifecycle.observeSubmission (Just { orders = orders, factoryPlan = factoryPlan }) currentTurn.phase
            in
            List.concat
                [ expect "submission captures purchases and deployments with the unit orders"
                    ((submission.factoryPlan == factoryPlan) && (submission.orders == orders))
                , expect "a failed submission retries the same factory and unit orders"
                    (Maybe.map .submission (CurrentTurn.startSubmission recovered) == Just submission)
                , expect "factory edits are blocked while the submission is in flight"
                    (TurnLifecycle.setFactoryPlan Plan.empty currentTurn.phase == currentTurn.phase)
                , expect "accepting a submission consumes the factory draft"
                    (TurnLifecycle.draftFactoryPlan confirmed == Plan.empty)
                , expect "replaying the prior turn preserves the current turn's drafts"
                    ((Maybe.map TurnLifecycle.draftFactoryPlan replayedPhase == Just factoryPlan)
                        && (Maybe.map TurnLifecycle.orders replayedPhase == Just orders)
                    )
                ]

        Nothing ->
            [ "could not submit the turn containing factory drafts" ]


unloadChecks : List String
unloadChecks =
    case ( UnitId.parse "1", UnitId.parse "2", UnitId.parse "3" ) of
        ( Ok truck, Ok first, Ok second ) ->
            let
                move : Movement.Option
                move =
                    { destination = { x = 2, y = 1 }, path = [ { x = 1, y = 1 }, { x = 2, y = 1 } ], cost = 2 }

                order : PlannedOrder.PlannedOrder
                order =
                    { unitId = truck, action = PlannedOrder.Move { move = move, unloads = [] } }

                ordinary : Phase
                ordinary =
                    TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = [ order ], selection = Just (Inspecting (UnitInspection truck)) })

                checklist : Phase
                checklist =
                    TurnLifecycle.mapPlanning (OrderPlanning.startUnload truck move) ordinary

                checked : Phase
                checked =
                    checklist
                        |> TurnLifecycle.mapPlanning (OrderPlanning.toggleUnloadPassenger first True)
                        |> TurnLifecycle.mapPlanning (OrderPlanning.toggleUnloadPassenger second True)

                exitOptions :
                    UnloadPlanning
                    -> InvariantCheck OrderPlanning.InvariantViolation (List Movement.Option)
                exitOptions state =
                    let
                        reserved : List Coordinate.Coordinate
                        reserved =
                            UnloadPlanning.orders state |> List.concatMap (PlannedOrder.unloads >> List.map .destination)

                        option : Coordinate.Coordinate -> Movement.Option
                        option position =
                            { destination = position, path = [ move.destination, position ], cost = 2 }
                    in
                    [ { x = 2, y = 2 }, { x = 3, y = 1 } ]
                        |> List.filter (\position -> not (List.member position reserved))
                        |> List.map option
                        |> IC.happy

                firstPassenger : Phase
                firstPassenger =
                    TurnLifecycle.mapPlanning (OrderPlanning.confirmUnloadPassengers [] [] [] exitOptions >> fixtureValue) checked

                rejectedFirstExit : Phase
                rejectedFirstExit =
                    TurnLifecycle.mapPlanning (OrderPlanning.saveUnloadDestination [] [] [] exitOptions { x = 9, y = 9 } >> fixtureValue) firstPassenger

                secondPassenger : Phase
                secondPassenger =
                    TurnLifecycle.mapPlanning (OrderPlanning.saveUnloadDestination [] [] [] exitOptions { x = 2, y = 2 } >> fixtureValue) rejectedFirstExit

                rejectedExit : Phase
                rejectedExit =
                    TurnLifecycle.mapPlanning (OrderPlanning.saveUnloadDestination [] [] [] exitOptions { x = 2, y = 2 } >> fixtureValue) secondPassenger

                complete : Phase
                complete =
                    TurnLifecycle.mapPlanning (OrderPlanning.saveUnloadDestination [] [] [] exitOptions { x = 3, y = 1 } >> fixtureValue) rejectedExit

                completedOrder : PlannedOrder.PlannedOrder
                completedOrder =
                    { unitId = truck
                    , action = PlannedOrder.Move { move = move, unloads = [ { unitId = first, destination = { x = 2, y = 2 } }, { unitId = second, destination = { x = 3, y = 1 } } ] }
                    }

                stationaryPosition : Coordinate.Coordinate
                stationaryPosition =
                    { x = 1, y = 1 }

                stationaryChecklist : Phase
                stationaryChecklist =
                    TurnLifecycle.mapPlanning (OrderPlanning.startStationaryUnload truck stationaryPosition) ordinary

                stationaryHold : PlannedOrder.PlannedOrder
                stationaryHold =
                    { unitId = truck, action = PlannedOrder.Hold stationaryPosition }

                stationaryOptions :
                    UnloadPlanning
                    -> InvariantCheck OrderPlanning.InvariantViolation (List Movement.Option)
                stationaryOptions state =
                    let
                        reserved : List Coordinate.Coordinate
                        reserved =
                            UnloadPlanning.orders state |> List.concatMap (PlannedOrder.unloads >> List.map .destination)

                        option : Coordinate.Coordinate -> Movement.Option
                        option position =
                            { destination = position, path = [ stationaryPosition, position ], cost = 2 }
                    in
                    [ { x = 0, y = 1 }, { x = 1, y = 2 } ]
                        |> List.filter (\position -> not (List.member position reserved))
                        |> List.map option
                        |> IC.happy

                stationaryFirst : Phase
                stationaryFirst =
                    stationaryChecklist
                        |> TurnLifecycle.mapPlanning (OrderPlanning.toggleUnloadPassenger first True)
                        |> TurnLifecycle.mapPlanning (OrderPlanning.toggleUnloadPassenger second True)
                        |> TurnLifecycle.mapPlanning (OrderPlanning.confirmUnloadPassengers [] [] [] stationaryOptions >> fixtureValue)

                stationarySecond : Phase
                stationarySecond =
                    TurnLifecycle.mapPlanning (OrderPlanning.saveUnloadDestination [] [] [] stationaryOptions { x = 0, y = 1 } >> fixtureValue) stationaryFirst

                stationaryComplete : Phase
                stationaryComplete =
                    TurnLifecycle.mapPlanning (OrderPlanning.saveUnloadDestination [] [] [] stationaryOptions { x = 1, y = 2 } >> fixtureValue) stationarySecond

                stationaryOrder : PlannedOrder.PlannedOrder
                stationaryOrder =
                    { unitId = truck
                    , action =
                        PlannedOrder.Unload
                            { position = stationaryPosition
                            , unloads =
                                [ { unitId = first, destination = { x = 0, y = 1 } }
                                , { unitId = second, destination = { x = 1, y = 2 } }
                                ]
                            }
                    }

                hasOneOwner : Bool
                hasOneOwner =
                    case TurnLifecycle.planning checklist of
                        Just (ChoosingPassengers choice) ->
                            List.isEmpty choice.otherOrders && UnloadingTruck.destination choice.truck == move.destination

                        _ ->
                            False

                reservesFirstExit : Bool
                reservesFirstExit =
                    case planningExits secondPassenger of
                        Just unloading ->
                            unloading.cargo
                                == UnloadCargo.Passenger second
                                && List.map .destination unloading.options
                                == [ { x = 3
                                     , y = 1
                                     }
                                   ]

                        Nothing ->
                            False
            in
            List.concat
                [ expect "stationary unloading replaces the truck move with one hold at its origin"
                    (TurnLifecycle.orders stationaryChecklist == [ stationaryHold ])
                , expect "canceling stationary unloading discards the hold while proceeding keeps it"
                    (TurnLifecycle.orders (TurnLifecycle.mapPlanning OrderPlanning.dismissDialog stationaryChecklist)
                        == []
                        && TurnLifecycle.orders (TurnLifecycle.mapPlanning (OrderPlanning.confirmUnloadPassengers [] [] [] stationaryOptions >> fixtureValue) stationaryChecklist)
                        == [ stationaryHold ]
                    )
                , expect "stationary unloading reserves each exit before choosing the next passenger"
                    (Maybe.map (\planning -> List.map .destination planning.options) (planningExits stationarySecond) == Just [ { x = 1, y = 2 } ])
                , expect "stationary unloading completes with one stationary truck order and both exits"
                    (TurnLifecycle.orders stationaryComplete
                        == [ stationaryOrder ]
                        && planningExits stationaryComplete
                        == Nothing
                        && PlannedOrder.path stationaryOrder
                        == [ stationaryPosition ]
                        && not (PlannedOrder.isMoving stationaryOrder)
                    )
                , expect "completed stationary unloads can submit and revoke normally"
                    (TurnLifecycle.planningLocked (TurnLifecycle.startSubmission 1 stationaryComplete)
                        && TurnLifecycle.orders (TurnLifecycle.setOrders [] stationaryComplete)
                        == []
                    )
                , expect "the passenger checklist owns one truck move and derives its inspection"
                    (hasOneOwner && TurnLifecycle.orders checklist == [ order ] && TurnLifecycle.selection checklist == Just (Inspecting (UnitInspection truck)))
                , expect "canceling the checklist discards the move and returns to ordinary planning"
                    (TurnLifecycle.mapPlanning OrderPlanning.dismissDialog checked
                        == TurnLifecycle.beginPlanning (OrdinaryPlanning { orders = [], selection = Just (Inspecting (UnitInspection truck)) })
                    )
                , expect "proceeding without passengers retains the move"
                    (TurnLifecycle.mapPlanning (OrderPlanning.confirmUnloadPassengers [] [] [] exitOptions >> fixtureValue) checklist == ordinary)
                , expect "the next passenger cannot reuse an exit already saved"
                    reservesFirstExit
                , expect "an unavailable exit cannot advance the workflow"
                    (Maybe.map .cargo (planningExits rejectedExit)
                        == Just (UnloadCargo.Passenger second)
                        && TurnLifecycle.orders rejectedExit
                        == TurnLifecycle.orders secondPassenger
                        && Maybe.map .destinationFeedback (planningExits rejectedExit)
                        == Just DestinationUnavailable
                    )
                , expect "a new passenger starts without the previous passenger destination feedback"
                    (Maybe.map .destinationFeedback (planningExits secondPassenger) == Just NoDestinationFeedback)
                , expect "leaving an invalid unload choice drops its feedback and the truck plan"
                    (planningExits (TurnLifecycle.setSelection Nothing rejectedExit)
                        == Nothing
                        && TurnLifecycle.orders (TurnLifecycle.setSelection Nothing rejectedExit)
                        == []
                    )
                , expect "both passenger exits and the truck route survive workflow completion"
                    (TurnLifecycle.orders complete == [ completedOrder ] && planningExits complete == Nothing)
                , expect "leaving exit selection discards the move and exits already chosen"
                    (TurnLifecycle.orders (TurnLifecycle.setSelection Nothing secondPassenger) == [])
                , expect "ordinary order edits cannot replace or duplicate an active unload move"
                    (TurnLifecycle.setOrders [] checklist == checklist && TurnLifecycle.setOrders [] secondPassenger == secondPassenger)
                , expect "submission warnings and unload stages are mutually exclusive"
                    (TurnLifecycle.mapPlanning OrderPlanning.showSubmissionWarning checklist == checklist && TurnLifecycle.mapPlanning OrderPlanning.showSubmissionWarning secondPassenger == secondPassenger && planningChoice (TurnLifecycle.mapPlanning OrderPlanning.showSubmissionWarning ordinary) == Nothing)
                , expect "unfinished unloading cannot be submitted"
                    (TurnLifecycle.startSubmission 1 checklist == checklist && TurnLifecycle.startSubmission 1 secondPassenger == secondPassenger)
                , expect "unsubmitted polls preserve both unload stages"
                    (TurnLifecycle.observeSubmission Nothing checked == checked && TurnLifecycle.observeSubmission Nothing secondPassenger == secondPassenger)
                , expect "submission confirmed elsewhere shows the accepted truck order and drops the unfinished workflow"
                    (let
                        accepted : Maybe TurnLifecycle.AcceptedPlan
                        accepted =
                            Just { orders = [ completedOrder ], factoryPlan = Plan.empty }
                     in
                     (TurnLifecycle.orders (TurnLifecycle.observeSubmission accepted checklist) == [ completedOrder ])
                        && (planningExits (TurnLifecycle.observeSubmission accepted secondPassenger) == Nothing)
                        && (TurnLifecycle.orders (TurnLifecycle.observeSubmission accepted secondPassenger) == [ completedOrder ])
                    )
                , expect "advancing the turn discards the old unload workflow"
                    (TurnLifecycle.startTurn Nothing [] == TurnLifecycle.beginPlanning OrderPlanning.init)
                , expect "completed unload orders can be revoked normally"
                    (TurnLifecycle.orders (TurnLifecycle.setOrders [] complete) == [])
                , expect "submission warning dismissal preserves selection and drafts"
                    (TurnLifecycle.mapPlanning OrderPlanning.dismissDialog (TurnLifecycle.mapPlanning OrderPlanning.showSubmissionWarning ordinary) == ordinary)
                , expect "confirming submission accepts the warning state's drafts"
                    (TurnLifecycle.startSubmission 1 (TurnLifecycle.mapPlanning OrderPlanning.showSubmissionWarning ordinary) == TurnLifecycle.startSubmission 1 ordinary)
                ]

        _ ->
            [ "could not construct unload workflow fixture IDs" ]


planningExits : Phase -> Maybe UnloadPlanning
planningExits phase =
    TurnLifecycle.planning phase |> Maybe.andThen OrderPlanning.unloadPlanning


planningChoice : Phase -> Maybe UnloadChoice
planningChoice phase =
    TurnLifecycle.planning phase |> Maybe.andThen OrderPlanning.unloadChoice


expect : String -> Bool -> List String
expect message condition =
    if condition then
        []

    else
        [ message ]


outcomeChecks : List String
outcomeChecks =
    let
        decodeOutcome : JE.Value -> Result JD.Error (Maybe GameOutcome)
        decodeOutcome outcome =
            JE.object
                [ ( "data"
                  , JE.object
                        [ ( "turnNumber", JE.int 2 )
                        , ( "outcome", outcome )
                        , ( "submitted", JE.bool False )
                        , ( "opponentSubmitted", JE.bool False )
                        , ( "lastResolution", JE.null )
                        ]
                  )
                ]
                |> JD.decodeValue (Graphql.Document.decoder (SS.map .outcome Turn.selection))
    in
    List.concat
        [ expect "ongoing game outcomes decode as absent"
            (decodeOutcome JE.null == Ok Nothing)
        , expect "draw outcomes decode distinctly from an ongoing game"
            (decodeOutcome (JE.object [ ( "winner", JE.null ), ( "resigned", JE.bool False ), ( "inactive", JE.bool False ) ]) == Ok (Just GameOutcome.Draw))
        , expect "victory outcomes retain player 1 as the winner"
            (decodeOutcome (JE.object [ ( "winner", JE.string "PLAYER1" ), ( "resigned", JE.bool False ), ( "inactive", JE.bool False ) ])
                == Ok (Just (GameOutcome.Victory PlayerNumber.Player1))
            )
        , expect "resignation outcomes retain the opponent as the winner"
            (decodeOutcome (JE.object [ ( "winner", JE.string "PLAYER2" ), ( "resigned", JE.bool True ), ( "inactive", JE.bool False ) ])
                == Ok (Just (GameOutcome.Resignation PlayerNumber.Player2))
            )
        , expect "inactivity outcomes retain their winner and ending reason"
            (decodeOutcome (JE.object [ ( "winner", JE.string "PLAYER1" ), ( "resigned", JE.bool False ), ( "inactive", JE.bool True ) ])
                == Ok (Just (GameOutcome.Inactivity (Just PlayerNumber.Player1)))
            )
        , expect "simultaneous inactivity decodes as an inactivity draw"
            (decodeOutcome (JE.object [ ( "winner", JE.null ), ( "resigned", JE.bool False ), ( "inactive", JE.bool True ) ])
                == Ok (Just (GameOutcome.Inactivity Nothing))
            )
        , expect "victory outcomes retain player 2 as the winner"
            (decodeOutcome (JE.object [ ( "winner", JE.string "PLAYER2" ), ( "resigned", JE.bool False ), ( "inactive", JE.bool False ) ])
                == Ok (Just (GameOutcome.Victory PlayerNumber.Player2))
            )
        ]


currentTurnChecks : List String
currentTurnChecks =
    let
        initial : CurrentTurn.Model
        initial =
            CurrentTurn.init { turn = { number = 1, submitted = False, opponentSubmitted = False, outcome = Nothing, resolution = Nothing }, playbackFrames = [], acceptedPlan = Nothing }

        observation : CurrentTurn.Observation
        observation =
            { turn = { number = 1, submitted = True, opponentSubmitted = True, outcome = Nothing, resolution = Nothing }
            , playbackFrames = []
            , acceptedPlan = Just { orders = [], factoryPlan = Plan.empty }
            }

        pendingPoll : CurrentTurn.Model
        pendingPoll =
            { initial | refreshing = True }

        submitting : CurrentTurn.Model
        submitting =
            CurrentTurn.startSubmission pendingPoll
                |> Maybe.map .currentTurn
                |> Maybe.withDefault initial

        waiting : CurrentTurn.Model
        waiting =
            CurrentTurn.pollSucceeded observation submitting

        turn : Turn.Snapshot
        turn =
            observation.turn

        frames : List TurnPlayback.Frame
        frames =
            [ { depots = []
              , supplyCrates = []
              , departures = []
              , collisions = []
              , losses = []
              , sabotages = []
              , indirectImpacts = []
              , shots = []
              , durationMs = 180
              , units = []
              , visibleTiles = []
              }
            , { depots = []
              , supplyCrates = []
              , departures = []
              , collisions = []
              , losses = []
              , sabotages = []
              , indirectImpacts = []
              , shots = []
              , durationMs = 180
              , units = []
              , visibleTiles = [ { x = 1, y = 1 } ]
              }
            ]

        nextObservation : CurrentTurn.Observation
        nextObservation =
            { turn =
                turn
                    |> setTurnNumber 2
                    |> setTurnSubmitted False
                    |> setTurnOpponentSubmitted False
            , playbackFrames = frames
            , acceptedPlan = Nothing
            }

        advanced : CurrentTurn.Model
        advanced =
            CurrentTurn.pollSucceeded nextObservation waiting

        recovered : CurrentTurn.Model
        recovered =
            CurrentTurn.submissionFailed 1 "request failed" submitting

        unsubmittedObservation : CurrentTurn.Observation
        unsubmittedObservation =
            setObservationTurn (setTurnSubmitted False turn) observation

        failedPoll : CurrentTurn.Model
        failedPoll =
            CurrentTurn.pollFailed "poll failed" pendingPoll

        dismissedPoll : CurrentTurn.Model
        dismissedPoll =
            CurrentTurn.dismissError failedPoll

        monotonic : CurrentTurn.Model
        monotonic =
            CurrentTurn.pollSucceeded
                (observation
                    |> setObservationTurn
                        (turn
                            |> setTurnSubmitted False
                            |> setTurnOpponentSubmitted False
                        )
                )
                waiting

        finished : CurrentTurn.Model
        finished =
            CurrentTurn.pollSucceeded
                ({ observation | playbackFrames = [] }
                    |> setObservationTurn
                        (turn
                            |> setTurnNumber 2
                            |> setTurnSubmitted False
                            |> setTurnOutcome (Just (GameOutcome.Victory PlayerNumber.Player1))
                        )
                )
                waiting

        finishedOnRefresh : CurrentTurn.Model
        finishedOnRefresh =
            CurrentTurn.init
                { turn =
                    turn
                        |> setTurnOutcome (Just (GameOutcome.Victory PlayerNumber.Player1))
                        |> setTurnSubmitted False
                , playbackFrames = []
                , acceptedPlan = Nothing
                }

        resignation : CurrentTurn.Observation
        resignation =
            observation
                |> setObservationTurn
                    (turn
                        |> setTurnNumber 2
                        |> setTurnSubmitted False
                        |> setTurnOutcome (Just (GameOutcome.Resignation PlayerNumber.Player2))
                    )

        resigned : CurrentTurn.Model
        resigned =
            CurrentTurn.pollSucceeded resignation advanced

        resignationAnnounced : CurrentTurn.Model -> Bool
        resignationAnnounced current =
            let
                ended : CurrentTurn.Model
                ended =
                    CurrentTurn.pollSucceeded resignation current
            in
            (ended.outcome == resignation.turn.outcome)
                && CurrentTurn.introductionPending ended
                && (TurnLifecycle.playback ended.phase == Nothing)
                && (CurrentTurn.startSubmission ended == Nothing)
                && (TurnLifecycle.orders ended.phase == [])

        completePlayback : CurrentTurn.Model -> CurrentTurn.Model
        completePlayback current =
            case TurnLifecycle.tick 1000 current.phase of
                Just next ->
                    { current | phase = next.phase }

                Nothing ->
                    current

        introduced : CurrentTurn.Model
        introduced =
            completePlayback advanced

        replayed : Maybe { currentTurn : CurrentTurn.Model, frame : TurnPlayback.Frame }
        replayed =
            CurrentTurn.replay introduced

        replayFinished : Maybe CurrentTurn.Model
        replayFinished =
            Maybe.map (.currentTurn >> completePlayback) replayed

        refreshed : CurrentTurn.Model
        refreshed =
            CurrentTurn.init nextObservation

        replayRewinds : { currentTurn : CurrentTurn.Model, frame : TurnPlayback.Frame } -> Bool
        replayRewinds replay =
            (replay.frame.visibleTiles == [])
                && (replay.currentTurn.phase == advanced.phase)
                && (replay.currentTurn.number == 2)

        replayLocksPlanning : { currentTurn : CurrentTurn.Model, frame : TurnPlayback.Frame } -> Bool
        replayLocksPlanning replay =
            not (CurrentTurn.introductionPending replay.currentTurn)
                && (CurrentTurn.startSubmission replay.currentTurn == Nothing)
                && (CurrentTurn.replay replay.currentTurn == Nothing)
    in
    List.concat
        [ expect "inactivity interrupts playback and announces the ordinary win"
            (let
                timeout : CurrentTurn.Observation
                timeout =
                    { resignation | turn = setTurnOutcome (Just (GameOutcome.Inactivity (Just PlayerNumber.Player2))) resignation.turn }

                ended : CurrentTurn.Model
                ended =
                    CurrentTurn.pollSucceeded timeout advanced
             in
             (ended.outcome == timeout.turn.outcome) && CurrentTurn.introductionPending ended && (TurnLifecycle.playback ended.phase == Nothing) && (TurnLifecycle.orders ended.phase == [])
            )
        , expect "resignation interrupts planning, submission, waiting, and playback with an end card"
            (List.all resignationAnnounced [ CurrentTurn.acknowledgeIntroduction initial, submitting, waiting, advanced ])
        , expect "stale polls and submission responses cannot reverse resignation"
            ((CurrentTurn.pollSucceeded nextObservation resigned).outcome
                == resignation.turn.outcome
                && (CurrentTurn.submissionSucceeded 2 nextObservation resigned).outcome
                == resignation.turn.outcome
            )
        , expect "dismissed resignation stays dismissed"
            (not (CurrentTurn.introductionPending (CurrentTurn.pollSucceeded resignation (CurrentTurn.acknowledgeIntroduction resigned))))
        , expect "replay is absent on the first turn and during original playback"
            (not (CurrentTurn.canReplay initial) && CurrentTurn.replay initial == Nothing && CurrentTurn.replay advanced == Nothing)
        , expect "the completed turn is replayable only while its introduction is pending"
            (CurrentTurn.canReplay introduced && replayed /= Nothing)
        , expect "replay rewinds projected sight and starts the original animation"
            (Maybe.map replayRewinds replayed == Just True)
        , expect "replay locks planning, hides the introduction, and cannot restart mid-animation"
            (Maybe.map replayLocksPlanning replayed == Just True)
        , expect "replay finishes on the same introduction and supports repeated replay"
            (replayFinished == Just introduced && Maybe.andThen CurrentTurn.replay replayFinished == replayed)
        , expect "beginning the next turn permanently removes replay access for that introduction"
            (CurrentTurn.replay (CurrentTurn.acknowledgeIntroduction introduced)
                == Nothing
                && not
                    (CurrentTurn.canReplay
                        (CurrentTurn.pollSucceeded
                            (observation
                                |> setObservationTurn
                                    (turn
                                        |> setTurnNumber 2
                                        |> setTurnSubmitted False
                                    )
                            )
                            (CurrentTurn.acknowledgeIntroduction introduced)
                        )
                    )
            )
        , expect "same-turn polling preserves the retained replay frames"
            (CurrentTurn.replay (CurrentTurn.pollSucceeded { nextObservation | playbackFrames = [] } introduced) == replayed)
        , expect "refresh keeps replay available without starting playback automatically"
            (CurrentTurn.canReplay refreshed && TurnLifecycle.playback refreshed.phase == Nothing)
        , expect "the game conclusion does not offer next-turn replay"
            (CurrentTurn.replay { introduced | outcome = Just GameOutcome.Draw } == Nothing)
        , expect "the final result waits for playback before opening"
            (not (CurrentTurn.introductionPending { advanced | outcome = Just (GameOutcome.Victory PlayerNumber.Player1) }))
        , expect "finished games retain the authoritative winner and announce it"
            (finished.outcome == Just (GameOutcome.Victory PlayerNumber.Player1) && CurrentTurn.introductionPending finished)
        , expect "finished games cannot start another submission"
            (CurrentTurn.startSubmission finished == Nothing)
        , expect "refresh announces a finished game without replaying combat"
            (CurrentTurn.introductionPending finishedOnRefresh && TurnLifecycle.playback finishedOnRefresh.phase == Nothing)
        , expect "dismissed result stays dismissed during polling"
            (not
                (CurrentTurn.introductionPending
                    (CurrentTurn.pollSucceeded
                        (observation
                            |> setObservationTurn
                                (turn
                                    |> setTurnNumber 2
                                    |> setTurnSubmitted False
                                    |> setTurnOutcome (Just (GameOutcome.Victory PlayerNumber.Player1))
                                )
                        )
                        (CurrentTurn.acknowledgeIntroduction finished)
                    )
                )
            )
        , expect "planning starts with a turn introduction"
            (CurrentTurn.introductionPending initial)
        , expect "acknowledgment survives same-turn polling"
            (not
                (CurrentTurn.introductionPending
                    (CurrentTurn.pollSucceeded
                        (observation
                            |> setObservationTurn
                                (turn
                                    |> setTurnSubmitted False
                                    |> setTurnOpponentSubmitted False
                                )
                        )
                        (CurrentTurn.acknowledgeIntroduction initial)
                    )
                )
            )
        , expect "submitted turns do not show an introduction"
            (not (CurrentTurn.introductionPending (CurrentTurn.init observation)))
        , expect "new introduction waits until playback finishes"
            (not (CurrentTurn.introductionPending advanced)
                && CurrentTurn.introductionPending { advanced | phase = TurnLifecycle.beginPlanning OrderPlanning.init }
            )
        , expect "submission retains a poll already in flight"
            submitting.refreshing
        , expect "poll confirmation locks submission and clears in-flight status"
            (TurnLifecycle.planningLocked waiting.phase && not waiting.refreshing)
        , expect "late submission failures cannot unlock confirmed submission"
            (CurrentTurn.submissionFailed 1 "late failure" waiting == waiting)
        , expect "same-turn observations preserve monotonic submission flags"
            (monotonic.opponentSubmitted && TurnLifecycle.planningLocked monotonic.phase)
        , expect "new turn clears submission state and starts playback"
            (advanced.number == 2 && not advanced.opponentSubmitted && TurnLifecycle.playback advanced.phase /= Nothing)
        , expect "stale observations cannot replace the current turn"
            (CurrentTurn.pollSucceeded observation advanced == advanced)
        , expect "late success from an older turn cannot alter playback"
            (CurrentTurn.submissionSucceeded 1 observation advanced == advanced)
        , expect "matching submission failure restores planning and exposes the error"
            (not (TurnLifecycle.planningLocked recovered.phase) && recovered.error == Just (CurrentTurn.SubmissionError "request failed") && recovered.refreshing)
        , expect "poll failure clears in-flight status so polling can retry"
            (not failedPoll.refreshing && failedPoll.error == Just (CurrentTurn.PollError "poll failed"))
        , expect "same-turn polling recovery clears its connection error"
            ((CurrentTurn.pollSucceeded unsubmittedObservation failedPoll).error == Nothing)
        , expect "successful polling does not hide a failed submission that remains unsubmitted"
            ((CurrentTurn.pollSucceeded unsubmittedObservation recovered).error == recovered.error)
        , expect "a polling outage and recovery preserve an unconfirmed submission failure"
            ((recovered
                |> CurrentTurn.pollFailed "poll failed"
                |> CurrentTurn.pollSucceeded unsubmittedObservation
             ).error
                == recovered.error
            )
        , expect "poll confirmation clears a submission error once the server reports acceptance"
            ((CurrentTurn.pollSucceeded observation recovered).error == Nothing)
        , expect "retrying submission clears the previous error"
            (Maybe.map (.currentTurn >> .error) (CurrentTurn.startSubmission recovered) == Just Nothing)
        , expect "dismissing a submission error preserves recovered orders and phase"
            (CurrentTurn.dismissError recovered == CurrentTurn.setError Nothing recovered)
        , expect "dismissing an outage suppresses repeated failures until recovery"
            (dismissedPoll.error
                == Just CurrentTurn.DismissedPollError
                && (CurrentTurn.pollFailed "another connection failure" dismissedPoll).error
                == dismissedPoll.error
            )
        , expect "a new outage is shown after a dismissed outage recovers"
            ((dismissedPoll
                |> CurrentTurn.pollSucceeded unsubmittedObservation
                |> CurrentTurn.pollFailed "new outage"
             ).error
                == Just (CurrentTurn.PollError "new outage")
            )
        , expect "successful polling preserves an unsuccessful resignation"
            ((initial
                |> CurrentTurn.setError (Just (CurrentTurn.ResignationError "request failed"))
                |> CurrentTurn.pollFailed "poll failed"
                |> CurrentTurn.pollSucceeded unsubmittedObservation
             ).error
                == Just (CurrentTurn.ResignationError "request failed")
            )
        , expect "initialization never replays prior resolution"
            (TurnLifecycle.playback (CurrentTurn.init observation).phase == Nothing)
        ]


{-| Retain fixture continuation values. Tests that exercise broken assumptions
assert the diagnostic separately; application code must resolve both together.
-}
fixtureValue : InvariantCheck error value -> value
fixtureValue checked =
    let
        retainFixture : Maybe error -> value -> value
        retainFixture _ usable =
            usable
    in
    IC.resolve retainFixture checked
