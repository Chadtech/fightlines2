module Game.TurnPlayback exposing
    ( CombatExchange
    , Encounter(..)
    , Frame
    , FrameTransition
    , ImpactEncounter
    , InvariantViolation(..)
    , Loss
    , LossCause(..)
    , LossEvent
    , MapView(..)
    , MovementCollision
    , Panel
    , Playback
    , Presentation(..)
    , SabotageEncounter
    , Saboteur(..)
    , TargetHit
    , acknowledgeLoss
    , activeEncounter
    , cameraPositions
    , collisionInProgress
    , combat
    , combatFacing
    , continueCombat
    , focusPositions
    , frameTransitionsDuringTick
    , hasCombatSpotlightCue
    , init
    , initial
    , lossEvent
    , losses
    , movingPositions
    , panels
    , selection
    , setFrameLosses
    , setFrameShots
    , setFrameUnits
    , setMapView
    , spotlight
    , start
    , tick
    , tickUntilLoss
    , unitOpacity
    , visibleCollisions
    , visibleIndirectImpacts
    , visibleShots
    )

import Api.Enum.AmbushBonus as AmbushBonus exposing (AmbushBonus)
import Api.Enum.CombatKind as CombatKind exposing (CombatKind)
import Api.Enum.Direction exposing (Direction)
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.UnitKind as UnitKind
import Api.Object
import Api.Object.CarrierUnitLoss as CarrierLossApi
import Api.Object.CombatUnitLoss as CombatLossApi
import Api.Object.ConcealedIndirectFireUnitLoss as ConcealedLossApi
import Api.Object.ExhaustedUnitLoss as ExhaustionLossApi
import Api.Object.GameSnapshot as GameApi
import Api.Object.MovementCollision as CollisionApi
import Api.Object.TurnFrame as FrameApi
import Api.Object.TurnResolution as ResolutionApi
import Api.Object.UnitDeparture as DepartureApi
import Api.Union
import Api.Union.DirectUnitLoss as DirectLossApi
import Api.Union.UnitLoss as LossApi
import Game.Building as Building exposing (Building)
import Game.CombatFacing exposing (CombatFacing)
import Game.CombatHealth as CombatHealth exposing (CombatHealth)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.Direction as Direction
import Game.IndirectImpact as IndirectImpact exposing (IndirectImpact)
import Game.Shot as Shot exposing (Shot)
import Game.SpriteFacing as SpriteFacing
import Game.Supply as Supply
import Game.Unit as Unit exposing (Unit)
import Game.Unit.Location exposing (Location)
import Game.UnitId as UnitId exposing (UnitId)
import Graphql.SelectionSet as SS exposing (SelectionSet)
import InvariantCheck as IC exposing (InvariantCheck)
import Point exposing (Point)
import Util.List as ListUtil


type alias Frame =
    { losses : List Loss
    , durationMs : Int
    , units : List Unit
    , departures : List Departure
    , collisions : List MovementCollision
    , indirectImpacts : List IndirectImpact
    , sabotages : List Coordinate
    , shots : List Shot
    , visibleTiles : List Coordinate
    , depots : List Building
    , supplyCrates : List Supply.GroundCrate
    }


type InvariantViolation
    = TooFewFrames { resolvedTurn : Int, frameCount : Int }


type alias Departure =
    { unitId : UnitId
    , direction : Direction
    }


type alias MovementCollision =
    { firstUnitId : UnitId
    , secondUnitId : UnitId
    , firstApproach : Maybe Direction
    , secondApproach : Maybe Direction
    }


type alias CollisionPositions =
    { first : Coordinate
    , second : Coordinate
    }


type Encounter
    = Exchange CombatExchange
    | Impact ImpactEncounter
    | Sabotage SabotageEncounter
    | Exhaustion Unit


type alias SabotageEncounter =
    { building : Building
    , saboteur : Saboteur
    }


type Saboteur
    = TankSaboteur Unit
    | InfantrySaboteur
    | UnseenSaboteur


{-| One landing scene combines target and building damage while retaining every
observed firing participant. Concealed origins have no entry in attackers.
The target retains the full health change. Target hits retain each shell's
transition and observed shooter in presentation order.
-}
type alias ImpactEncounter =
    { destination : Coordinate
    , attackers : List IndirectImpact.Attacker
    , target : Maybe IndirectImpact.Target
    , targetHits : List TargetHit
    , building : Maybe IndirectImpact.BuildingImpact
    }


type alias TargetHit =
    { health : CombatHealth
    , attackerId : Maybe UnitId
    }


type alias Playback =
    { current : Frame
    , remaining : List PreparedFrame
    , elapsed : Float
    , presentation : Presentation
    , acknowledgedLosses : List UnitId
    , movement : FrameMovement
    }


{-| Movement is prepared once for each authoritative boundary. Its elapsed time
excludes the current frame's local clock, so pauses need no timeline changes.
-}
type alias FrameMovement =
    { segments : List MovementSegment
    , cameraPositions : List Point
    }


type alias MovementSegment =
    { unitId : UnitId
    , edge : MovementEdge
    , durationMs : Float
    , elapsedMs : Float
    }


{-| A combined volley retains its final snapshot, but entering it still uses
the opening frame's duration. Keep that arrival delay with the prepared frame.
-}
type alias PreparedFrame =
    { frame : Frame
    , arrivalDurationMs : Int
    , movement : FrameMovement
    }


type alias PreparedTurn =
    { current : PreparedFrame
    , remaining : List PreparedFrame
    }


{-| Time already traveled toward each unit's next arrival, before the current
shared frame. Other units' arrivals must not restart that edge's clock.
-}
type alias MovementElapsed =
    { unitId : UnitId
    , elapsedMs : Float
    }


type Presentation
    = Battlefield
    | CollisionHold { elapsedMs : Float }
    | Combat CombatFocus
    | Deaths { focus : CombatFocus, frame : Frame, elapsed : Float }


type alias CombatFocus =
    { remaining : List Encounter
    , before : Frame
    , stage : CombatStage
    }


type CombatStage
    = Spotlighting { encounter : Encounter, elapsed : Float }
    | ShowingPanels Panel


type MapView
    = CardVisible
    | SeeingMap


type alias Panel =
    { encounter : Encounter
    , elapsed : Float
    , mapView : MapView
    }


type alias CombatExchange =
    { kind : CombatKind
    , attacker : Unit
    , target : Unit
    , attackerHealth : CombatHealth
    , targetHealth : CombatHealth
    , targetFired : Bool
    , attackerFlankBonus : Bool
    , targetFlankBonus : Bool
    , attackerAmbushBonus : AmbushBonus
    , targetAmbushBonus : AmbushBonus
    }


type LossPolicy
    = AwaitAcknowledgment
    | ContinueAutomatically


type alias Loss =
    { unit : Unit
    , cause : LossCause
    }


type LossCause
    = Destroyed CombatKind Unit
    | ConcealedIndirectFire
    | SuppliesExhausted
    | CarrierLost Unit LossCause


setPresentation : Presentation -> Playback -> Playback
setPresentation presentation model =
    { model | presentation = presentation }


setElapsed : Float -> Playback -> Playback
setElapsed elapsed model =
    { model | elapsed = elapsed }


setFrameLosses : List Loss -> Frame -> Frame
setFrameLosses recordedLosses model =
    { model | losses = recordedLosses }


setFrameShots : List Shot -> Frame -> Frame
setFrameShots shots model =
    { model | shots = shots }


setFrameUnits : List Unit -> Frame -> Frame
setFrameUnits units model =
    { model | units = units }


setCombatFocusStage : CombatStage -> CombatFocus -> CombatFocus
setCombatFocusStage stage model =
    { model | stage = stage }


{-| Recorded causes supply meaning; the held board determines when each casualty
is ready for acknowledgment. Portraits never introduce concealed battlefield units.
-}
losses : Playback -> List Loss
losses playback =
    let
        frame : Frame
        frame =
            lossFrame playback

        pending : Loss -> Maybe Loss
        pending loss =
            let
                displayedCasualty : Unit -> Bool
                displayedCasualty unit =
                    (unit.id == loss.unit.id) && Unit.isDying unit
            in
            if List.member loss.unit.id playback.acknowledgedLosses then
                Nothing

            else
                ListUtil.find displayedCasualty frame.units
                    |> Maybe.map (\unit -> { loss | unit = unit })
    in
    List.filterMap pending frame.losses


type alias LossEvent =
    { loss : Loss
    , passengers : List Unit
    }


{-| A carrier and its projected passengers form one loss event, regardless of
unit ordering. Independent casualties in the same frame remain separate events.
-}
lossEvent : Playback -> Maybe LossEvent
lossEvent playback =
    let
        pending : List Loss
        pending =
            losses playback

        event : Loss -> LossEvent
        event first =
            let
                carrierId : UnitId
                carrierId =
                    case first.cause of
                        CarrierLost carrier _ ->
                            carrier.id

                        _ ->
                            first.unit.id

                primary : Loss
                primary =
                    ListUtil.find
                        (\loss -> loss.unit.id == carrierId)
                        pending
                        |> Maybe.withDefault first

                aboard : Loss -> Bool
                aboard loss =
                    case loss.cause of
                        CarrierLost carrier _ ->
                            carrier.id == primary.unit.id

                        _ ->
                            False
            in
            { loss = primary
            , passengers = List.filter aboard pending |> List.map .unit
            }
    in
    List.head pending |> Maybe.map event


lossFrame : Playback -> Frame
lossFrame playback =
    case playback.presentation of
        Deaths deaths ->
            deaths.frame

        Combat focus ->
            focus.before

        _ ->
            playback.current


acknowledgeLoss : UnitId -> Playback -> Playback
acknowledgeLoss unitId playback =
    let
        acknowledged : List UnitId
        acknowledged =
            case lossEvent playback of
                Just event ->
                    if event.loss.unit.id == unitId then
                        unitId :: List.map .id event.passengers

                    else
                        [ unitId ]

                Nothing ->
                    [ unitId ]
    in
    { playback | acknowledgedLosses = acknowledged ++ playback.acknowledgedLosses }


{-| Stop at loss boundaries even when a delayed animation tick spans the whole
turn. Acknowledging a carrier also acknowledges its passengers; independent losses remain queued.
-}
tickUntilLoss : Float -> Playback -> ( Maybe Playback, Frame )
tickUntilLoss =
    tickWithLossPause AwaitAcknowledgment


combat : Playback -> Maybe CombatExchange
combat playback =
    case activeEncounter playback of
        Just (Exchange exchange) ->
            Just exchange

        _ ->
            Nothing


focusEncounter : CombatFocus -> Encounter
focusEncounter focus =
    case focus.stage of
        Spotlighting spotlightState ->
            spotlightState.encounter

        ShowingPanels panel ->
            panel.encounter


activeEncounter : Playback -> Maybe Encounter
activeEncounter playback =
    case playback.presentation of
        Combat focus ->
            Just (focusEncounter focus)

        _ ->
            Nothing


spotlight : Playback -> Maybe (List Coordinate)
spotlight playback =
    case playback.presentation of
        Combat { before, stage } ->
            case stage of
                Spotlighting spotlightState ->
                    Just (encounterPositions before spotlightState.encounter)

                ShowingPanels panel ->
                    case panel.mapView of
                        SeeingMap ->
                            Just (encounterPositions before panel.encounter)

                        CardVisible ->
                            Nothing

        _ ->
            Nothing


hasCombatSpotlightCue : Playback -> Bool
hasCombatSpotlightCue playback =
    case playback.presentation of
        Combat { before, stage } ->
            case stage of
                Spotlighting { encounter } ->
                    isIndirectFire encounter
                        || (List.length (encounterPositions before encounter) == 2)

                ShowingPanels _ ->
                    False

        _ ->
            False


isIndirectFire : Encounter -> Bool
isIndirectFire encounter =
    case encounter of
        Exchange exchange ->
            exchange.kind == CombatKind.IndirectFire

        Impact _ ->
            True

        Sabotage _ ->
            False

        Exhaustion _ ->
            False


panels : Playback -> Maybe Panel
panels playback =
    case playback.presentation of
        Combat { stage } ->
            case stage of
                ShowingPanels panel ->
                    Just panel

                Spotlighting _ ->
                    Nothing

        _ ->
            Nothing


visibleShots : Playback -> List Shot
visibleShots playback =
    case playback.presentation of
        Battlefield ->
            playback.current.shots

        _ ->
            []


collisionInProgress : Playback -> Bool
collisionInProgress playback =
    case playback.presentation of
        CollisionHold _ ->
            True

        _ ->
            False


visibleCollisions : Playback -> List CollisionPositions
visibleCollisions playback =
    let
        position : UnitId -> Maybe Coordinate
        position id =
            ListUtil.find (\unit -> unit.id == id) playback.current.units
                |> Maybe.andThen Unit.mapPosition

        positions : MovementCollision -> Maybe CollisionPositions
        positions collision =
            Maybe.map2 CollisionPositions
                (position collision.firstUnitId)
                (position collision.secondUnitId)
    in
    if collisionInProgress playback then
        List.filterMap positions playback.current.collisions

    else
        []


{-| Encounter participants remain available even when concealed on the board.
Reciprocal shots share one display; casualties clear after their own encounter.
-}
exchanges : Frame -> List CombatExchange
exchanges frame =
    let
        collect : List Shot -> List CombatExchange
        collect shots =
            case shots of
                [] ->
                    []

                shot :: rest ->
                    let
                        partitioned : ( List Shot, List Shot )
                        partitioned =
                            List.partition
                                (sameCombatPair shot.attacker.id shot.target.id)
                                rest

                        ( pairShots, otherShots ) =
                            partitioned

                        includesAttackMove : Shot -> Bool
                        includesAttackMove other =
                            other.kind == CombatKind.AttackMove

                        kind : CombatKind
                        kind =
                            if shot.kind == CombatKind.IndirectFire then
                                CombatKind.IndirectFire

                            else if List.any includesAttackMove (shot :: pairShots) then
                                CombatKind.AttackMove

                            else
                                CombatKind.Ambush

                        remaining : List CombatExchange
                        remaining =
                            collect otherShots

                        isReturn : Shot -> Bool
                        isReturn other =
                            (other.attacker.id == shot.target.id)
                                && (other.target.id == shot.attacker.id)

                        returnShot : Maybe Shot
                        returnShot =
                            ListUtil.find isReturn pairShots
                    in
                    { kind = kind
                    , attacker = shot.attacker
                    , target = shot.target
                    , attackerHealth = shot.attackerHealth
                    , targetHealth = shot.targetHealth
                    , targetFired = returnShot /= Nothing
                    , attackerFlankBonus = shot.flankBonus
                    , targetFlankBonus = Maybe.map .flankBonus returnShot |> Maybe.withDefault False
                    , attackerAmbushBonus = shot.ambushBonus
                    , targetAmbushBonus = Maybe.map .ambushBonus returnShot |> Maybe.withDefault AmbushBonus.None
                    }
                        :: remaining
    in
    collect frame.shots |> List.filter displayExchange


sameCombatPair : UnitId -> UnitId -> Shot -> Bool
sameCombatPair attacker target shot =
    ((shot.attacker.id == attacker) && (shot.target.id == target))
        || ((shot.attacker.id == target) && (shot.target.id == attacker))


{-| Simultaneous shots can overkill a target already lost in an earlier pair.
Keep zero-damage encounters between living units and any reciprocal damage,
but do not open an empty scene for a redundant post-death pair.
-}
displayExchange : CombatExchange -> Bool
displayExchange exchange =
    let
        bothAlive : Bool
        bothAlive =
            (exchange.attackerHealth.before.current > 0) && (exchange.targetHealth.before.current > 0)

        healthChanged : CombatHealth -> Bool
        healthChanged health =
            health.before.current /= health.after.current
    in
    bothAlive || healthChanged exchange.attackerHealth || healthChanged exchange.targetHealth


{-| A volley shares one landing scene when its target takes multiple shells or
the shell also hits a building. A single confirmed hit uses its normal exchange.
-}
encounters : FrameTransition -> List Encounter
encounters frames =
    let
        frame : Frame
        frame =
            frames.next

        indirectShots : List Shot
        indirectShots =
            List.filter (\shot -> shot.kind == CombatKind.IndirectFire) frame.shots

        groupedLanding : ImpactEncounter -> Bool
        groupedLanding impact =
            (impact.building /= Nothing) || (List.length impact.targetHits > 1)

        coversLanding : Coordinate -> CombatExchange -> Bool
        coversLanding destination exchange =
            (Unit.mapPosition exchange.target == Just destination)
                || (exchange.targetFired && (Unit.mapPosition exchange.attacker == Just destination))

        needsImpactScene : ImpactEncounter -> Bool
        needsImpactScene impact =
            groupedLanding impact
                || not (List.any (\shot -> shot.destination == impact.destination) indirectShots)
                || List.any (coversLanding impact.destination) groupedExchanges

        needsExchange : CombatExchange -> Bool
        needsExchange exchange =
            let
                replacesExchange : ImpactEncounter -> Bool
                replacesExchange impact =
                    groupedLanding impact && coversLanding impact.destination exchange
            in
            (exchange.kind /= CombatKind.IndirectFire) || not (List.any replacesExchange landings)

        landings : List ImpactEncounter
        landings =
            List.foldl recordConfirmedImpact frame.indirectImpacts indirectShots
                |> List.foldl mergeLanding []

        partitioned : ( List CombatExchange, List CombatExchange )
        partitioned =
            List.partition needsExchange (exchanges frame)

        ( singleExchanges, groupedExchanges ) =
            partitioned

        combatEncounters : List Encounter
        combatEncounters =
            List.map Exchange singleExchanges

        impactEncounters : List Encounter
        impactEncounters =
            landings
                |> List.filter needsImpactScene
                |> List.map Impact
    in
    orderEncounters frame (combatEncounters ++ impactEncounters)
        ++ sabotageEncounters frames
        ++ exhaustionEncounters frames.next


{-| A projected shell and its confirmed shot describe the same hit. Some
recordings only carry the confirmed health transition on the shot itself.
-}
recordConfirmedImpact : Shot -> List IndirectImpact -> List IndirectImpact
recordConfirmedImpact shot impacts =
    let
        target : IndirectImpact.Target
        target =
            { unit = shot.target, health = shot.targetHealth }

        sameTile : IndirectImpact -> Bool
        sameTile impact =
            impact.destination == shot.destination

        sameShooter : IndirectImpact -> Bool
        sameShooter impact =
            sameTile impact && (Maybe.map (.unit >> .id) impact.attacker == Just shot.attacker.id)

        restoreTarget : IndirectImpact -> IndirectImpact
        restoreTarget impact =
            if sameShooter impact && (impact.target == Nothing) then
                { impact | target = Just target }

            else
                impact
    in
    if List.any sameShooter impacts then
        List.map restoreTarget impacts

    else
        impacts
            ++ [ { destination = shot.destination
                 , attacker = Just { unit = shot.attacker, health = shot.attackerHealth.before }
                 , target = Just target
                 , building = Nothing
                 }
               ]


mergeLanding : IndirectImpact -> List ImpactEncounter -> List ImpactEncounter
mergeLanding impact landings =
    let
        attackers : List IndirectImpact.Attacker
        attackers =
            impact.attacker |> Maybe.map List.singleton |> Maybe.withDefault []

        targetHits : List TargetHit
        targetHits =
            case impact.target of
                Just target ->
                    [ { health = target.health
                      , attackerId = Maybe.map (.unit >> .id) impact.attacker
                      }
                    ]

                Nothing ->
                    []

        sameTile : ImpactEncounter -> Bool
        sameTile existing =
            existing.destination == impact.destination

        hitOrder : CombatHealth -> ( Int, Int )
        hitOrder health =
            -- Impact records arrive in gun order. Follow the recorded damage
            -- chain and put a no-damage hit before a drop from the same HP.
            ( -health.before.current
            , -health.after.current
            )

        mergedTargetHits : ImpactEncounter -> List TargetHit
        mergedTargetHits existing =
            case ( existing.target, impact.target ) of
                ( Just earlier, Just later ) ->
                    if earlier.unit.id == later.unit.id then
                        List.sortBy (.health >> hitOrder) (existing.targetHits ++ targetHits)

                    else
                        existing.targetHits

                ( Nothing, _ ) ->
                    targetHits

                ( _, Nothing ) ->
                    existing.targetHits

        merge : ImpactEncounter -> ImpactEncounter
        merge existing =
            if sameTile existing then
                { existing
                    | attackers = existing.attackers ++ attackers
                    , target = combineImpactTargets existing.target impact.target
                    , targetHits = mergedTargetHits existing
                    , building =
                        case ( existing.building, impact.building ) of
                            ( Just earlier, Just later ) ->
                                Just { earlier | after = later.after }

                            ( Nothing, later ) ->
                                later

                            ( earlier, Nothing ) ->
                                earlier
                }

            else
                existing
    in
    if List.any sameTile landings then
        List.map merge landings

    else
        landings
            ++ [ { destination = impact.destination
                 , attackers = attackers
                 , target = impact.target
                 , targetHits = targetHits
                 , building = impact.building
                 }
               ]


saboteur : Frame -> Coordinate -> Maybe Unit
saboteur frame position =
    let
        sabotaging : Unit -> Bool
        sabotaging unit =
            List.member unit.kind [ UnitKind.Infantry, UnitKind.Tank ]
                && (Unit.mapPosition unit == Just position)
                && not (Unit.isDying unit)
    in
    ListUtil.find sabotaging frame.units


sabotageEncounters : FrameTransition -> List Encounter
sabotageEncounters frames =
    let
        encounter : Coordinate -> Maybe Encounter
        encounter position =
            let
                attacker : Saboteur
                attacker =
                    case saboteur frames.next position of
                        Just unit ->
                            if unit.kind == UnitKind.Tank then
                                TankSaboteur unit

                            else
                                InfantrySaboteur

                        Nothing ->
                            UnseenSaboteur
            in
            ListUtil.find (\depot -> depot.position == position) frames.current.depots
                |> Maybe.map (\building -> Sabotage { building = building, saboteur = attacker })
    in
    List.filterMap encounter frames.next.sabotages


exhaustionEncounters : Frame -> List Encounter
exhaustionEncounters frame =
    let
        encounter : Loss -> Maybe Encounter
        encounter loss =
            case loss.cause of
                SuppliesExhausted ->
                    if Unit.onMap loss.unit then
                        Just (Exhaustion loss.unit)

                    else
                        Nothing

                _ ->
                    Nothing
    in
    List.filterMap encounter frame.losses


{-| Impact-only shells belong to the same simultaneous volley as confirmed hits.
Show a gun's outgoing encounter before a scene that destroys it, including when
several landings merge into one scene. Only projected firing identities are used.
Keep the existing order where possible; simultaneous cycles retain stable order.
-}
orderEncounters : Frame -> List Encounter -> List Encounter
orderEncounters frame pending =
    let
        attackers : Encounter -> List UnitId
        attackers encounter =
            case encounter of
                Exchange exchange ->
                    frame.shots
                        |> List.filter (sameCombatPair exchange.attacker.id exchange.target.id)
                        |> List.map (.attacker >> .id)

                Impact impact ->
                    List.map (.unit >> .id) impact.attackers

                Sabotage _ ->
                    []

                Exhaustion _ ->
                    []

        canPresent : Encounter -> Bool
        canPresent candidate =
            let
                casualties : List UnitId
                casualties =
                    encounterCasualties candidate

                isCasualty : UnitId -> Bool
                isCasualty id =
                    List.member id casualties

                stillFiring : Encounter -> Bool
                stillFiring other =
                    (other /= candidate)
                        && List.any isCasualty (attackers other)
            in
            not (List.any stillFiring pending)
    in
    case ListUtil.find canPresent pending of
        Just next ->
            next :: orderEncounters frame (List.filter ((/=) next) pending)

        Nothing ->
            pending


encounterCasualties : Encounter -> List UnitId
encounterCasualties encounter =
    case encounter of
        Exchange exchange ->
            let
                casualty : Unit -> CombatHealth -> Maybe UnitId
                casualty unit health =
                    if health.after.current == 0 then
                        Just unit.id

                    else
                        Nothing
            in
            List.filterMap identity
                [ casualty exchange.attacker exchange.attackerHealth
                , casualty exchange.target exchange.targetHealth
                ]

        Impact impact ->
            IndirectImpact.destroyedUnitId impact |> Maybe.map List.singleton |> Maybe.withDefault []

        Sabotage _ ->
            []

        Exhaustion unit ->
            [ unit.id ]


{-| Several concealed guns can hit the same observed unit in one volley. Its
single landing scene spans the complete health change, including a later kill.
-}
combineImpactTargets :
    Maybe IndirectImpact.Target
    -> Maybe IndirectImpact.Target
    -> Maybe IndirectImpact.Target
combineImpactTargets first second =
    case ( first, second ) of
        ( Just earlier, Just later ) ->
            if earlier.unit.id == later.unit.id then
                Just
                    { earlier
                        | health =
                            { before =
                                { current =
                                    max
                                        earlier.health.before.current
                                        later.health.before.current
                                , maximum = earlier.health.before.maximum
                                }
                            , after =
                                { current =
                                    min
                                        earlier.health.after.current
                                        later.health.after.current
                                , maximum = earlier.health.after.maximum
                                }
                            }
                    }

            else
                first

        ( Nothing, _ ) ->
            second

        ( _, Nothing ) ->
            first


beginFrame : Frame -> PreparedTurn -> Playback
beginFrame before prepared =
    let
        revealed : Frame
        revealed =
            revealAttackers before prepared.current.frame

        frames : FrameTransition
        frames =
            { current = revealed
            , next = prepared.current.frame
            }

        presentation : Presentation
        presentation =
            case encounters frames of
                encounter :: rest ->
                    Combat
                        { remaining = rest
                        , before =
                            revealed
                                |> setFrameShots []
                        , stage = Spotlighting { encounter = encounter, elapsed = 0 }
                        }

                [] ->
                    if List.isEmpty frames.next.collisions then
                        Battlefield

                    else
                        CollisionHold { elapsedMs = 0 }
    in
    { current = frames.next
    , remaining = prepared.remaining
    , elapsed = 0
    , presentation = presentation
    , acknowledgedLosses = []
    , movement = prepared.current.movement
    }


{-| Open the spotlight with attackers present on the projected battlefield.
Use their pre-hit portraits so simultaneous losses stay hidden until impact.
Sabotage is recorded after combat, with its surviving unit on the building.
-}
revealAttackers : Frame -> Frame -> Frame
revealAttackers before volley =
    let
        shotAttacker : Shot -> Maybe Unit
        shotAttacker shot =
            let
                damagedEnemy : Bool
                damagedEnemy =
                    (shot.attacker.playerNumber /= shot.target.playerNumber)
                        && (shot.targetHealth.after.current < shot.targetHealth.before.current)

                firingReveals : Bool
                firingReveals =
                    (shot.kind /= CombatKind.IndirectFire)
                        || damagedEnemy
            in
            if firingReveals then
                Just shot.attacker

            else
                Nothing

        buildingAttacker : IndirectImpact -> Maybe Unit
        buildingAttacker impact =
            case impact.building of
                Just _ ->
                    Maybe.map .unit impact.attacker

                Nothing ->
                    Nothing

        attackers : List Unit
        attackers =
            List.filterMap shotAttacker volley.shots
                ++ List.filterMap buildingAttacker volley.indirectImpacts
                ++ List.filterMap (saboteur volley) volley.sabotages

        reveal : Unit -> Frame -> Frame
        reveal attacker frame =
            let
                sameUnit : Unit -> Bool
                sameUnit unit =
                    unit.id == attacker.id

                projectedAtOrigin : Unit -> Bool
                projectedAtOrigin unit =
                    sameUnit unit
                        && (Unit.mapPosition unit == Unit.mapPosition attacker)

                visibleTiles : Coordinate -> List Coordinate
                visibleTiles origin =
                    if List.member origin frame.visibleTiles then
                        frame.visibleTiles

                    else
                        origin :: frame.visibleTiles
            in
            if List.any sameUnit frame.units then
                frame

            else
                case
                    ( ListUtil.find projectedAtOrigin volley.units
                    , Unit.mapPosition attacker
                    )
                of
                    ( Just observed, Just origin ) ->
                        let
                            participant : Unit
                            participant =
                                { attacker
                                    | combatFacing = observed.combatFacing
                                }
                        in
                        { frame
                            | units = frame.units ++ [ participant ]
                            , visibleTiles = visibleTiles origin
                        }

                    _ ->
                        frame
    in
    List.foldl reveal before attackers


{-| Reciprocal fire can span two volleys at the same positions. If the rest of
the battlefield changes between shots, play those frames before showing both
hits at the return volley. An intervening encounter or casualty splits the pair.
-}
combineReturnFire : Frame -> List Frame -> ( Frame, List Frame )
combineReturnFire opening pending =
    let
        unitLocation : Unit -> { id : UnitId, location : Location }
        unitLocation unit =
            { id = unit.id
            , location = unit.location
            }

        sameBattlefield : Frame -> Bool
        sameBattlefield frame =
            (List.map unitLocation frame.units == List.map unitLocation opening.units)
                && (frame.visibleTiles == opening.visibleTiles)
                && (frame.depots == opening.depots)
                && (frame.supplyCrates == opening.supplyCrates)
                && (frame.departures == opening.departures)

        combatantsStay : Shot -> Frame -> Bool
        combatantsStay shot frame =
            let
                staysAt : UnitId -> Coordinate -> Bool
                staysAt id position =
                    let
                        seenAt : Frame -> Bool
                        seenAt snapshot =
                            List.any
                                (\unit -> (unit.id == id) && (Unit.mapPosition unit == Just position))
                                snapshot.units
                    in
                    seenAt opening
                        && seenAt frame
                        && (List.member position opening.visibleTiles == List.member position frame.visibleTiles)
            in
            staysAt shot.attacker.id shot.origin
                && staysAt shot.target.id shot.destination

        findReturn : Shot -> List Frame -> List Frame -> ( Frame, List Frame )
        findReturn shot between remaining =
            case remaining of
                frame :: rest ->
                    if
                        not (sameBattlefield frame || combatantsStay shot frame)
                            || not (List.isEmpty frame.collisions)
                            || not (List.isEmpty frame.indirectImpacts)
                            || not (List.isEmpty frame.sabotages)
                    then
                        ( opening, pending )

                    else
                        case frame.shots of
                            [] ->
                                if not (List.isEmpty frame.losses) || List.any Unit.isDying frame.units then
                                    ( opening, pending )

                                else
                                    findReturn shot (frame :: between) rest

                            returnShots ->
                                let
                                    reciprocal : Shot -> Bool
                                    reciprocal other =
                                        (other.kind /= CombatKind.IndirectFire)
                                            && (other.attacker.id == shot.target.id)
                                            && (other.target.id == shot.attacker.id)
                                            && (other.origin == shot.destination)
                                            && (other.destination == shot.origin)

                                    unrelated : Shot -> Bool
                                    unrelated other =
                                        not (List.member other.attacker.id [ shot.attacker.id, shot.target.id ])
                                            && not (List.member other.target.id [ shot.attacker.id, shot.target.id ])

                                    returns : List Shot
                                    returns =
                                        List.filter reciprocal returnShots

                                    otherShots : List Shot
                                    otherShots =
                                        List.filter (not << reciprocal) returnShots
                                in
                                case returns of
                                    [ returnShot ] ->
                                        if List.all unrelated otherShots then
                                            combine shot returnShot otherShots frame between rest

                                        else
                                            ( opening, pending )

                                    _ ->
                                        ( opening, pending )

                [] ->
                    ( opening, pending )

        combine :
            Shot
            -> Shot
            -> List Shot
            -> Frame
            -> List Frame
            -> List Frame
            -> ( Frame, List Frame )
        combine shot returnShot otherShots frame between rest =
            let
                attackerHealth : CombatHealth
                attackerHealth =
                    { before = shot.attackerHealth.before
                    , after = returnShot.targetHealth.after
                    }

                targetHealth : CombatHealth
                targetHealth =
                    { before = shot.targetHealth.before
                    , after = returnShot.attackerHealth.after
                    }

                shots : List Shot
                shots =
                    [ (shot
                        |> Shot.setTargetHealth
                            targetHealth
                      )
                        |> Shot.setAttackerHealth
                            attackerHealth
                    , (returnShot
                        |> Shot.setTargetHealth
                            attackerHealth
                      )
                        |> Shot.setAttackerHealth
                            targetHealth
                    ]
                        ++ otherShots

                combined : Frame
                combined =
                    frame |> setFrameShots shots
            in
            if List.all sameBattlefield (frame :: between) then
                ( combined, rest )

            else
                ( opening |> setFrameShots []
                , List.reverse between ++ (combined :: rest)
                )
    in
    case opening.shots of
        [ shot ] ->
            if
                (shot.kind == CombatKind.IndirectFire)
                    || not (List.isEmpty opening.indirectImpacts)
                    || not (List.isEmpty opening.sabotages)
                    || not (List.isEmpty opening.losses)
                    || List.any Unit.isDying opening.units
            then
                ( opening, pending )

            else
                findReturn shot [] pending

        _ ->
            ( opening, pending )


type alias FrameTransition =
    { current : Frame
    , next : Frame
    }


type alias MovementEdge =
    { origin : Coordinate
    , destination : Coordinate
    , extent : MovementExtent
    }


type MovementExtent
    = WholeTile
    | FogBoundary
    | BlockedApproach


selection :
    SelectionSet Unit Api.Object.Unit
    -> SelectionSet Coordinate Api.Object.Coordinate
    -> SelectionSet (List Frame) Api.Object.GameSnapshot
selection unit coordinate =
    GameApi.lastResolution
        (ResolutionApi.frames
            (SS.succeed Frame
                |> SS.with (FrameApi.losses (lossSelection unit))
                |> SS.with FrameApi.durationMs
                |> SS.with (FrameApi.units unit)
                |> SS.with
                    (FrameApi.departures
                        (SS.succeed Departure
                            |> SS.with (DepartureApi.unitId |> SS.mapOrFail UnitId.parse)
                            |> SS.with DepartureApi.direction
                        )
                    )
                |> SS.with
                    (FrameApi.collisions
                        (SS.succeed MovementCollision
                            |> SS.with (CollisionApi.firstUnitId |> SS.mapOrFail UnitId.parse)
                            |> SS.with (CollisionApi.secondUnitId |> SS.mapOrFail UnitId.parse)
                            |> SS.with CollisionApi.firstApproach
                            |> SS.with CollisionApi.secondApproach
                        )
                    )
                |> SS.with (FrameApi.indirectImpacts (IndirectImpact.selection unit))
                |> SS.with (FrameApi.sabotages Coordinate.selection)
                |> SS.with (FrameApi.shots (Shot.selection unit))
                |> SS.with (FrameApi.visibleTiles coordinate)
                |> SS.with (FrameApi.buildings Building.selection)
                |> SS.with (FrameApi.supplyCrates Supply.crateSelection)
            )
        )
        |> SS.map (Maybe.withDefault [])


lossSelection : SelectionSet Unit Api.Object.Unit -> SelectionSet Loss Api.Union.UnitLoss
lossSelection unit =
    LossApi.fragments
        { onCombatUnitLoss = combatLossSelection unit
        , onExhaustedUnitLoss = exhaustionLossSelection unit
        , onConcealedIndirectFireUnitLoss = concealedLossSelection unit
        , onCarrierUnitLoss = carrierLossSelection unit
        }


combatLossSelection : SelectionSet Unit Api.Object.Unit -> SelectionSet Loss Api.Object.CombatUnitLoss
combatLossSelection unit =
    SS.succeed Loss
        |> SS.with (CombatLossApi.unit unit)
        |> SS.with
            (SS.succeed Destroyed
                |> SS.with CombatLossApi.kind
                |> SS.with (CombatLossApi.attacker unit)
            )


exhaustionLossSelection : SelectionSet Unit Api.Object.Unit -> SelectionSet Loss Api.Object.ExhaustedUnitLoss
exhaustionLossSelection unit =
    SS.succeed Loss
        |> SS.with (ExhaustionLossApi.unit unit)
        |> SS.with (SS.succeed SuppliesExhausted)


concealedLossSelection : SelectionSet Unit Api.Object.Unit -> SelectionSet Loss Api.Object.ConcealedIndirectFireUnitLoss
concealedLossSelection unit =
    SS.succeed Loss
        |> SS.with (ConcealedLossApi.unit unit)
        |> SS.with (SS.succeed ConcealedIndirectFire)


carrierLossSelection : SelectionSet Unit Api.Object.Unit -> SelectionSet Loss Api.Object.CarrierUnitLoss
carrierLossSelection unit =
    let
        carrierCause : Loss -> LossCause
        carrierCause carrier =
            CarrierLost carrier.unit carrier.cause
    in
    SS.succeed Loss
        |> SS.with (CarrierLossApi.unit unit)
        |> SS.with
            (CarrierLossApi.carrierLoss
                (DirectLossApi.fragments
                    { onCombatUnitLoss = combatLossSelection unit
                    , onExhaustedUnitLoss = exhaustionLossSelection unit
                    , onConcealedIndirectFireUnitLoss = concealedLossSelection unit
                    }
                )
                |> SS.map carrierCause
            )


{-| Use the opening frame of a resolved turn, or the snapshot's final board
if playback cannot start.
-}
initial :
    { resolvedTurn : Int, frames : List Frame }
    -> Frame
    -> InvariantCheck InvariantViolation Frame
initial { resolvedTurn, frames } fallback =
    case frames of
        first :: _ :: _ ->
            IC.happy first

        _ ->
            IC.violated
                (TooFewFrames { resolvedTurn = resolvedTurn, frameCount = List.length frames })
                fallback


{-| Prepare a nonempty sequence of projected snapshots for local playback.
All movement lookahead, boundary checks and camera routes are resolved here.
-}
init : Frame -> List Frame -> Playback
init current remaining =
    beginFrame current (prepareFrames [] current remaining)


start : List Frame -> Maybe Playback
start frames =
    case clearPresentedDeaths [] frames of
        current :: next :: remaining ->
            Just (init current (next :: remaining))

        _ ->
            Nothing


prepareFrames : List MovementElapsed -> Frame -> List Frame -> PreparedTurn
prepareFrames elapsed opening pending =
    let
        ( current, remaining ) =
            combineReturnFire opening pending

        frames : List Frame
        frames =
            movementFrames current remaining

        segments : List MovementSegment
        segments =
            List.filterMap (prepareMovementSegment frames elapsed current) current.units

        following : List PreparedFrame
        following =
            case remaining of
                next :: rest ->
                    let
                        prepared : PreparedTurn
                        prepared =
                            prepareFrames
                                (carryMovementElapsed elapsed
                                    { current = current
                                    , next = next
                                    }
                                )
                                next
                                rest
                    in
                    prepared.current :: prepared.remaining

                [] ->
                    []
    in
    { current =
        { frame = current
        , arrivalDurationMs = opening.durationMs
        , movement =
            { segments = segments
            , cameraPositions = movementCameraPositions current frames segments
            }
        }
    , remaining = following
    }


{-| Combat keeps casualties in authoritative snapshots until end-of-turn cleanup.
Use recorded loss IDs to show each death once, then omit the finished marker and corpse
from subsequent presentation frames so later movement can resume with focus.
The transition after a death frame already supplies the server's death pause.
-}
clearPresentedDeaths : List UnitId -> List Frame -> List Frame
clearPresentedDeaths presented frames =
    case frames of
        [] ->
            []

        frame :: remaining ->
            let
                deaths : List UnitId
                deaths =
                    List.map (.unit >> .id) frame.losses

                units : List Unit
                units =
                    List.filter
                        (\unit -> not (List.member unit.id presented))
                        frame.units
            in
            (frame
                |> setFrameUnits units
                |> setFrameLosses (List.filter (\loss -> not (List.member loss.unit.id presented)) frame.losses)
            )
                :: clearPresentedDeaths (deaths ++ presented) remaining


{-| Battlefield frames use server durations and retain surplus time between
boundaries. Combat adds a local pause before a volley and discards surplus there
so a delayed animation tick cannot skip its presentation.
-}
tick : Float -> Playback -> ( Maybe Playback, Frame )
tick =
    tickWithLossPause ContinueAutomatically


{-| A tick consumes a prefix of the pending frames. Use each boundary in that
prefix, including when the tick finishes playback and leaves no pending frames.
-}
frameTransitionsDuringTick :
    { before : Playback, after : Maybe Playback }
    -> List FrameTransition
frameTransitionsDuringTick { before, after } =
    let
        pending : List PreparedFrame
        pending =
            after |> Maybe.map .remaining |> Maybe.withDefault []
    in
    if pending == before.remaining then
        []

    else
        let
            crossedCount : Int
            crossedCount =
                List.length before.remaining - List.length pending

            entered : List Frame
            entered =
                List.take crossedCount before.remaining |> List.map .frame

            boundary : Frame -> Frame -> FrameTransition
            boundary current next =
                { current = current, next = next }
        in
        List.map2 boundary (before.current :: entered) entered


hasPendingLoss : LossPolicy -> Playback -> Bool
hasPendingLoss policy playback =
    case policy of
        AwaitAcknowledgment ->
            not (List.isEmpty (losses playback))

        ContinueAutomatically ->
            False


tickWithLossPause : LossPolicy -> Float -> Playback -> ( Maybe Playback, Frame )
tickWithLossPause lossPolicy delta playback =
    if hasPendingLoss lossPolicy playback then
        ( Just playback, lossFrame playback )

    else
        tickPresentation lossPolicy delta playback


tickPresentation : LossPolicy -> Float -> Playback -> ( Maybe Playback, Frame )
tickPresentation lossPolicy delta playback =
    case playback.presentation of
        CollisionHold hold ->
            let
                elapsedMs : Float
                elapsedMs =
                    hold.elapsedMs + delta

                presentation : Presentation
                presentation =
                    if elapsedMs >= 350 then
                        Battlefield

                    else
                        CollisionHold { elapsedMs = elapsedMs }
            in
            ( Just (setPresentation presentation playback)
            , presentationFrame playback
            )

        Combat focus ->
            tickCombat delta focus playback

        Deaths deaths ->
            if deaths.elapsed + delta >= deathDuration playback then
                let
                    isCasualty : Unit -> Unit -> Bool
                    isCasualty unit dead =
                        Unit.isDying dead && dead.id == unit.id

                    keepSurvivor : Unit -> Bool
                    keepSurvivor unit =
                        not (List.any (isCasualty unit) deaths.frame.units)

                    focus : CombatFocus
                    focus =
                        deaths.focus

                    before : Frame
                    before =
                        deaths.frame

                    current : Frame
                    current =
                        playback.current

                    advanced : { animation : Playback, frame : Frame }
                    advanced =
                        advanceCombat
                            { focus
                                | before =
                                    before
                                        |> setFrameUnits (List.filter keepSurvivor before.units)
                            }
                            { playback
                                | current =
                                    current
                                        |> setFrameUnits (List.filter keepSurvivor current.units)
                            }
                in
                ( Just advanced.animation, advanced.frame )

            else
                ( Just
                    (playback
                        |> setPresentation (Deaths { deaths | elapsed = deaths.elapsed + delta })
                    )
                , deaths.frame
                )

        Battlefield ->
            tickBattlefield lossPolicy delta playback


tickCombat : Float -> CombatFocus -> Playback -> ( Maybe Playback, Frame )
tickCombat delta focus playback =
    let
        stage : CombatStage
        stage =
            case focus.stage of
                Spotlighting spotlightState ->
                    let
                        durationMs : Float
                        durationMs =
                            if isIndirectFire spotlightState.encounter then
                                500

                            else
                                300
                    in
                    if spotlightState.elapsed + delta >= durationMs then
                        ShowingPanels
                            { encounter = spotlightState.encounter
                            , elapsed = 0
                            , mapView = CardVisible
                            }

                    else
                        Spotlighting
                            { spotlightState
                                | elapsed = spotlightState.elapsed + delta
                            }

                ShowingPanels panel ->
                    let
                        extraHitTimeMs : Float
                        extraHitTimeMs =
                            case panel.encounter of
                                Impact impact ->
                                    2000 * toFloat (max 0 (List.length impact.targetHits - 1))

                                _ ->
                                    0

                        -- Allow staggered unit casualties followed by a building strike and automatic-close pause.
                        elapsed : Float
                        elapsed =
                            min (6000 + extraHitTimeMs) (panel.elapsed + delta)
                    in
                    if elapsed == panel.elapsed then
                        focus.stage

                    else
                        ShowingPanels { panel | elapsed = elapsed }
    in
    ( Just
        (playback
            |> setPresentation
                (Combat
                    (focus
                        |> setCombatFocusStage stage
                    )
                )
        )
    , focus.before
    )


setMapView : MapView -> Playback -> Playback
setMapView mapView playback =
    case playback.presentation of
        Combat focus ->
            case focus.stage of
                ShowingPanels panel ->
                    if panel.mapView == mapView then
                        playback

                    else
                        playback
                            |> setPresentation
                                (Combat
                                    { focus
                                        | stage =
                                            ShowingPanels
                                                { panel | mapView = mapView }
                                    }
                                )

                Spotlighting _ ->
                    playback

        _ ->
            playback


continueCombat : Playback -> Maybe { animation : Playback, frame : Frame }
continueCombat playback =
    case playback.presentation of
        Combat focus ->
            case focus.stage of
                Spotlighting _ ->
                    Nothing

                ShowingPanels _ ->
                    let
                        frame : Frame
                        frame =
                            exchangeDeathFrame playback.current focus
                    in
                    if List.any Unit.isDying frame.units then
                        Just
                            { animation =
                                playback
                                    |> setPresentation (Deaths { focus = focus, frame = frame, elapsed = 0 })
                            , frame = frame
                            }

                    else
                        Just (advanceCombat focus playback)

        _ ->
            Nothing


{-| Use the server's post-volley feedback duration for each encounter's deaths.
No concealed portrait is added to the battlefield, and cargo follows its carrier.
-}
deathDuration : Playback -> Float
deathDuration playback =
    List.head playback.remaining
        |> Maybe.map (.arrivalDurationMs >> toFloat)
        |> Maybe.withDefault 1400


exchangeDeathFrame : Frame -> CombatFocus -> Frame
exchangeDeathFrame projected focus =
    let
        casualties : List UnitId
        casualties =
            encounterCasualties (focusEncounter focus)

        before : Frame
        before =
            focus.before

        projectedCasualty : Unit -> Bool
        projectedCasualty unit =
            let
                dyingUnit : Unit -> Bool
                dyingUnit seen =
                    seen.id == unit.id && Unit.isDying seen
            in
            List.any dyingUnit projected.units

        present : Unit -> Unit
        present unit =
            let
                destroyed : Bool
                destroyed =
                    projectedCasualty unit
                        && (List.member unit.id casualties
                                || (Unit.carrierId unit |> Maybe.map (\id -> List.member id casualties) |> Maybe.withDefault False)
                           )
            in
            unit
                |> Unit.setDestroyed destroyed
    in
    before
        |> setFrameUnits (List.map present before.units)
        |> setFrameLosses projected.losses


advanceCombat : CombatFocus -> Playback -> { animation : Playback, frame : Frame }
advanceCombat focus playback =
    case focus.remaining of
        encounter :: rest ->
            { animation =
                playback
                    |> setPresentation
                        (Combat
                            { focus
                                | remaining = rest
                                , stage =
                                    Spotlighting
                                        { encounter = encounter
                                        , elapsed = 0
                                        }
                            }
                        )
            , frame = focus.before
            }

        [] ->
            { animation =
                playback
                    |> setPresentation Battlefield
                    |> setElapsed 0
            , frame = playback.current
            }


tickBattlefield : LossPolicy -> Float -> Playback -> ( Maybe Playback, Frame )
tickBattlefield lossPolicy delta playback =
    case playback.remaining of
        [] ->
            ( Nothing, playback.current )

        next :: remaining ->
            let
                elapsed : Float
                elapsed =
                    playback.elapsed + delta
            in
            if elapsed >= toFloat next.arrivalDurationMs then
                let
                    advanced : Playback
                    advanced =
                        beginFrame playback.current
                            { current = next
                            , remaining = remaining
                            }
                in
                case advanced.presentation of
                    Combat focus ->
                        ( Just advanced, focus.before )

                    Deaths deaths ->
                        ( Just advanced, deaths.frame )

                    CollisionHold _ ->
                        ( Just advanced, presentationFrame advanced )

                    Battlefield ->
                        if hasPendingLoss lossPolicy advanced then
                            ( Just advanced, advanced.current )

                        else
                            tickWithLossPause lossPolicy (elapsed - toFloat next.arrivalDurationMs) advanced

            else
                ( Just
                    (playback
                        |> setElapsed elapsed
                    )
                , presentationFrame playback
                )


presentationFrame : Playback -> Frame
presentationFrame playing =
    let
        faceMovement : Unit -> Unit
        faceMovement unit =
            case
                ListUtil.find (\segment -> segment.unitId == unit.id) playing.movement.segments
            of
                Just segment ->
                    let
                        edge : MovementEdge
                        edge =
                            segment.edge

                        movementDirection : Maybe Direction
                        movementDirection =
                            Direction.between edge.origin edge.destination
                    in
                    Unit.faceDirection
                        (unit.direction
                            |> Maybe.andThen
                                (\_ -> movementDirection)
                        )
                        (unit
                            |> Unit.setSpriteFacing (SpriteFacing.turn movementDirection unit.spriteFacing)
                            |> Unit.setEntrenchment Entrenchment.Exposed
                        )
                        |> Unit.setOnMap edge.origin

                Nothing ->
                    unit
    in
    { departures = playing.current.departures
    , collisions = playing.current.collisions
    , losses = playing.current.losses
    , sabotages = playing.current.sabotages
    , indirectImpacts = playing.current.indirectImpacts
    , depots = playing.current.depots
    , supplyCrates = playing.current.supplyCrates
    , shots = playing.current.shots
    , durationMs = playing.current.durationMs
    , units = List.map faceMovement playing.current.units
    , visibleTiles = playing.current.visibleTiles
    }


observedMovement : FrameTransition -> Unit -> Maybe MovementEdge
observedMovement frames unit =
    let
        sameUnit : Unit -> Bool
        sameUnit target =
            target.id == unit.id

        origin : Maybe Coordinate
        origin =
            Unit.physicalPosition frames.current.units unit

        destination : Maybe Coordinate
        destination =
            ListUtil.find sameUnit frames.next.units
                |> Maybe.andThen Unit.mapPosition
    in
    case ( origin, destination ) of
        ( Just from, Just to ) ->
            let
                isAdjacent : Bool
                isAdjacent =
                    abs (to.x - from.x) + abs (to.y - from.y) == 1
            in
            if isAdjacent then
                Just
                    { origin = from
                    , destination = to
                    , extent = WholeTile
                    }

            else
                Nothing

        ( Just from, Nothing ) ->
            let
                exit : Departure -> MovementEdge
                exit departure =
                    { origin = from
                    , destination = Direction.step from departure.direction
                    , extent = FogBoundary
                    }
            in
            ListUtil.find (\departure -> departure.unitId == unit.id) frames.current.departures
                |> Maybe.map exit

        _ ->
            Nothing


{-| Show the failed step only if its opponent has already been seen. Require
the sighting at both ends of movement lookahead, so the approach cannot give
away an enemy that first appears at contact.
-}
collisionApproach : Frame -> FrameTransition -> Unit -> Maybe MovementEdge
collisionApproach opening frames unit =
    let
        onMap : UnitId -> Frame -> Bool
        onMap id frame =
            List.any (\other -> other.id == id && Unit.onMap other) frame.units

        alreadySeen : UnitId -> Bool
        alreadySeen enemy =
            onMap enemy opening && onMap enemy frames.current

        approach : MovementCollision -> Maybe Direction
        approach collision =
            if collision.firstUnitId == unit.id && alreadySeen collision.secondUnitId then
                collision.firstApproach

            else if collision.secondUnitId == unit.id && alreadySeen collision.firstUnitId then
                collision.secondApproach

            else
                Nothing

        edge : Coordinate -> Direction -> MovementEdge
        edge origin direction =
            { origin = origin
            , destination = Direction.step origin direction
            , extent = BlockedApproach
            }
    in
    Maybe.map2 edge
        (Unit.mapPosition unit)
        (frames.next.collisions |> List.filterMap approach |> List.head)


frameHasFeedback : Frame -> Bool
frameHasFeedback frame =
    not (List.isEmpty frame.shots && List.isEmpty frame.losses && List.isEmpty frame.indirectImpacts && List.isEmpty frame.sabotages)


{-| Feedback and transport are real pauses. Visibility changes alone are not:
only sightings of the same unit at the same square may bridge a boundary.
-}
canContinueMovement : FrameTransition -> Bool
canContinueMovement frames =
    let
        passengers : List Unit
        passengers =
            (frames.current.units ++ frames.next.units)
                |> List.filter (\unit -> Unit.carrierId unit /= Nothing)

        changesCarrier : Unit -> Bool
        changesCarrier unit =
            case
                ( ListUtil.find (\other -> other.id == unit.id) frames.current.units
                , ListUtil.find (\other -> other.id == unit.id) frames.next.units
                )
            of
                ( Just before, Just after ) ->
                    Unit.carrierId before /= Unit.carrierId after

                _ ->
                    False
    in
    not
        (frameHasFeedback frames.current
            || frameHasFeedback frames.next
            || List.any changesCarrier passengers
        )


elapsedMovement : UnitId -> List MovementElapsed -> Float
elapsedMovement unitId elapsed =
    elapsed
        |> ListUtil.find (\movement -> movement.unitId == unitId)
        |> Maybe.map .elapsedMs
        |> Maybe.withDefault 0


{-| During preparation, include the boundary itself for direct movement such
as unloading. Movement never looks beyond feedback or transport pauses.
-}
movementFrames : Frame -> List Frame -> List Frame
movementFrames frame pending =
    let
        untilPause : Frame -> List Frame -> List Frame
        untilPause current remaining =
            case remaining of
                next :: rest ->
                    if canContinueMovement { current = current, next = next } then
                        next :: untilPause next rest

                    else
                        [ next ]

                [] ->
                    []
    in
    untilPause frame pending


carryMovementElapsed : List MovementElapsed -> FrameTransition -> List MovementElapsed
carryMovementElapsed elapsed frames =
    let
        carry : Unit -> Maybe MovementElapsed
        carry unit =
            let
                unchangedPosition : Unit -> Bool
                unchangedPosition other =
                    (other.id == unit.id)
                        && (Unit.mapPosition other == Unit.mapPosition unit)
            in
            if
                Unit.onMap unit
                    && List.any unchangedPosition frames.next.units
                    && (collisionApproach frames.current frames unit == Nothing)
            then
                Just
                    { unitId = unit.id
                    , elapsedMs = elapsedMovement unit.id elapsed + toFloat frames.next.durationMs
                    }

            else
                Nothing
    in
    if canContinueMovement frames then
        List.filterMap carry frames.current.units

    else
        []


prepareMovementSegment : List Frame -> List MovementElapsed -> Frame -> Unit -> Maybe MovementSegment
prepareMovementSegment frames elapsed frame unit =
    let
        movementEdge : FrameTransition -> Maybe MovementEdge
        movementEdge transition =
            case observedMovement transition unit of
                Just edge ->
                    Just edge

                Nothing ->
                    collisionApproach frame transition unit

        findArrival : Frame -> List Frame -> Float -> Maybe MovementSegment
        findArrival current remaining durationMs =
            case remaining of
                next :: rest ->
                    let
                        transition : FrameTransition
                        transition =
                            { current = current, next = next }

                        totalMs : Float
                        totalMs =
                            durationMs + toFloat next.durationMs

                        sameSquare : Unit -> Bool
                        sameSquare other =
                            (other.id == unit.id)
                                && Unit.onMap other
                                && (Unit.mapPosition other == Unit.mapPosition unit)
                    in
                    case movementEdge transition of
                        Just edge ->
                            Just
                                { unitId = unit.id
                                , edge = edge
                                , durationMs = totalMs
                                , elapsedMs = elapsedMovement unit.id elapsed
                                }

                        Nothing ->
                            if Unit.onMap unit && List.any sameSquare next.units then
                                findArrival next rest totalMs

                            else
                                Nothing

                [] ->
                    Nothing
    in
    if Unit.isDying unit then
        Nothing

    else
        findArrival frame frames (elapsedMovement unit.id elapsed)


activeMovementSegments : Playback -> List MovementSegment
activeMovementSegments playback =
    case playback.presentation of
        Combat _ ->
            []

        Deaths _ ->
            []

        _ ->
            playback.movement.segments


{-| Use the recorded combat front, including changes between tile arrivals.
Align older recordings that captured the heading from the previous step.
-}
combatFacing : Playback -> Unit -> Maybe CombatFacing
combatFacing playing unit =
    let
        segmentDirection : MovementSegment -> Maybe Direction
        segmentDirection { edge } =
            Direction.between edge.origin edge.destination

        movementDirection : Maybe Direction
        movementDirection =
            activeMovementSegments playing
                |> ListUtil.find (\segment -> segment.unitId == unit.id)
                |> Maybe.andThen segmentDirection

        faceMovement : Direction -> CombatFacing -> CombatFacing
        faceMovement direction facing =
            if facing.attackMove && not (List.member direction facing.directions) then
                { facing | directions = [ direction ] }

            else
                facing
    in
    case movementDirection of
        Just direction ->
            Maybe.map (faceMovement direction) unit.combatFacing

        Nothing ->
            unit.combatFacing


{-| Each unit uses the whole interval between its own arrivals, including
intervening arrivals by other units. Exits stop at the visible square's edge.
-}
movingPositions : Maybe Playback -> List { unitId : UnitId, position : Point }
movingPositions playback =
    let
        positions : Playback -> List { unitId : UnitId, position : Point }
        positions playing =
            let
                moving : MovementSegment -> { unitId : UnitId, position : Point }
                moving segment =
                    let
                        edge : MovementEdge
                        edge =
                            segment.edge

                        progress : Float
                        progress =
                            let
                                time : Float
                                time =
                                    movementProgress playing.elapsed segment
                            in
                            case edge.extent of
                                WholeTile ->
                                    time

                                FogBoundary ->
                                    time / 2

                                BlockedApproach ->
                                    time * time / 4
                    in
                    { unitId = segment.unitId
                    , position =
                        { x =
                            toFloat edge.origin.x
                                + toFloat (edge.destination.x - edge.origin.x)
                                * progress
                        , y =
                            toFloat edge.origin.y
                                + toFloat (edge.destination.y - edge.origin.y)
                                * progress
                        }
                    }
            in
            List.map moving (activeMovementSegments playing)
    in
    Maybe.map positions playback |> Maybe.withDefault []


movementProgress : Float -> MovementSegment -> Float
movementProgress elapsed segment =
    clamp 0 1 ((segment.elapsedMs + elapsed) / max 1 segment.durationMs)


unitOpacity : Maybe Playback -> UnitId -> Float
unitOpacity playback unitId =
    case playback of
        Just playing ->
            case playing.presentation of
                Combat _ ->
                    1

                Deaths _ ->
                    1

                _ ->
                    playing.movement.segments
                        |> ListUtil.find (\segment -> (segment.unitId == unitId) && (segment.edge.extent == FogBoundary))
                        |> Maybe.map (\segment -> 1 - movementProgress playing.elapsed segment)
                        |> Maybe.withDefault 1

        Nothing ->
            1


{-| Resolve encounter subjects from battlefield sightings, never portrait locations.
Impact-only scenes may highlight the projected landing even in fog.
-}
encounterPositions : Frame -> Encounter -> List Coordinate
encounterPositions frame encounter =
    case encounter of
        Exchange exchange ->
            let
                participant : Unit -> Bool
                participant unit =
                    (unit.id == exchange.attacker.id) || (unit.id == exchange.target.id)
            in
            frame.units
                |> List.filter participant
                |> List.filterMap (Unit.physicalPosition frame.units)

        Impact impact ->
            let
                attackerPositions : List Coordinate
                attackerPositions =
                    impact.attackers
                        |> List.filterMap attackerPosition

                attackerPosition : IndirectImpact.Attacker -> Maybe Coordinate
                attackerPosition attacker =
                    ListUtil.find (\unit -> unit.id == attacker.unit.id) frame.units
                        |> Maybe.andThen (Unit.physicalPosition frame.units)
            in
            attackerPositions ++ [ impact.destination ]

        Sabotage sabotage ->
            [ sabotage.building.position ]

        Exhaustion exhausted ->
            frame.units
                |> ListUtil.find (\unit -> unit.id == exhausted.id)
                |> Maybe.andThen (Unit.physicalPosition frame.units)
                |> Maybe.map List.singleton
                |> Maybe.withDefault []


{-| Frame only projected battlefield sightings. Theater portraits can contain
concealed positions, so resolve participant IDs against the held frame instead.
Movement uses only currently interpolated sightings. Empty idle frames leave
the playback camera where it settled.
-}
focusPositions : Playback -> List Point
focusPositions playback =
    let
        point : Coordinate -> Point
        point position =
            { x = toFloat position.x, y = toFloat position.y }

        participants : Frame -> List UnitId -> List Point
        participants frame ids =
            frame.units
                |> List.filter (\unit -> List.member unit.id ids)
                |> List.filterMap (Unit.physicalPosition frame.units)
                |> List.map point
    in
    case playback.presentation of
        Combat focus ->
            encounterPositions focus.before (focusEncounter focus) |> List.map point

        Deaths { focus } ->
            encounterPositions focus.before (focusEncounter focus) |> List.map point

        CollisionHold _ ->
            visibleCollisions playback
                |> List.concatMap (\collision -> [ point collision.first, point collision.second ])

        Battlefield ->
            let
                combatantIds : List UnitId
                combatantIds =
                    List.concatMap
                        (\shot -> [ shot.attacker.id, shot.target.id ])
                        playback.current.shots

                casualtyPositions : List Point
                casualtyPositions =
                    losses playback
                        |> List.filterMap (\loss -> Unit.physicalPosition playback.current.units loss.unit)
                        |> List.map point

                feedback : List Point
                feedback =
                    participants playback.current combatantIds
                        ++ List.map (.destination >> point) playback.current.indirectImpacts
                        ++ List.map point playback.current.sabotages
                        ++ casualtyPositions
            in
            feedback ++ List.map .position (movingPositions (Just playback))


{-| Frame the upcoming visible travel before it starts. Stop at feedback,
transport, or a gap in a unit's sightings, and never use a newly revealed tile
or a future-only unit to aim the camera.
-}
cameraPositions : Playback -> List Point
cameraPositions playback =
    case playback.presentation of
        Battlefield ->
            focusPositions playback ++ playback.movement.cameraPositions

        _ ->
            focusPositions playback


movementCameraPositions : Frame -> List Frame -> List MovementSegment -> List Point
movementCameraPositions frame frames segments =
    let
        route : Unit -> Frame -> List Frame -> List Point
        route unit current remaining =
            case remaining of
                next :: rest ->
                    let
                        transition : FrameTransition
                        transition =
                            { current = current, next = next }

                        nextUnit : Maybe Unit
                        nextUnit =
                            ListUtil.find (\other -> other.id == unit.id) next.units

                        continue : List Point
                        continue =
                            nextUnit
                                |> Maybe.map (\other -> route other next rest)
                                |> Maybe.withDefault []
                    in
                    case observedMovement transition unit of
                        Just edge ->
                            if
                                List.member
                                    edge.origin
                                    frame.visibleTiles
                                    && List.member edge.destination frame.visibleTiles
                            then
                                { x = toFloat edge.origin.x, y = toFloat edge.origin.y }
                                    :: { x = toFloat edge.destination.x, y = toFloat edge.destination.y }
                                    :: continue

                            else
                                []

                        Nothing ->
                            if
                                Unit.onMap unit
                                    && (Maybe.andThen Unit.mapPosition nextUnit == Unit.mapPosition unit)
                            then
                                continue

                            else
                                []

                [] ->
                    []

        movingRoute : Unit -> List Point
        movingRoute unit =
            if List.any (\segment -> segment.unitId == unit.id) segments then
                route unit frame frames

            else
                []
    in
    if frameHasFeedback frame then
        []

    else
        List.concatMap movingRoute frame.units


visibleIndirectImpacts : Playback -> List Coordinate
visibleIndirectImpacts playback =
    case playback.presentation of
        Battlefield ->
            List.map .destination playback.current.indirectImpacts

        _ ->
            []
