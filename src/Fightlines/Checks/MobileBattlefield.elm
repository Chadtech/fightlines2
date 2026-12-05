port module Fightlines.Checks.MobileBattlefield exposing (main)

import Api.Enum.AmbushShape as AmbushShape
import Api.Enum.Direction as Direction
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.InactivityRenewalReason as RenewalReason
import Api.Enum.MapTheme as MapTheme
import Api.Enum.PlayerNumber as PlayerNumber
import Api.Enum.SpriteFacing as SpriteFacing
import Api.Enum.UnitKind as Kind
import Api.Scalar exposing (MapId(..))
import Browser
import Browser.Dom
import Error
import Fightlines.GameOrigin as GameOrigin
import Fightlines.Page.GamePage as GamePage
import Fightlines.Route as Route
import Fightlines.View.MobileBattlefield as MobileBattlefield
import Fightlines.View.OrderMenu as OrderMenu
import Game.BattlefieldNavigation as BattlefieldNavigation
import Game.BattlefieldSnapshot
    exposing
        ( Player
        )
import Game.Camera as Camera
import Game.Coordinate exposing (Coordinate)
import Game.CurrentTurn as CurrentTurn
import Game.Inactivity as Inactivity
import Game.Map as Map
import Game.Matchup as Matchup
import Game.Movement as Movement
import Game.OrderPlanning as OrderPlanning
import Game.Outcome as GameOutcome
import Game.PlannedOrder as PlannedOrder exposing (PlannedOrder)
import Game.Selection exposing (Selection(..), UnitInteraction(..))
import Game.Terrain as Terrain
import Game.Turn as Turn
import Game.TurnLifecycle as TurnLifecycle
import Game.TurnPlayback as TurnPlayback
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Location as Location
import Game.UnitId as UnitId exposing (UnitId)
import Game.UnitOrder as UnitOrder
import Game.View.Battlefield as Battlefield
import Game.View.Chat as ChatView
import Game.View.TurnControls as TurnControls
import LobbyId exposing (LobbyId)
import LocalStorage
import OperatingSystem
import Random
import SessionId
import Shared
import Time
import View.Dialog as Dialog


port results : List String -> Cmd msg


main : Program () () ()
main =
    Browser.application
        { init =
            \_ url key ->
                let
                    shared : Shared.Model
                    shared =
                        Shared.init
                            (Time.millisToPosix 1700000000000)
                            Time.utc
                            (Random.initialSeed 42)
                            SessionId.test
                            OperatingSystem.Unknown
                            { width = 852
                            , height = 393
                            }
                            LocalStorage.test
                            url
                            key

                    failures : List String
                    failures =
                        case
                            ( LobbyId.fromString "00000000000000000000000000000001"
                            , UnitId.parse "friendly"
                            , UnitId.parse "enemy"
                            )
                        of
                            ( Ok lobbyId, Ok friendlyId, Ok enemyId ) ->
                                checks lobbyId
                                    friendlyId
                                    enemyId
                                    shared

                            _ ->
                                [ "invalid mobile battlefield fixture identifiers" ]
                in
                ( ()
                , results failures
                )
        , update =
            \_ model ->
                ( model
                , Cmd.none
                )
        , subscriptions = \_ -> Sub.none
        , view =
            \_ ->
                { title = "mobile battlefield checks"
                , body = []
                }
        , onUrlChange = \_ -> ()
        , onUrlRequest = \_ -> ()
        }


checks : LobbyId -> UnitId -> UnitId -> Shared.Model -> List String
checks lobbyId friendlyId enemyId shared =
    let
        you : Player
        you =
            { name = "commander"
            , playerNumber = PlayerNumber.Player1
            , isYou = True
            }

        opponent : Player
        opponent =
            { name = "opponent"
            , playerNumber = PlayerNumber.Player2
            , isYou = False
            }

        flags : GamePage.Flags
        flags =
            { messages = []
            , matchup = { you = you, opponent = opponent }
            , snapshot =
                { inactivity = Inactivity.Disabled
                , cash = Nothing
                , battlefield =
                    { name = "mobile fixture"
                    , mapType = MapId "fixture"
                    , unitStats = []
                    , players = [ you, opponent ]
                    , map =
                        Map.fromFeatures
                            { width = 4
                            , height = 4
                            , baseTile = Terrain.Plain
                            , theme = MapTheme.GreenForest
                            , features = []
                            }
                    , units =
                        [ unit friendlyId PlayerNumber.Player1 0
                        , unit enemyId PlayerNumber.Player2 3
                        ]
                    , depots = []
                    , supplyCrates = []
                    , visibleTiles = []
                    }
                , supplyRules =
                    { depotCapacity = 100
                    , crateCapacity = 10
                    , fuelDepotCapacity = 100
                    , fuelDrumCapacity = 10
                    }
                , movementRules =
                    [ { kind = Kind.Infantry
                      , budget = 8
                      , terrainCosts =
                            [ { terrain = Terrain.Plain
                              , cost = 2
                              }
                            ]
                      , roadFuelPerTile = 0
                      , roadFuelPerCargoSlot = 0
                      }
                    ]
                , turn =
                    { number = 1
                    , outcome = Nothing
                    , submitted = False
                    , opponentSubmitted = False
                    , resolution = Nothing
                    }
                , playbackFrames = []
                }
            }

        initial : GamePage.Model
        initial =
            GamePage.init shared GameOrigin.DirectEntry flags
                |> Tuple.first
                |> step GamePage.WelcomeBriefingDismissed

        step : GamePage.Msg -> GamePage.Model -> GamePage.Model
        step msg model =
            GamePage.superUpdate lobbyId msg model |> Tuple.first

        portrait : GamePage.Model
        portrait =
            step (GamePage.WindowResized { width = 393, height = 852 }) initial

        landscapeAgain : GamePage.Model
        landscapeAgain =
            portrait
                |> step GamePage.RotationNoticeCanceled
                |> step (GamePage.WindowResized shared.screenSize)

        ready : GamePage.Model
        ready =
            { initial | currentTurn = CurrentTurn.acknowledgeIntroduction initial.currentTurn }

        awaitingActivity : GamePage.Model
        awaitingActivity =
            observeInactivity (Just 30) ready

        observeInactivity : Maybe Int -> GamePage.Model -> GamePage.Model
        observeInactivity remaining model =
            step
                (GamePage.PollStatusResponseReceived 0
                    (Ok
                        { inactivity = Inactivity.Enabled remaining
                        , number = 1
                        , outcome = Nothing
                        , submitted = False
                        , opponentSubmitted = False
                        }
                    )
                )
                model

        leavesInactivityAlone : GamePage.Msg -> Bool
        leavesInactivityAlone msg =
            (step msg awaitingActivity).session == awaitingActivity.session

        acceptsActivityReport : GamePage.Model -> Bool
        acceptsActivityReport model =
            let
                response : GamePage.Msg
                response =
                    GamePage.InactivityRenewalResponseReceived
                        { sequence = 1
                        , turnNumber = 1
                        , reason = RenewalReason.UserInteraction
                        }
                        (Ok
                            { inactivity = Inactivity.Enabled Nothing
                            , number = 1
                            , outcome = Nothing
                            , submitted = False
                            , opponentSubmitted = False
                            }
                        )
            in
            (Maybe.map Dialog.htmlId (GamePage.dialog model) == Just "game-inactivity-warning")
                && (GamePage.dialog (step response model) == Nothing)

        afterWarningAcknowledgment : GamePage.Model
        afterWarningAcknowledgment =
            step GamePage.StillHereClicked awaitingActivity

        select : UnitId -> GamePage.Model -> GamePage.Model
        select id =
            step (GamePage.BattlefieldMsg (Battlefield.ClickedUnit id { detail = 1 }))

        selected : GamePage.Model
        selected =
            select friendlyId ready

        holdPositionPick : GamePage.Msg
        holdPositionPick =
            GamePage.OrderMenuMsg
                (OrderMenu.OrderPicked friendlyId UnitOrder.HoldPosition)

        differentUnitSelected : GamePage.Model
        differentUnitSelected =
            ready
                |> GamePage.setUnits
                    [ unit friendlyId PlayerNumber.Player1 0
                    , unit enemyId PlayerNumber.Player1 3
                    ]
                |> select friendlyId
                |> select enemyId

        ignoresDelayedOrderPick : GamePage.Model -> Bool
        ignoresDelayedOrderPick model =
            let
                before : GamePage.Model
                before =
                    observeInactivity Nothing model

                after : GamePage.Model
                after =
                    step holdPositionPick before
            in
            (after.currentTurn == before.currentTurn)
                && (after.planningReports == before.planningReports)
                && (after.session == before.session)

        matchingOrderPickRenewsActivity : Bool
        matchingOrderPickRenewsActivity =
            let
                before : GamePage.Model
                before =
                    observeInactivity Nothing selected
            in
            (step holdPositionPick before).session /= before.session

        missingSelectedUnit : GamePage.Model
        missingSelectedUnit =
            selected
                |> GamePage.setUnits []
                |> step holdPositionPick

        moving : GamePage.Model
        moving =
            step (GamePage.OrderMenuMsg (OrderMenu.OrderPicked friendlyId UnitOrder.Move)) selected

        details : GamePage.Model
        details =
            step (GamePage.MobileTabClicked MobileBattlefield.Details) moving

        orders : GamePage.Model
        orders =
            step (GamePage.MobileTabNavigationPressed MobileBattlefield.Orders) details

        desktopShared : Shared.Model
        desktopShared =
            { shared | screenSize = { width = 1440, height = 900 } }

        desktop : GamePage.Model
        desktop =
            moving
                |> step (GamePage.WindowResized desktopShared.screenSize)

        mobileAgain : GamePage.Model
        mobileAgain =
            desktop
                |> step (GamePage.WindowResized shared.screenSize)

        android : GamePage.Model
        android =
            GamePage.setShared
                { shared | operatingSystem = OperatingSystem.Android }
                moving

        androidResized : GamePage.Model
        androidResized =
            step (GamePage.WindowResized desktopShared.screenSize)
                android

        playbackFrame : TurnPlayback.Frame
        playbackFrame =
            { units = ready.units
            , visibleTiles = ready.visibleTiles
            , depots = []
            , supplyCrates = []
            , departures = []
            , collisions = []
            , losses = []
            , sabotages = []
            , indirectImpacts = []
            , shots = []
            , durationMs = 180
            }

        mobileCamera : TurnLifecycle.PlaybackCamera
        mobileCamera =
            { camera =
                { zoom = 1.25
                , offset = { x = 50, y = -25 }
                }
            , target = { zoom = 1.2, offset = { x = 48, y = -24 } }
            , pan = Just { from = { zoom = 1.5, offset = { x = 75, y = -30 } }, elapsedMs = 100 }
            }

        playbackResized : Bool
        playbackResized =
            case TurnLifecycle.startTurn False [ playbackFrame, playbackFrame ] of
                TurnLifecycle.Playing playing ->
                    let
                        currentTurn : CurrentTurn.Model
                        currentTurn =
                            ready.currentTurn
                                |> CurrentTurn.setPhase
                                    (TurnLifecycle.Playing
                                        (TurnLifecycle.setPlaybackCamera
                                            (Just mobileCamera)
                                            playing
                                        )
                                    )

                        resized : GamePage.Model
                        resized =
                            { ready | currentTurn = currentTurn }
                                |> step (GamePage.WindowResized desktopShared.screenSize)

                        desktopCamera : TurnLifecycle.PlaybackCamera
                        desktopCamera =
                            { camera =
                                { zoom = 1
                                , offset = { x = 40, y = -20 }
                                }
                            , target = { zoom = 1, offset = { x = 40, y = -20 } }
                            , pan = Just { from = { zoom = 1, offset = { x = 50, y = -20 } }, elapsedMs = 100 }
                            }
                    in
                    case resized.currentTurn.phase of
                        TurnLifecycle.Playing next ->
                            (next.camera == Just desktopCamera)
                                && (next.animation == playing.animation)

                        _ ->
                            False

                _ ->
                    False

        desktopPlanning : GamePage.Model
        desktopPlanning =
            select friendlyId
                (GamePage.setShared desktopShared ready)
                |> step (GamePage.OrderMenuMsg (OrderMenu.OrderPicked friendlyId UnitOrder.Move))

        desktopHelp : GamePage.Model
        desktopHelp =
            step (GamePage.OrderMenuMsg OrderMenu.InfoClicked)
                (select friendlyId (GamePage.setShared desktopShared ready))

        helped : GamePage.Model
        helped =
            step (GamePage.OrderMenuMsg OrderMenu.InfoClicked) moving

        closed : GamePage.Model
        closed =
            step GamePage.InspectorCloseClicked orders

        enemy : GamePage.Model
        enemy =
            select enemyId (step GamePage.InspectorCloseClicked details)

        nextFriendly : GamePage.Model
        nextFriendly =
            select friendlyId enemy

        submissionRequested : GamePage.Model
        submissionRequested =
            step (GamePage.TurnControlsMsg TurnControls.SubmitClicked) ready

        warnedBeforeSubmission : Bool
        warnedBeforeSubmission =
            case submissionRequested.currentTurn.phase of
                TurnLifecycle.Planning (OrderPlanning.ConfirmingSubmission _) ->
                    True

                _ ->
                    False

        surrenderRequested : GamePage.Model
        surrenderRequested =
            step (GamePage.TurnControlsMsg TurnControls.SurrenderClicked) ready

        saved : GamePage.Model
        saved =
            step
                (GamePage.OrderMenuMsg
                    (OrderMenu.OrderPicked friendlyId UnitOrder.HoldPosition)
                )
                selected

        savedThenClosed : GamePage.Model
        savedThenClosed =
            step GamePage.InspectorCloseClicked saved

        dismountShortcutCenters : Bool
        dismountShortcutCenters =
            let
                exit : Coordinate
                exit =
                    { x = 0, y = 1 }

                truckOrder : PlannedOrder
                truckOrder =
                    { unitId = friendlyId
                    , action =
                        PlannedOrder.Unload
                            { position = { x = 0, y = 0 }
                            , unloads =
                                [ { unitId = enemyId, destination = exit }
                                ]
                            }
                    }

                currentTurn : CurrentTurn.Model
                currentTurn =
                    CurrentTurn.setPhase
                        (TurnLifecycle.Planning
                            (OrderPlanning.setOrders
                                [ truckOrder ]
                                OrderPlanning.init
                            )
                        )
                        ready.currentTurn

                viewport : Camera.Viewport
                viewport =
                    { size = { x = 852, y = 345 }
                    , bottomInset = 0
                    , rightInset = 0
                    }

                before : GamePage.Model
                before =
                    { ready
                        | currentTurn = currentTurn
                        , battlefieldViewport =
                            Just
                                { origin = { x = 0, y = 0 }
                                , camera = viewport
                                , mobileRailInset = 0
                                }
                    }
                        |> GamePage.setUnits
                            [ unit friendlyId PlayerNumber.Player1 0
                                |> Unit.setKind Kind.Truck
                            , unit enemyId PlayerNumber.Player1 1
                                |> Unit.setLocation (Location.Aboard friendlyId)
                            ]

                after : GamePage.Model
                after =
                    step GamePage.NextUnorderedUnitKeyPressed before

                expectedCamera : Camera.Camera
                expectedCamera =
                    BattlefieldNavigation.camera before.navigation
                        |> Camera.centerOn
                            Battlefield.projection
                            viewport
                            before.map
                            exit
            in
            case TurnLifecycle.selection after.currentTurn.phase of
                Just (UnitSelection infantry) ->
                    (infantry.id == enemyId)
                        && (BattlefieldNavigation.camera after.navigation == expectedCamera)

                _ ->
                    False

        unloadWithMissingRule : GamePage.Model
        unloadWithMissingRule =
            let
                truck : Unit
                truck =
                    unit friendlyId PlayerNumber.Player1 0
                        |> Unit.setKind Kind.Truck

                passenger : Unit
                passenger =
                    unit enemyId PlayerNumber.Player1 1
                        |> Unit.setLocation (Location.Aboard friendlyId)

                missingRule : GamePage.Model
                missingRule =
                    { ready | movementRules = [] }
            in
            missingRule
                |> GamePage.setUnits [ truck, passenger ]
                |> select friendlyId
                |> step (GamePage.OrderMenuMsg (OrderMenu.OrderPicked friendlyId UnitOrder.HoldPosition))

        unloadViolation : OrderPlanning.InvariantViolation
        unloadViolation =
            OrderPlanning.MovementInvariantViolated
                (Movement.RuleNotFound { unitId = enemyId, kind = Kind.Infantry })

        orphanedPassenger : Unit
        orphanedPassenger =
            unit enemyId PlayerNumber.Player1 3
                |> Unit.setLocation (Location.Aboard enemyId)

        failedPreparation : GamePage.Model
        failedPreparation =
            savedThenClosed
                |> GamePage.setUnits
                    [ unit friendlyId PlayerNumber.Player1 0
                    , orphanedPassenger
                    ]
                |> step (GamePage.TurnControlsMsg TurnControls.SubmitClicked)

        reportTime : Int
        reportTime =
            Time.posixToMillis shared.now + 1000

        reportTick : Int -> GamePage.Model -> GamePage.Model
        reportTick millis =
            step (GamePage.PlanningErrorReportTick (Time.millisToPosix millis))

        reported : GamePage.Model
        reported =
            reportTick reportTime failedPreparation

        repeatedFailure : GamePage.Model
        repeatedFailure =
            reported
                |> step (GamePage.TurnControlsMsg TurnControls.SubmitClicked)

        distinctFailure : GamePage.Model
        distinctFailure =
            let
                fresh : GamePage.Model
                fresh =
                    { ready | movementRules = [], planningReports = repeatedFailure.planningReports }
            in
            fresh
                |> select friendlyId
                |> step (GamePage.OrderMenuMsg (OrderMenu.OrderPicked friendlyId UnitOrder.Move))

        resolvedFlags : GamePage.Flags
        resolvedFlags =
            let
                { snapshot } =
                    flags

                turn : Turn.Snapshot
                turn =
                    snapshot.turn
            in
            { flags
                | snapshot =
                    { snapshot
                        | turn = { turn | number = 2 }
                        , playbackFrames =
                            [ { durationMs = 0
                              , units = []
                              , departures = []
                              , collisions = []
                              , losses = []
                              , sabotages = []
                              , indirectImpacts = []
                              , shots = []
                              , visibleTiles = []
                              , depots = []
                              , supplyCrates = []
                              }
                            ]
                    }
            }

        advanced : GamePage.Model
        advanced =
            step (GamePage.PollResponseReceived (Ok resolvedFlags.snapshot)) savedThenClosed

        advancedWithReports : GamePage.Model
        advancedWithReports =
            step (GamePage.PollResponseReceived (Ok resolvedFlags.snapshot)) distinctFailure

        resigned : GamePage.Model
        resigned =
            let
                { snapshot } =
                    resolvedFlags

                turn : Turn.Snapshot
                turn =
                    snapshot.turn
            in
            step
                (GamePage.PollResponseReceived
                    (Ok
                        { snapshot
                            | turn = { turn | outcome = Just (GameOutcome.Resignation PlayerNumber.Player1) }
                            , playbackFrames = []
                        }
                    )
                )
                savedThenClosed

        battlefieldElement : Browser.Dom.Element
        battlefieldElement =
            { scene =
                { width = 852
                , height = 393
                }
            , viewport =
                { x = 0
                , y = 0
                , width = 852
                , height = 393
                }
            , element =
                { x = 0
                , y = 48
                , width = 852
                , height = 345
                }
            }

        measuredWithoutSelection : GamePage.Model
        measuredWithoutSelection =
            step (GamePage.BattlefieldSizeReceived (Ok battlefieldElement)) ready

        viewportWithoutSelection : Bool
        viewportWithoutSelection =
            case measuredWithoutSelection.battlefieldViewport of
                Just viewport ->
                    (viewport.origin == { x = 0, y = 48 })
                        && (viewport.camera.size == { x = 852, y = 345 })
                        && (viewport.camera.bottomInset == 0)
                        && (viewport.camera.rightInset == 0)

                Nothing ->
                    False

        choosingMove : Bool
        choosingMove =
            case TurnLifecycle.selection moving.currentTurn.phase of
                Just (UnitSelection { interaction }) ->
                    case interaction of
                        ChoosingMove _ ->
                            True

                        _ ->
                            False

                _ ->
                    False
    in
    List.concat
        [ expect "an order pick from the previous menu cannot order the newly selected unit"
            ((TurnLifecycle.planning differentUnitSelected.currentTurn.phase
                |> Maybe.andThen OrderPlanning.orderMenuUnitId
             )
                == Just enemyId
                && ignoresDelayedOrderPick differentUnitSelected
            )
        , expect "an order pick from a closed menu does not report a planning error"
            (ignoresDelayedOrderPick
                (step (GamePage.OrderMenuMsg OrderMenu.CancelClicked) selected)
            )
        , expect "an order pick from the active menu renews activity"
            matchingOrderPickRenewsActivity
        , expect "an order pick from the active menu reports a missing unit"
            (List.map .violation missingSelectedUnit.planningReports.pending
                == [ OrderPlanning.PlanningUnitNotFound friendlyId ]
            )
        , expect "the matchup identifies the viewer even when they are player two"
            (Matchup.fromPlayers
                [ { you | isYou = False }
                , { opponent | isYou = True }
                ]
                == Ok
                    { you = { opponent | isYou = True }
                    , opponent = { you | isYou = False }
                    }
            )
        , expect "the matchup rejects a missing opponent"
            (Matchup.fromPlayers [ you ]
                == Err "the game roster must contain one player on your side and one opponent."
            )
        , expect "the matchup rejects two players on the same side"
            (Matchup.fromPlayers [ you, { opponent | playerNumber = you.playerNumber } ]
                == Err "the game roster assigned both players to the same side."
            )
        , expect "wide viewports use the desktop layout"
            (not (Shared.isMobileView desktop.shared))
        , expect "switching to desktop updates the navigation zoom cap"
            (desktop.navigation /= moving.navigation)
        , expect "switching to desktop clamps the held playback camera"
            playbackResized
        , expect "resizing to desktop and back preserves draft orders and navigation"
            ((desktop.currentTurn == moving.currentTurn)
                && (mobileAgain.currentTurn == moving.currentTurn)
                && (mobileAgain.navigation == moving.navigation)
            )
        , expect "wide viewports on Android retain mobile layout and zoom"
            ((androidResized.shared.screenSize == desktopShared.screenSize)
                && Shared.isMobileView androidResized.shared
                && (androidResized.navigation == android.navigation)
            )
        , expect "desktop order selection retains the ordinary planning flow"
            (desktopPlanning.currentTurn == moving.currentTurn)
        , expect "desktop order help still opens its planning dialog"
            (GamePage.dialog desktopHelp /= Nothing)
        , expect "portrait uses an independent rotation dialog"
            (Maybe.map Dialog.htmlId (GamePage.dialog portrait)
                == Just "mobile-rotation-notice"
            )
        , expect "landscape does not show the rotation notice"
            (Maybe.map Dialog.htmlId (GamePage.dialog initial)
                /= Just "mobile-rotation-notice"
            )
        , expect "rotation and cancel preserve the pending page dialog"
            (Maybe.map Dialog.htmlId (GamePage.dialog landscapeAgain)
                == Maybe.map Dialog.htmlId (GamePage.dialog initial)
            )
        , expect "mobile viewport updates without a mounted selection panel" viewportWithoutSelection
        , expect "hover, focus, dialog open, resize, and polling leave the inactivity clock alone"
            (List.all leavesInactivityAlone
                [ GamePage.BattlefieldMsg (Battlefield.MouseOverUnit friendlyId)
                , GamePage.FocusCompleted (Ok ())
                , GamePage.ChatMsg ChatView.DialogOpened
                , GamePage.WindowResized desktopShared.screenSize
                , GamePage.CurrentTurnMsg CurrentTurn.PollTimerElapsed
                ]
            )
        , expect "selecting a unit renews activity during a warning"
            (acceptsActivityReport (select friendlyId awaitingActivity))
        , expect "typing in chat renews activity during a warning"
            (acceptsActivityReport
                (step (GamePage.ChatMsg (ChatView.TextChanged "hi")) awaitingActivity)
            )
        , expect "acknowledging the warning renews activity"
            (acceptsActivityReport afterWarningAcknowledgment)
        , expect "direct submission retains the missing-orders warning" warnedBeforeSubmission
        , expect "opening an unload checklist queues the passenger rule error without a checkbox event"
            ((Maybe.map Dialog.htmlId (GamePage.dialog unloadWithMissingRule) == Just "unload-passengers")
                && (unloadWithMissingRule.shared.errors.errors == [ Error.OrderPlanningInvariantViolated unloadViolation ])
                && (unloadWithMissingRule.planningReports.pending == [ { turnNumber = 1, violation = unloadViolation } ])
            )
        , expect "a missing default hold leaves saved drafts editable and reports the unit"
            ((failedPreparation.currentTurn.phase == savedThenClosed.currentTurn.phase)
                && (failedPreparation.currentTurn.error /= Nothing)
                && (failedPreparation.shared.errors.errors
                        == [ Error.OrderPlanningInvariantViolated (OrderPlanning.OrderUnitHasNoPosition enemyId) ]
                   )
            )
        , expect "a planning violation is queued once even when the action fails again after sending"
            ((List.length failedPreparation.planningReports.pending == 1)
                && List.isEmpty repeatedFailure.planningReports.pending
                && (repeatedFailure.shared.errors == failedPreparation.shared.errors)
            )
        , expect "another violation waits for the reporting interval"
            ((List.length distinctFailure.planningReports.pending == 1)
                && ((reportTick (reportTime + 59999) distinctFailure).planningReports
                        == distinctFailure.planningReports
                   )
                && List.isEmpty (reportTick (reportTime + 60000) distinctFailure).planningReports.pending
            )
        , expect "advancing the turn resets deduplication and preserves queued reports"
            (List.isEmpty advancedWithReports.planningReports.seen
                && (advancedWithReports.planningReports.pending == distinctFailure.planningReports.pending)
                && (advancedWithReports.planningReports.nextSendAt == distinctFailure.planningReports.nextSendAt)
            )
        , expect "a new resolved turn with one frame displays the snapshot board and records a single error"
            ((advanced.currentTurn.number == 2)
                && (advanced.units == resolvedFlags.snapshot.battlefield.units)
                && (TurnLifecycle.playback advanced.currentTurn.phase == Nothing)
                && ((step (GamePage.PollResponseReceived (Ok resolvedFlags.snapshot)) advanced).shared.errors.errors
                        == [ Error.TurnPlaybackInvariantViolated (TurnPlayback.TooFewFrames { resolvedTurn = 1, frameCount = 1 }) ]
                   )
            )
        , expect "resignation needs no new playback frames"
            ((resigned.currentTurn.outcome /= Nothing) && List.isEmpty resigned.shared.errors.errors)
        , expect "surrender opens confirmation without changing the turn"
            ((GamePage.dialog surrenderRequested /= Nothing)
                && (surrenderRequested.currentTurn == ready.currentTurn)
            )
        , expect "closing the rail preserves saved orders"
            (not (List.isEmpty (TurnLifecycle.orders saved.currentTurn.phase))
                && (TurnLifecycle.orders savedThenClosed.currentTurn.phase == TurnLifecycle.orders saved.currentTurn.phase)
            )
        , expect "friendly selection opens orders" (selected.mobileTab == MobileBattlefield.Orders)
        , expect "period centers the camera on the selected infantry's planned exit"
            dismountShortcutCenters
        , expect "fixture enters route planning" choosingMove
        , expect "details preserves active route planning" ((details.mobileTab == MobileBattlefield.Details) && (details.currentTurn == moving.currentTurn))
        , expect "returning to orders preserves active route planning" ((orders.mobileTab == MobileBattlefield.Orders) && (orders.currentTurn == moving.currentTurn))
        , expect "mobile order help preserves active route planning" (helped.currentTurn == moving.currentTurn && GamePage.dialog helped /= Nothing)
        , expect "close deselects the unit" (TurnLifecycle.selection closed.currentTurn.phase == Nothing)
        , expect "enemy selection opens details" (enemy.mobileTab == MobileBattlefield.Details)
        , expect "selecting a friendly unit again resets to orders" (nextFriendly.mobileTab == MobileBattlefield.Orders)
        ]


expect : String -> Bool -> List String
expect label passes =
    if passes then
        []

    else
        [ label ]


unit : UnitId -> PlayerNumber.PlayerNumber -> Int -> Unit
unit id playerNumber x =
    { id = id
    , playerNumber = playerNumber
    , kind = Kind.Infantry
    , direction = Just Direction.North
    , spriteFacing = SpriteFacing.Right
    , entrenchment = Entrenchment.Exposed
    , destroyed = False
    , combatFacing = Nothing
    , combatState = Nothing
    , cargoCapacity = 0
    , location =
        Location.OnMap
            { x = x
            , y = 0
            }
    , combatRules =
        { range = 1
        , indirectRange = 0
        , shape = AmbushShape.Line
        , damage = 4
        , readinessCost = 2
        , digInCost = 16
        , shotCost = 2
        }
    , resources =
        Just
            { exhaustionTurnsRemaining = Nothing
            , hitPoints =
                { current = 16
                , maximum = 16
                }
            , supplies =
                { current = 64
                , maximum = 64
                , upkeepPerTurn = 1
                , roughTerrainSurcharge = 0
                , movementPerTile = 1
                }
            , fuel = Nothing
            , supplyCargo = []
            }
    }
