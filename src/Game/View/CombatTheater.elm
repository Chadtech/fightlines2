module Game.View.CombatTheater exposing
    ( Msg(..)
    , ambience
    , attackDelay
    , attackerOnLeft
    , backdropPath
    , firingInfantry
    , firingTimes
    , imagePaths
    , impactTimes
    , preview
    , readyToAutomaticallyClose
    , styles
    , toHtml
    )

import Api.Enum.AmbushBonus as AmbushBonus exposing (AmbushBonus)
import Api.Enum.BuildingKind as BuildingKind exposing (BuildingKind)
import Api.Enum.CombatKind as CombatKind
import Api.Enum.Entrenchment as Entrenchment
import Api.Enum.MapTheme as MapTheme exposing (MapTheme)
import Api.Enum.PlayerNumber as PlayerNumber exposing (PlayerNumber)
import Api.Enum.SpriteFacing as SpriteFacing exposing (SpriteFacing)
import Api.Enum.UnitKind as UnitKind exposing (UnitKind)
import Audio
import Css
import Css.Global as Global
import Game.ArmyStyle exposing (ArmyStyle)
import Game.BackdropCalibration as BackdropCalibration
import Game.BattlefieldSnapshot exposing (Player)
import Game.Building as Building exposing (Building)
import Game.CombatHealth as CombatHealth exposing (CombatHealth)
import Game.Coordinate as Coordinate exposing (Coordinate)
import Game.IndirectImpact exposing (Attacker, BuildingImpact, Target)
import Game.Map as Map exposing (Map)
import Game.Road as Road
import Game.Terrain as Terrain exposing (Terrain)
import Game.TurnPlayback as TurnPlayback
    exposing
        ( Encounter(..)
        , ImpactEncounter
        , MapView(..)
        , Panel
        , SabotageEncounter
        , Saboteur(..)
        , TargetHit
        )
import Game.Unit as Unit exposing (Unit)
import Game.Unit.HitPoints exposing (HitPoints)
import Game.UnitKind as UnitKindLabel
import Game.UnitOrder as Order
import Game.View.CombatAttack as CombatAttack
import Game.View.CombatBazooka as CombatBazooka
import Game.View.CombatExplosion as CombatExplosion
import Game.View.CombatFormation as CombatFormation
import Game.View.CombatInfantry as CombatInfantry
import Game.View.CombatReadiness as CombatReadiness
import Game.View.UnitSprite as UnitSprite exposing (Appearance)
import Html.Styled as H exposing (Html)
import Html.Styled.Attributes as A
import Html.Styled.Events as Ev
import Html.Styled.Lazy as Lazy
import Json.Decode as Decode
import Style as S
import Svg.Styled as Svg exposing (Svg)
import Svg.Styled.Attributes as SA
import Util.Html.Event as HtmlEvent
import Util.List as ListUtil
import View.Aria as Aria
import View.Button as Button
import View.Card as Card exposing (Card)
import View.CardHeader as CardHeader
import View.Checkbox as Checkbox


type Msg
    = ContinueClicked
    | SeeMapPressed
    | SeeMapReleased
    | AutomaticallyCloseChanged Bool


type alias Scenery =
    { map : Map
    , calibrations : List BackdropCalibration.Entry
    , buildings : List Building
    , players : List Player
    , mobile : Bool
    , armyStyle : Maybe { style : ArmyStyle, player : PlayerNumber }
    }


type alias BuildingDamage =
    { building : Building
    , elapsed : Float
    }


type alias AttackTiming =
    { impactsReadyAt : Float
    , endsAt : Float
    }


type alias TimedDamage =
    { health : CombatHealth
    , impactDelay : Float
    , trenchImpacts : List Float
    }


type alias PortraitDamage =
    { stage : TimedDamage
    , groundImpacts : List Float
    }


styles : Html msg
styles =
    H.node "style"
        []
        [ H.text """
            @keyframes fightlines-combat-pop {
                0% { transform: scale(.65); opacity: 0; }
                70% { transform: scale(1.04); opacity: 1; }
                100% { transform: scale(1); opacity: 1; }
            }
            .fightlines-combat-focus *:not(.fightlines-combat-shine),
            .fightlines-combat-focus *::before,
            .fightlines-combat-focus *::after { animation-play-state: paused !important; }
            @media (prefers-reduced-motion: reduce) {
                .fightlines-combat-figure { opacity: 1 !important; }
                .fightlines-combat-rumble { transform: none !important; }
            }
        """
        ]


{-| Preserve horizontal map order; for vertical encounters, north appears left.
-}
attackerOnLeft : Panel -> Bool
attackerOnLeft panel =
    case panel.encounter of
        Exchange exchange ->
            case ( Unit.mapPosition exchange.attacker, Unit.mapPosition exchange.target ) of
                ( Just attacker, Just target ) ->
                    (attacker.x < target.x)
                        || ((attacker.x == target.x) && (attacker.y <= target.y))

                _ ->
                    True

        Impact impact ->
            List.head impact.attackers
                |> Maybe.map (impactAttackerOnLeft impact.destination)
                |> Maybe.withDefault True

        Sabotage _ ->
            True

        Exhaustion _ ->
            True


impactAttackerOnLeft : Coordinate -> Attacker -> Bool
impactAttackerOnLeft destination attacker =
    case Unit.mapPosition attacker.unit of
        Just origin ->
            Coordinate.key origin <= Coordinate.key destination

        Nothing ->
            True


{-| Let the final impact and its camera shake settle, then pause for half a second.
Keeping the map button held always keeps the encounter open.
-}
readyToAutomaticallyClose : Panel -> Bool
readyToAutomaticallyClose panel =
    let
        animationEndsAt : Float
        animationEndsAt =
            case panel.encounter of
                Sabotage sabotage ->
                    sabotageBlastAt panel sabotage + 700

                Exhaustion _ ->
                    CombatFormation.exhaustionEndsAt

                _ ->
                    ordinaryAnimationEndsAt panel
    in
    (panel.mapView == CardVisible) && (panel.elapsed >= animationEndsAt + automaticCloseDelayMs)


ordinaryAnimationEndsAt : Panel -> Float
ordinaryAnimationEndsAt panel =
    case buildingSceneStartsAt panel of
        Just startsAt ->
            startsAt + buildingImpactStartsAt + impactContactDelayMs + rumbleDurationMs

        Nothing ->
            participantsEndAt panel


{-| Hit clocks are shifted together so shots, casualties, and rumble agree.
Small arms keep firing through impacts; other attacks finish before impacts.
-}
attackDelay : Panel -> Float
attackDelay panel =
    let
        readyAt : Float
        readyAt =
            attackTimings panel
                |> List.map .impactsReadyAt
                |> List.maximum
                |> Maybe.withDefault 0
    in
    if readyAt > 0 then
        readyAt - CombatAttack.anticipationMs + 100

    else
        0


attackTimings : Panel -> List AttackTiming
attackTimings panel =
    let
        timingFor : Unit -> Int -> AttackTiming
        timingFor unit health =
            let
                loadout : CombatInfantry.Loadout
                loadout =
                    infantryLoadout panel unit

                figures : Int
                figures =
                    CombatFormation.figureCount loadout unit.kind health

                exposedInfantry : Bool
                exposedInfantry =
                    (unit.kind == UnitKind.Infantry) && (unit.entrenchment == Entrenchment.Exposed)

                attack : CombatAttack.Attack
                attack =
                    attackFor panel unit

                endsAt : Float
                endsAt =
                    case loadout of
                        CombatInfantry.Bazookas ->
                            CombatBazooka.endsAt attack figures

                        CombatInfantry.SmallArms ->
                            if exposedInfantry then
                                CombatInfantry.endsAt attack figures

                            else
                                CombatAttack.endsAt attack unit.kind figures

                impactsReadyAt : Float
                impactsReadyAt =
                    if exposedInfantry && (loadout == CombatInfantry.SmallArms) then
                        CombatInfantry.impactsStartAt attack figures

                    else
                        endsAt
            in
            { impactsReadyAt = impactsReadyAt, endsAt = endsAt }
    in
    case panel.encounter of
        Exchange exchange ->
            [ timingFor exchange.attacker exchange.attackerHealth.before.current
            , timingFor exchange.target exchange.targetHealth.before.current
            ]

        Impact impact ->
            List.map
                (\attacker -> timingFor attacker.unit attacker.health.current)
                impact.attackers

        Sabotage sabotage ->
            case sabotage.saboteur of
                TankSaboteur tank ->
                    [ timingFor tank (tankHealth tank).current ]

                _ ->
                    []

        Exhaustion _ ->
            []


attackFor : Panel -> Unit -> CombatAttack.Attack
attackFor panel unit =
    case panel.encounter of
        Exchange exchange ->
            if unit.id == exchange.attacker.id then
                CombatAttack.Attacking { startsAt = CombatAttack.anticipationMs }

            else if (unit.id == exchange.target.id) && exchange.targetFired then
                CombatAttack.Attacking { startsAt = CombatAttack.anticipationMs + 45 }

            else
                CombatAttack.NotAttacking

        Impact impact ->
            let
                staggerMs : Float
                staggerMs =
                    if isTrenchLanding impact then
                        trenchShotStaggerMs

                    else
                        0

                findAttack : Float -> List Attacker -> CombatAttack.Attack
                findAttack startsAt attackers =
                    case attackers of
                        [] ->
                            CombatAttack.NotAttacking

                        attacker :: rest ->
                            if attacker.unit.id == unit.id then
                                CombatAttack.Attacking { startsAt = startsAt }

                            else
                                findAttack (startsAt + staggerMs) rest
            in
            findAttack CombatAttack.anticipationMs impact.attackers

        Sabotage sabotage ->
            case sabotage.saboteur of
                TankSaboteur _ ->
                    CombatAttack.Attacking { startsAt = CombatAttack.anticipationMs }

                _ ->
                    CombatAttack.NotAttacking

        Exhaustion _ ->
            CombatAttack.NotAttacking


{-| Give simultaneous recorded shells separate presentation beats.
-}
trenchShotStaggerMs : Float
trenchShotStaggerMs =
    350


isEntrenchedInfantry : Unit -> Bool
isEntrenchedInfantry unit =
    (unit.kind == UnitKind.Infantry)
        && (unit.entrenchment == Entrenchment.Entrenched)


isTrenchLanding : ImpactEncounter -> Bool
isTrenchLanding impact =
    Maybe.map (.unit >> isEntrenchedInfantry) impact.target == Just True


infantryLoadout : Panel -> Unit -> CombatInfantry.Loadout
infantryLoadout panel unit =
    let
        targetKind : Maybe UnitKind
        targetKind =
            case panel.encounter of
                Exchange exchange ->
                    if unit.id == exchange.attacker.id then
                        Just exchange.target.kind

                    else if unit.id == exchange.target.id then
                        Just exchange.attacker.kind

                    else
                        Nothing

                _ ->
                    Nothing
    in
    CombatInfantry.loadoutFor
        { kind = unit.kind
        , attack = attackFor panel unit
        , targetKind = targetKind
        }


{-| Discrete firing cues use the same formation clocks and before-health as the
sprites. Bazookas cue at launch, while small arms use a continuous firing sound.
-}
firingTimes : UnitKind -> Panel -> List Float
firingTimes kind panel =
    let
        starts : Unit -> Int -> List Float
        starts unit health =
            if unit.kind == kind then
                let
                    loadout : CombatInfantry.Loadout
                    loadout =
                        infantryLoadout panel unit

                    attack : CombatAttack.Attack
                    attack =
                        attackFor panel unit

                    figures : Int
                    figures =
                        CombatFormation.figureCount loadout kind health
                in
                case loadout of
                    CombatInfantry.Bazookas ->
                        CombatBazooka.firingTimes attack figures

                    CombatInfantry.SmallArms ->
                        CombatAttack.firingTimes attack kind figures

            else
                []
    in
    case panel.encounter of
        Exchange exchange ->
            starts exchange.attacker exchange.attackerHealth.before.current
                ++ starts exchange.target exchange.targetHealth.before.current
                |> List.sort

        Impact impact ->
            impact.attackers
                |> List.concatMap (\attacker -> starts attacker.unit attacker.health.current)
                |> List.sort

        Sabotage sabotage ->
            case sabotage.saboteur of
                TankSaboteur tank ->
                    starts tank (tankHealth tank).current

                _ ->
                    []

        Exhaustion _ ->
            []


{-| Use the small-arms animation's exact window and recorded firing participants.
Hidden cards and formations whose last figure has disappeared stay silent.
-}
firingInfantry : Panel -> List Audio.FiringInfantry
firingInfantry panel =
    if panel.mapView /= CardVisible then
        []

    else
        let
            firing : Unit -> CombatHealth -> Maybe Audio.FiringInfantry
            firing unit health =
                let
                    figures : Int
                    figures =
                        CombatFormation.figureCount
                            CombatInfantry.SmallArms
                            unit.kind
                            health.before.current

                    attack : CombatAttack.Attack
                    attack =
                        attackFor panel unit

                    lastFigureDisappearsAt : Float
                    lastFigureDisappearsAt =
                        if health.after.current <= 0 then
                            CombatFormation.lossStartsAt { surviving = 0, index = figures - 1 }
                                + attackDelay panel
                                + CombatExplosion.spriteDisappearsAt

                        else
                            CombatInfantry.endsAt attack figures

                    endsAt : Float
                    endsAt =
                        min (CombatInfantry.endsAt attack figures) lastFigureDisappearsAt
                in
                case attack of
                    CombatAttack.Attacking timing ->
                        let
                            usesSmallArmsAnimation : Bool
                            usesSmallArmsAnimation =
                                (unit.kind == UnitKind.Infantry)
                                    && (unit.entrenchment == Entrenchment.Exposed)
                                    && (infantryLoadout panel unit == CombatInfantry.SmallArms)
                        in
                        if
                            usesSmallArmsAnimation
                                && (figures > 0)
                                && (panel.elapsed >= timing.startsAt)
                                && (panel.elapsed < endsAt)
                        then
                            Just
                                { unitId = unit.id
                                , elapsedMs = panel.elapsed - timing.startsAt
                                , remainingMs = endsAt - panel.elapsed
                                }

                        else
                            Nothing

                    CombatAttack.NotAttacking ->
                        Nothing
        in
        case panel.encounter of
            Exchange exchange ->
                List.filterMap identity
                    [ firing exchange.attacker exchange.attackerHealth
                    , firing exchange.target exchange.targetHealth
                    ]

            _ ->
                []


{-| Include both stages regardless of the current elapsed time so a delayed
tick cannot skip participant hits when it crosses into the building scene.
Sounds begin at contact, after the projectile's short approach.
-}
impactTimes : Panel -> List Float
impactTimes panel =
    let
        buildingStarts : List Float
        buildingStarts =
            buildingSceneStartsAt panel
                |> Maybe.map (\startsAt -> [ startsAt + buildingImpactStartsAt ])
                |> Maybe.withDefault []
    in
    (participantImpactStarts panel ++ buildingStarts)
        |> List.map ((+) impactContactDelayMs)
        |> List.sort


{-| Use exactly the displayed scene positions, including the later building
cut. Concealed firing origins never contribute an environment or stereo side.
-}
ambience : Map -> Panel -> List Audio.AmbientScene
ambience map panel =
    let
        participantPositions : List (Maybe Coordinate)
        participantPositions =
            case panel.encounter of
                Exchange exchange ->
                    if attackerOnLeft panel then
                        [ Unit.mapPosition exchange.attacker
                        , Unit.mapPosition exchange.target
                        ]

                    else
                        [ Unit.mapPosition exchange.target
                        , Unit.mapPosition exchange.attacker
                        ]

                Impact impact ->
                    impact.destination
                        :: List.map
                            (\attacker ->
                                Unit.mapPosition attacker.unit
                                    |> Maybe.withDefault impact.destination
                            )
                            impact.attackers
                        |> List.sortBy Coordinate.key
                        |> List.map Just

                Sabotage sabotage ->
                    [ Just sabotage.building.position ]

                Exhaustion unit ->
                    [ Unit.mapPosition unit ]

        positions : List (Maybe Coordinate)
        positions =
            case buildingDamageAt panel of
                Just damage ->
                    [ Just damage.building.position ]

                Nothing ->
                    participantPositions

        sceneCount : Int
        sceneCount =
            List.length positions

        ambientScene : Int -> Maybe Coordinate -> Audio.AmbientScene
        ambientScene index position =
            let
                terrain : Terrain
                terrain =
                    position |> Maybe.map (Map.terrainAt map) |> Maybe.withDefault map.baseTile

                pan : Float
                pan =
                    if sceneCount > 1 then
                        -0.35 + 0.7 * toFloat index / toFloat (sceneCount - 1)

                    else
                        0
            in
            { ambience = environment map.theme terrain, pan = pan }
    in
    List.indexedMap ambientScene positions


environment : MapTheme -> Terrain -> Audio.Ambience
environment theme terrain =
    case ( theme, terrain ) of
        ( _, Terrain.Water ) ->
            Audio.Beach

        ( _, Terrain.Beach ) ->
            Audio.Beach

        ( MapTheme.Snow, _ ) ->
            Audio.Snow

        ( MapTheme.Desert, _ ) ->
            Audio.Desert

        ( MapTheme.GreenForest, Terrain.Forest ) ->
            Audio.Forest

        ( MapTheme.GreenForest, _ ) ->
            Audio.Plains


participantImpactStarts : Panel -> List Float
participantImpactStarts panel =
    let
        delay : Float
        delay =
            attackDelay panel
    in
    case panel.encounter of
        Exchange exchange ->
            let
                starts : Unit -> CombatHealth -> List Float
                starts unit health =
                    exchangeDamage panel unit health |> scheduledImpacts panel unit
            in
            starts exchange.target exchange.targetHealth
                ++ starts exchange.attacker exchange.attackerHealth

        Impact impact ->
            case impact.target of
                Just observed ->
                    targetDamageStages panel observed impact
                        |> List.concatMap (damageImpactStarts panel observed.unit)

                Nothing ->
                    List.map ((+) (CombatAttack.anticipationMs + delay)) [ 0, 130, 260, 390 ]

        Sabotage sabotage ->
            [ sabotageBlastAt panel sabotage ]

        Exhaustion _ ->
            []


formationImpactStarts : Panel -> Unit -> CombatHealth -> List Float
formationImpactStarts panel unit health =
    CombatFormation.impactStarts (infantryLoadout panel unit) unit.kind health


participantImpactDelay : Panel -> Unit -> Float
participantImpactDelay panel unit =
    let
        returnHitInTrench : Bool
        returnHitInTrench =
            case panel.encounter of
                Exchange exchange ->
                    exchange.targetFired
                        && (unit.id == exchange.attacker.id)
                        && isEntrenchedInfantry exchange.attacker
                        && isEntrenchedInfantry exchange.target

                _ ->
                    False

        delay : Float
        delay =
            attackDelay panel
    in
    if returnHitInTrench then
        delay + trenchShotStaggerMs

    else
        delay


exchangeDamage : Panel -> Unit -> CombatHealth -> TimedDamage
exchangeDamage panel unit health =
    let
        incomingFire : Maybe Attacker
        incomingFire =
            case panel.encounter of
                Exchange exchange ->
                    if unit.id == exchange.target.id then
                        Just { unit = exchange.attacker, health = exchange.attackerHealth.before }

                    else if exchange.targetFired && (unit.id == exchange.attacker.id) then
                        Just { unit = exchange.target, health = exchange.targetHealth.before }

                    else
                        Nothing

                _ ->
                    Nothing

        trenchShots : Int
        trenchShots =
            if isEntrenchedInfantry unit then
                Maybe.map trenchImpactCount incomingFire |> Maybe.withDefault 0

            else
                0
    in
    timedDamage { health = health, delay = participantImpactDelay panel unit, trenchShots = trenchShots }


{-| An observed tank or gun formation lands one strike per firing figure.
-}
trenchImpactCount : Attacker -> Int
trenchImpactCount observed =
    let
        kind : UnitKind
        kind =
            observed.unit.kind
    in
    if (kind == UnitKind.Tank) || (kind == UnitKind.FieldGun) then
        CombatFormation.figureCount CombatInfantry.SmallArms kind observed.health.current

    else
        1


{-| Apply the whole recorded health change on the last contact in the volley.
-}
timedDamage : { health : CombatHealth, delay : Float, trenchShots : Int } -> TimedDamage
timedDamage config =
    let
        impactStaggerMs : Float
        impactStaggerMs =
            130

        offsets : List Float
        offsets =
            List.range 0 (config.trenchShots - 1)
                |> List.map (\index -> toFloat index * impactStaggerMs)
    in
    { health = config.health
    , impactDelay = config.delay + (List.maximum offsets |> Maybe.withDefault 0)
    , trenchImpacts = List.map ((+) (CombatAttack.anticipationMs + config.delay)) offsets
    }


scheduledImpacts : Panel -> Unit -> TimedDamage -> List Float
scheduledImpacts panel unit damage =
    case damage.trenchImpacts of
        [] ->
            formationImpactStarts panel unit damage.health
                |> List.map ((+) damage.impactDelay)

        starts ->
            starts


damageImpactStarts : Panel -> Unit -> TimedDamage -> List Float
damageImpactStarts panel unit damage =
    case scheduledImpacts panel unit damage of
        [] ->
            [ CombatAttack.anticipationMs + damage.impactDelay ]

        starts ->
            starts


{-| Use the same clock for every shell. Leave enough time for each formation
change to settle before the next shell lands on the surviving figures.
-}
targetDamageStages : Panel -> Target -> ImpactEncounter -> List TimedDamage
targetDamageStages panel target impact =
    let
        addStage : TargetHit -> List TimedDamage -> List TimedDamage
        addStage hit previous =
            let
                delay : Float
                delay =
                    case List.head previous of
                        Just last ->
                            damageEndsAt panel target.unit last - CombatAttack.anticipationMs

                        Nothing ->
                            attackDelay panel

                observedAttacker : Maybe Attacker
                observedAttacker =
                    ListUtil.find (\attacker -> Just attacker.unit.id == hit.attackerId) impact.attackers

                trenchShots : Int
                trenchShots =
                    if isEntrenchedInfantry target.unit then
                        Maybe.map trenchImpactCount observedAttacker |> Maybe.withDefault 1

                    else
                        0

                stage : TimedDamage
                stage =
                    timedDamage { health = hit.health, delay = delay, trenchShots = trenchShots }
            in
            stage :: previous
    in
    case impact.targetHits of
        [] ->
            addStage { health = target.health, attackerId = Nothing } []

        hits ->
            List.foldl addStage [] hits |> List.reverse


damageEndsAt : Panel -> Unit -> TimedDamage -> Float
damageEndsAt panel unit damage =
    let
        impactsEndAt : Float
        impactsEndAt =
            damageImpactStarts panel unit damage
                |> List.maximum
                |> Maybe.withDefault (CombatAttack.anticipationMs + damage.impactDelay)
                |> (+) (impactContactDelayMs + rumbleDurationMs)
    in
    max impactsEndAt (trenchLossEndsAt panel unit damage)


trenchLossEndsAt : Panel -> Unit -> TimedDamage -> Float
trenchLossEndsAt panel unit damage =
    CombatFormation.trenchLossEndsAt
        (infantryLoadout panel unit)
        (UnitSprite.appearance unit)
        damage.health
        + damage.impactDelay


participantsEndAt : Panel -> Float
participantsEndAt panel =
    let
        impactsEndAt : Float
        impactsEndAt =
            participantImpactStarts panel
                |> List.maximum
                |> Maybe.withDefault (CombatAttack.anticipationMs + attackDelay panel)
                |> (+) (impactContactDelayMs + rumbleDurationMs)

        attacksEndAt : Float
        attacksEndAt =
            attackTimings panel
                |> List.map .endsAt
                |> List.maximum
                |> Maybe.withDefault 0

        damageEffectsEndAt : Float
        damageEffectsEndAt =
            let
                endsAt : Unit -> CombatHealth -> Float
                endsAt unit health =
                    trenchLossEndsAt panel
                        unit
                        (exchangeDamage panel unit health)
            in
            case panel.encounter of
                Exchange exchange ->
                    max (endsAt exchange.attacker exchange.attackerHealth)
                        (endsAt exchange.target exchange.targetHealth)

                Impact impact ->
                    case impact.target of
                        Just observed ->
                            targetDamageStages panel observed impact
                                |> List.map (trenchLossEndsAt panel observed.unit)
                                |> List.maximum
                                |> Maybe.withDefault 0

                        Nothing ->
                            0

                _ ->
                    0
    in
    max damageEffectsEndAt (max impactsEndAt attacksEndAt)


{-| Finish the participant hits before cutting to the building as a whole.
The building scene uses the same panel clock, including during map peeks.
-}
buildingSceneStartsAt : Panel -> Maybe Float
buildingSceneStartsAt panel =
    case panel.encounter of
        Impact impact ->
            impact.building |> Maybe.map (\_ -> participantsEndAt panel + 350)

        _ ->
            Nothing


buildingDamageAt : Panel -> Maybe BuildingDamage
buildingDamageAt panel =
    case ( panel.encounter, buildingSceneStartsAt panel ) of
        ( Impact impact, Just startsAt ) ->
            let
                elapsed : Float
                elapsed =
                    panel.elapsed - startsAt

                toDamage : BuildingImpact -> BuildingDamage
                toDamage damage =
                    let
                        hp : Building.Hp
                        hp =
                            if elapsed >= buildingImpactStartsAt + CombatExplosion.spriteDisappearsAt then
                                damage.after

                            else
                                damage.before
                    in
                    { building =
                        { kind = damage.kind
                        , owner = damage.owner
                        , position = impact.destination
                        , stock = Nothing
                        , hp = hp
                        }
                    , elapsed = elapsed
                    }
            in
            if elapsed >= 0 then
                Maybe.map toDamage impact.building

            else
                Nothing

        _ ->
            Nothing


impactStarts : Panel -> List Float
impactStarts panel =
    case ( buildingSceneStartsAt panel, buildingDamageAt panel ) of
        ( Just startsAt, Just _ ) ->
            [ startsAt + buildingImpactStartsAt ]

        _ ->
            participantImpactStarts panel


buildingImpactStartsAt : Float
buildingImpactStartsAt =
    700


impactContactDelayMs : Float
impactContactDelayMs =
    20


rumbleDurationMs : Float
rumbleDurationMs =
    160


automaticCloseDelayMs : Float
automaticCloseDelayMs =
    500


type alias TheaterOptions =
    { automaticallyClose : Bool
    , mobile : Bool
    }


toHtml :
    { calibrations : List BackdropCalibration.Entry
    , automaticallyClose : Bool
    , armyStyle : Maybe { style : ArmyStyle, player : PlayerNumber }
    , players : List Player
    , mobile : Bool
    }
    -> TurnPlayback.Frame
    -> Map
    -> Panel
    -> Html Msg
toHtml config frame map panel =
    Lazy.lazy7 theaterView
        config.calibrations
        (theaterOptions config)
        config.armyStyle
        config.players
        frame
        map
        panel


{-| Lazy views compare records by reference. Reuse the same record for each
combination of options.
-}
theaterOptions : { a | automaticallyClose : Bool, mobile : Bool } -> TheaterOptions
theaterOptions config =
    if config.mobile then
        if config.automaticallyClose then
            mobileAutomatic

        else
            mobileManual

    else if config.automaticallyClose then
        desktopAutomatic

    else
        desktopManual


mobileAutomatic : TheaterOptions
mobileAutomatic =
    { automaticallyClose = True
    , mobile = True
    }


mobileManual : TheaterOptions
mobileManual =
    { automaticallyClose = False
    , mobile = True
    }


desktopAutomatic : TheaterOptions
desktopAutomatic =
    { automaticallyClose = True
    , mobile = False
    }


desktopManual : TheaterOptions
desktopManual =
    { automaticallyClose = False
    , mobile = False
    }


theaterView :
    List BackdropCalibration.Entry
    -> TheaterOptions
    -> Maybe { style : ArmyStyle, player : PlayerNumber }
    -> List Player
    -> TurnPlayback.Frame
    -> Map
    -> Panel
    -> Html Msg
theaterView calibrations options armyStyle players frame map panel =
    let
        scenery : Scenery
        scenery =
            { map = map
            , calibrations = calibrations
            , buildings = frame.depots
            , players = players
            , mobile = options.mobile
            , armyStyle = armyStyle
            }

        participantPortraits : List (Html Msg)
        participantPortraits =
            case panel.encounter of
                Exchange exchange ->
                    let
                        attacker : Unit
                        attacker =
                            exchange.attacker

                        target : Unit
                        target =
                            exchange.target

                        attackerView : SpriteFacing -> Html Msg
                        attackerView facing =
                            portrait
                                scenery
                                panel
                                (singlePortraitDamage panel attacker exchange.attackerHealth)
                                (attacker
                                    |> Unit.setSpriteFacing facing
                                )

                        targetView : SpriteFacing -> Html Msg
                        targetView facing =
                            portrait
                                scenery
                                panel
                                (singlePortraitDamage panel target exchange.targetHealth)
                                (target
                                    |> Unit.setSpriteFacing facing
                                )
                    in
                    if attackerOnLeft panel then
                        [ attackerView SpriteFacing.Right
                        , targetView SpriteFacing.Left
                        ]

                    else
                        [ targetView SpriteFacing.Right
                        , attackerView SpriteFacing.Left
                        ]

                Impact impact ->
                    impactPortraits frame.visibleTiles scenery panel impact

                Sabotage sabotage ->
                    case sabotage.saboteur of
                        TankSaboteur tank ->
                            [ impactAttacker scenery
                                panel
                                { unit = tank, health = tankHealth tank }
                                SpriteFacing.Right
                            , sabotageScene scenery panel sabotage
                            ]

                        _ ->
                            [ sabotageScene scenery panel sabotage ]

                Exhaustion unit ->
                    [ exhaustionScene scenery panel unit ]

        activePortraits : List (Html Msg)
        activePortraits =
            case buildingDamageAt panel of
                Just damage ->
                    [ buildingScene scenery panel damage ]

                Nothing ->
                    participantPortraits

        portraits : List (Html Msg)
        portraits =
            case panel.encounter of
                Impact { attackers } ->
                    if List.isEmpty attackers then
                        unknownAttackerScene :: activePortraits

                    else
                        activePortraits

                _ ->
                    activePortraits

        title : String
        title =
            case panel.encounter of
                Sabotage _ ->
                    "sabotage"

                Exhaustion _ ->
                    "out of supplies"

                Impact { target } ->
                    case target of
                        Just _ ->
                            "indirect fire"

                        Nothing ->
                            "indirect fire impact"

                Exchange exchange ->
                    case exchange.kind of
                        CombatKind.IndirectFire ->
                            "indirect fire"

                        CombatKind.Ambush ->
                            "ambush"

                        CombatKind.AttackMove ->
                            "attack move"

        explanation : Html Msg
        explanation =
            case panel.encounter of
                Impact impact ->
                    let
                        source : String
                        source =
                            if List.length impact.targetHits > 1 then
                                "field guns fired indirectly at this space."

                            else
                                case impact.attackers of
                                    [] ->
                                        "an enemy field gun fired from an unknown location at this space."

                                    [ _ ] ->
                                        "a field gun fired indirectly at this space."

                                    _ ->
                                        "field guns fired indirectly at this space."

                        outcome : String
                        outcome =
                            case impact.target of
                                Just target ->
                                    if target.health.after.current == 0 then
                                        " a unit was destroyed at this space."

                                    else
                                        " a unit was hit at this space."

                                Nothing ->
                                    if impact.building == Nothing then
                                        " no target or damage could be confirmed."

                                    else
                                        ""

                        buildingOutcome : String
                        buildingOutcome =
                            case buildingDamageAt panel of
                                Just damage ->
                                    let
                                        name : String
                                        name =
                                            Building.kindLabel damage.building.kind
                                    in
                                    if Building.isDestroyed damage.building then
                                        " the " ++ name ++ " was destroyed."

                                    else if damage.elapsed < buildingImpactStartsAt then
                                        " the shell also struck the " ++ name ++ "."

                                    else
                                        " the " ++ name ++ " was damaged."

                                Nothing ->
                                    ""
                    in
                    H.p
                        []
                        [ H.text (source ++ outcome ++ buildingOutcome) ]

                Exchange _ ->
                    H.text ""

                Sabotage sabotage ->
                    let
                        name : String
                        name =
                            Building.kindLabel sabotage.building.kind

                        outcome : String
                        outcome =
                            case sabotage.saboteur of
                                TankSaboteur _ ->
                                    "tanks sabotaged the " ++ name ++ "."

                                InfantrySaboteur ->
                                    "infantry sabotaged the " ++ name ++ "."

                                UnseenSaboteur ->
                                    "the " ++ name ++ " was sabotaged."
                    in
                    H.p
                        []
                        [ H.text outcome ]

                Exhaustion unit ->
                    H.p
                        []
                        [ H.text (UnitKindLabel.label unit.kind ++ " ran out of supplies.") ]

        sceneColumns : Css.Style
        sceneColumns =
            case portraits of
                [ _ ] ->
                    -- Match one column of the paired layout, including its S.g3 gap.
                    Css.property "grid-template-columns" "minmax(0, calc((100% - 0.75rem) / 2))"

                [ _, _ ] ->
                    S.gridCols2

                _ ->
                    Css.property "grid-template-columns" "repeat(3, minmax(0, 1fr))"

        card : Card Msg
        card =
            Card.simple
                |> Card.withHeader (CardHeader.simple title)

        cardOpacity : Float
        cardOpacity =
            case panel.mapView of
                CardVisible ->
                    1

                SeeingMap ->
                    0

        shadeOpacity : Float
        shadeOpacity =
            case panel.mapView of
                CardVisible ->
                    0.85

                SeeingMap ->
                    0

        sceneContent : List (Html Msg)
        sceneContent =
            if options.mobile then
                List.map fullscreenScene portraits

            else
                portraits

        content : List (Html Msg)
        content =
            [ H.div
                [ A.css
                    [ S.grid
                    , S.g3
                    , S.justifyCenter
                    , sceneColumns
                    , S.when options.mobile
                        [ S.flex1
                        , S.minH0
                        , Css.property "grid-auto-rows" "minmax(0, 1fr)"
                        ]
                    ]
                ]
                sceneContent
            , explanation
            , H.div
                [ A.css
                    [ S.row
                    , S.g3
                    , S.flexWrap
                    , S.itemsCenter
                    , S.when options.mobile [ S.shrink0 ]
                    ]
                ]
                [ H.div
                    [ Ev.preventDefaultOn "keydown" (HtmlEvent.enter ( SeeMapReleased, True ))
                    , Ev.stopPropagationOn "keyup" (HtmlEvent.enter ( ContinueClicked, True ))
                    ]
                    [ Button.primary "continue" ContinueClicked |> Button.toHtml
                    ]
                , H.div
                    [ Ev.on "pointerdown" (Decode.succeed SeeMapPressed)
                    , Ev.on "pointerup" (Decode.succeed SeeMapReleased)
                    , Ev.on "pointerleave" (Decode.succeed SeeMapReleased)
                    , Ev.on "pointercancel" (Decode.succeed SeeMapReleased)
                    , Ev.on "focusout" (Decode.succeed SeeMapReleased)
                    , Ev.custom "keydown" (seeMapKey SeeMapPressed)
                    , Ev.custom "keyup" (seeMapKey SeeMapReleased)
                    ]
                    [ Button.secondary "see map" SeeMapReleased |> Button.toHtml
                    ]
                , Checkbox.new
                    { label = "automatically close"
                    , checked = options.automaticallyClose
                    , onCheck = AutomaticallyCloseChanged
                    }
                    |> Checkbox.toHtml
                        [ H.text "automatically close" ]
                ]
            ]

        theaterCard : Html Msg
        theaterCard =
            if options.mobile then
                fullscreenCard title content

            else
                H.div
                    [ A.css
                        [ S.animation "fightlines-combat-pop 200ms ease-out both"
                        , S.reducedMotion [ S.animationNone ]
                        ]
                    ]
                    [ Card.toHtml card content ]

        placementStyles : Css.Style
        placementStyles =
            if options.mobile then
                S.batch
                    [ S.col
                    , S.hFull
                    , S.overflowHidden
                    ]

            else
                S.batch
                    [ S.maxW256
                    , S.maxHViewportInset6
                    , S.overflowAuto
                    ]
    in
    H.div
        [ A.attribute "data-combat-panels" ""
        , Aria.role Aria.Group
        , Aria.label title
        , A.css
            [ S.fixed
            , S.top0
            , S.bottom0
            , S.left0
            , S.right0
            , S.z4
            , S.col
            , S.itemsCenter
            , S.justifyCenter
            , S.when (not options.mobile) [ S.p3 ]
            ]
        ]
        [ H.div
            [ Aria.hidden True
            , A.css
                [ S.absolute
                , S.top0
                , S.bottom0
                , S.left0
                , S.right0
                , S.bgNightwood2
                , S.opacity shadeOpacity
                ]
            ]
            []
        , H.div
            [ A.css
                [ S.relative
                , S.wFull
                , S.textGray5
                , S.opacity cardOpacity
                , placementStyles
                ]
            ]
            [ theaterCard ]
        ]


fullscreenCard : String -> List (Html Msg) -> Html Msg
fullscreenCard title content =
    H.article
        [ A.css
            [ S.col
            , S.flex1
            , S.minH0
            , S.outdent
            , S.bgGray1
            ]
        ]
        [ H.div
            [ A.css [ S.shrink0, S.p2px ] ]
            [ CardHeader.simple title |> CardHeader.toHtml ]
        , H.div
            [ A.css
                [ S.col
                , S.flex1
                , S.minH0
                , S.g2
                , S.p2
                ]
            ]
            content
        ]


portraitClass : String
portraitClass =
    "fightlines-combat-portrait"


portraitArtClass : String
portraitArtClass =
    "fightlines-combat-portrait-art"


fullscreenSceneWidth : Css.Style
fullscreenSceneWidth =
    Css.property "width" "min(100%, 150cqh)"


{-| Each grid cell bounds its scene. Portraits give the artwork a smaller
container so captions and readiness text can use their natural height.
-}
fullscreenScene : Html Msg -> Html Msg
fullscreenScene artwork =
    H.div
        [ A.css
            [ S.col
            , S.containerSize
            , Global.descendants
                [ Global.selector "[data-combat-backdrop]"
                    [ fullscreenSceneWidth
                    , S.mAuto
                    ]
                , Global.class portraitClass
                    [ S.flex1
                    , S.minH0
                    ]
                , Global.class portraitArtClass
                    [ S.row
                    , S.flex1
                    , S.minH0
                    , S.containerSize
                    , Css.property "--combat-bonus-inset"
                        "max(0.5rem, calc((100% - 150cqh) / 2 + 0.5rem))"
                    ]
                , Global.selector "[data-building-damage]"
                    [ Css.property "display" "contents"
                    , Global.children
                        [ Global.typeSelector "div"
                            [ Css.property "display" "contents" ]
                        ]
                    ]
                ]
            ]
        ]
        [ artwork ]


seeMapKey : Msg -> Decode.Decoder { message : Msg, stopPropagation : Bool, preventDefault : Bool }
seeMapKey message =
    let
        handled : Msg -> { message : Msg, stopPropagation : Bool, preventDefault : Bool }
        handled event =
            { message = event
            , stopPropagation = True
            , preventDefault = True
            }
    in
    Decode.oneOf
        [ HtmlEvent.enter message
        , HtmlEvent.key " " message
        ]
        |> Decode.map handled


backdropAt : Scenery -> Panel -> Coordinate -> String
backdropAt scenery panel position =
    let
        intactCityHit : BuildingImpact -> Bool
        intactCityHit damage =
            (damage.kind == BuildingKind.City) && (damage.before.current > 0)

        showsIntactCity : Bool
        showsIntactCity =
            -- Keep the pre-hit backdrop while the building sprite shows the destruction.
            case panel.encounter of
                Impact impact ->
                    (impact.destination == position)
                        && (Maybe.map intactCityHit impact.building == Just True)

                Sabotage { building } ->
                    atPosition building
                        && (building.kind == BuildingKind.City)
                        && not (Building.isDestroyed building)

                _ ->
                    False

        atPosition : Building -> Bool
        atPosition building =
            building.position == position

        isRuinedCity : Building -> Bool
        isRuinedCity building =
            (building.kind == BuildingKind.City)
                && Building.isDestroyed building
    in
    if showsIntactCity then
        buildingBackdropPath scenery.map.theme BuildingKind.City

    else
        case ListUtil.find atPosition scenery.buildings of
            Just building ->
                if isRuinedCity building then
                    ruinedCityBackdropPath scenery.map.theme

                else
                    buildingBackdropPath scenery.map.theme building.kind

            Nothing ->
                backdropPath scenery.map.theme (Map.terrainAt scenery.map position)


backdropPath : MapTheme -> Terrain -> String
backdropPath theme terrain =
    let
        name : String
        name =
            case ( theme, terrain ) of
                ( MapTheme.Snow, Terrain.Road _ ) ->
                    "snowy-road"

                ( _, Terrain.Road _ ) ->
                    "road"

                ( _, Terrain.Water ) ->
                    "water"

                ( _, Terrain.Beach ) ->
                    "beach-ocean"

                ( MapTheme.GreenForest, Terrain.Forest ) ->
                    "forest"

                ( MapTheme.Snow, Terrain.Forest ) ->
                    "snowy-forest"

                ( MapTheme.Desert, Terrain.Forest ) ->
                    "desert-forest"

                ( MapTheme.GreenForest, Terrain.Hills ) ->
                    "hills"

                ( MapTheme.Snow, Terrain.Hills ) ->
                    "snowy-hills"

                ( MapTheme.Desert, Terrain.Hills ) ->
                    "desert-hills"

                ( MapTheme.GreenForest, Terrain.Mountains ) ->
                    "mountains"

                ( MapTheme.Snow, Terrain.Mountains ) ->
                    "snowy-mountains"

                ( MapTheme.Desert, Terrain.Mountains ) ->
                    "desert-mountains"

                ( MapTheme.GreenForest, _ ) ->
                    "plains"

                ( MapTheme.Snow, _ ) ->
                    "tundra-plains"

                ( MapTheme.Desert, _ ) ->
                    "desert-plains"
    in
    "assets/combat-backdrops-anime-v1/" ++ name ++ ".png"


{-| Both scenes share a camera kick at contact, then settle over 160ms.
Use the presentation clock instead of restarting a CSS animation on each render.
-}
rumbleTransform : Panel -> String
rumbleTransform panel =
    let
        contactStarts : List Float
        contactStarts =
            impactStarts panel
                |> List.map ((+) impactContactDelayMs)
                |> List.filter (\startsAt -> startsAt <= panel.elapsed)

        transform : Float -> String
        transform startsAt =
            let
                age : Float
                age =
                    panel.elapsed - startsAt

                strength : Float
                strength =
                    (1 - clamp 0 1 (age / rumbleDurationMs)) ^ 2

                x : Float
                x =
                    2.4 * strength * cos (age * 0.15)

                y : Float
                y =
                    1.5 * strength * sin (age * 0.21)

                rotation : Float
                rotation =
                    0.7 * strength * cos (age * 0.12)
            in
            "translate("
                ++ String.fromFloat x
                ++ "px, "
                ++ String.fromFloat y
                ++ "px) rotate("
                ++ String.fromFloat rotation
                ++ "deg)"
    in
    contactStarts
        |> List.maximum
        |> Maybe.map transform
        |> Maybe.withDefault "none"


impactAttacker : Scenery -> Panel -> Attacker -> SpriteFacing -> Html Msg
impactAttacker scenery panel attacker facing =
    let
        unit : Unit
        unit =
            attacker.unit
    in
    portrait scenery
        panel
        (singlePortraitDamage panel
            unit
            { before = attacker.health, after = attacker.health }
        )
        (unit
            |> Unit.setSpriteFacing facing
        )


unknownAttackerScene : Html Msg
unknownAttackerScene =
    scene Nothing
        "none"
        "unknown attacker: field gun"
        [ Svg.g
            [ SA.transform "translate(18 25) scale(1.5)"
            , SA.opacity "0.45"
            ]
            [ UnitSprite.neutralFieldGunPortrait ]
        , questionMark
        ]


{-| Render each observed gun and a single landing in horizontal map order.
All formations share one panel clock as the target takes successive hits.
-}
impactPortraits : List Coordinate -> Scenery -> Panel -> ImpactEncounter -> List (Html Msg)
impactPortraits visibleTiles scenery panel impact =
    let
        attackerView : Attacker -> { position : Coordinate, view : Html Msg }
        attackerView attacker =
            let
                facing : SpriteFacing
                facing =
                    if impactAttackerOnLeft impact.destination attacker then
                        SpriteFacing.Right

                    else
                        SpriteFacing.Left
            in
            { position = Unit.mapPosition attacker.unit |> Maybe.withDefault impact.destination
            , view = impactAttacker scenery panel attacker facing
            }

        targetFacing : SpriteFacing
        targetFacing =
            if attackerOnLeft panel then
                SpriteFacing.Left

            else
                SpriteFacing.Right

        target : { position : Coordinate, view : Html Msg }
        target =
            { position = impact.destination
            , view = impactTarget visibleTiles scenery panel impact targetFacing
            }

        firesFromAnotherTile : Attacker -> Bool
        firesFromAnotherTile attacker =
            Maybe.map (.unit >> .id) impact.target /= Just attacker.unit.id

        attackers : List { position : Coordinate, view : Html Msg }
        attackers =
            impact.attackers
                |> List.filter firesFromAnotherTile
                |> List.map attackerView

        positionKey : { position : Coordinate, view : Html Msg } -> Coordinate.Key
        positionKey positioned =
            Coordinate.key positioned.position
    in
    (target :: attackers)
        |> List.sortBy positionKey
        |> List.map .view


impactTarget : List Coordinate -> Scenery -> Panel -> ImpactEncounter -> SpriteFacing -> Html Msg
impactTarget visibleTiles scenery panel impact facing =
    case impact.target of
        Just target ->
            let
                unit : Unit
                unit =
                    target.unit
            in
            portrait scenery
                panel
                (targetPortraitDamage panel target impact)
                (unit
                    |> Unit.setSpriteFacing facing
                )

        Nothing ->
            impactScene visibleTiles scenery panel impact.destination


impactScene : List Coordinate -> Scenery -> Panel -> Coordinate -> Html Msg
impactScene visibleTiles scenery panel position =
    let
        explosions : List (Svg Msg)
        explosions =
            impactStarts panel
                |> List.indexedMap
                    (\index startsAt -> landingBurst index (panel.elapsed - startsAt))
                |> List.filterMap identity

        concealed : Bool
        concealed =
            not (List.member position visibleTiles)

        description : String
        description =
            if concealed then
                "indirect fire impact; target outside sight; no confirmed target"

            else
                "indirect fire impact; no confirmed target"

        content : List (Svg Msg)
        content =
            if concealed then
                unconfirmedFog :: explosions

            else
                explosions
    in
    scene
        (Just (backdropAt scenery panel position))
        (rumbleTransform panel)
        description
        content


landingBurst : Int -> Float -> Maybe (Svg msg)
landingBurst index age =
    if (age >= 0) && (age <= CombatExplosion.durationMs) then
        Just
            (Svg.g
                [ SA.transform
                    ("translate("
                        ++ String.fromInt (24 + index * 16)
                        ++ " "
                        ++ String.fromInt (40 + modBy 2 index * 8)
                        ++ ")"
                    )
                ]
                [ CombatExplosion.toSvg SpriteFacing.Left age ]
            )

    else
        Nothing


buildingScene : Scenery -> Panel -> BuildingDamage -> Html Msg
buildingScene scenery panel damage =
    let
        age : Float
        age =
            damage.elapsed - buildingImpactStartsAt

        explosion : List (Svg Msg)
        explosion =
            if (age >= 0) && (age < CombatExplosion.durationMs) then
                [ Svg.g
                    [ SA.transform "translate(48 32) scale(2.2)" ]
                    [ CombatExplosion.toSvg SpriteFacing.Left age ]
                ]

            else
                []

        artwork : List (Svg Msg)
        artwork =
            [ Svg.image
                [ SA.x "24"
                , SA.y "8"
                , SA.width "48"
                , SA.height "48"
                , SA.xlinkHref (Building.image damage.building)
                ]
                []
            ]
                ++ explosion

        description : String
        description =
            Building.label damage.building ++ "; struck by indirect fire"
    in
    H.div
        [ A.attribute "data-building-damage" ""
        , A.css
            [ S.row
            , S.justifyCenter
            ]
        ]
        [ H.div
            [ A.css
                [ S.wFull
                , S.maxW128
                ]
            ]
            [ buildingPortrait
                scenery
                panel
                damage.building
                description
                artwork
            ]
        ]


{-| A concealed gauge uses one representative vehicle for animation and audio.
-}
tankHealth : Unit -> HitPoints
tankHealth tank =
    tank.resources
        |> Maybe.map .hitPoints
        |> Maybe.withDefault { current = 1, maximum = 1 }


sabotageBlastAt : Panel -> SabotageEncounter -> Float
sabotageBlastAt panel sabotage =
    case sabotage.saboteur of
        TankSaboteur _ ->
            CombatAttack.anticipationMs + attackDelay panel

        _ ->
            2400


exhaustionHealth : Unit -> CombatHealth
exhaustionHealth unit =
    let
        before : HitPoints
        before =
            unit.resources
                |> Maybe.map .hitPoints
                |> Maybe.withDefault { current = 16, maximum = 16 }
    in
    { before = before
    , after = { current = 0, maximum = before.maximum }
    }


armyStyleFor : Scenery -> Unit -> Maybe ArmyStyle
armyStyleFor scenery unit =
    case scenery.armyStyle of
        Just selection ->
            if unit.playerNumber == selection.player then
                Just selection.style

            else
                Nothing

        Nothing ->
            Nothing


exhaustionScene : Scenery -> Panel -> Unit -> Html Msg
exhaustionScene scenery panel unit =
    let
        path : String
        path =
            Unit.mapPosition unit
                |> Maybe.map (backdropAt scenery panel)
                |> Maybe.withDefault (backdropPath scenery.map.theme scenery.map.baseTile)

        appearance : Appearance
        appearance =
            unit
                |> Unit.setEntrenchment Entrenchment.Exposed
                |> UnitSprite.appearance
    in
    scene
        (Just path)
        "none"
        (Unit.label unit ++ "; ran out of supplies")
        (CombatFormation.exhaustionToSvg
            (BackdropCalibration.find { backdrop = path, unitKind = unit.kind } scenery.calibrations)
            (armyStyleFor scenery unit)
            panel.elapsed
            (exhaustionHealth unit)
            appearance
        )


sabotageScene : Scenery -> Panel -> SabotageEncounter -> Html Msg
sabotageScene scenery panel sabotage =
    let
        building : Building
        building =
            sabotage.building

        age : Float
        age =
            panel.elapsed - sabotageBlastAt panel sabotage

        shownBuilding : Building
        shownBuilding =
            if age >= CombatExplosion.spriteDisappearsAt then
                { building | hp = { current = 0, maximum = building.hp.maximum } }

            else
                building

        charge : List (Svg Msg)
        charge =
            if (sabotage.saboteur == InfantrySaboteur) && (panel.elapsed >= 1350) && (age < 0) then
                [ Svg.image
                    [ SA.x "35"
                    , SA.y "42"
                    , SA.width "10"
                    , SA.height "10"
                    , SA.xlinkHref (Order.image Order.Sabotage)
                    ]
                    []
                ]

            else
                []

        blast : List (Svg Msg)
        blast =
            if (age >= 0) && (age < CombatExplosion.durationMs) then
                [ Svg.g
                    [ SA.transform "translate(52 34) scale(2.2)" ]
                    [ CombatExplosion.toSvg SpriteFacing.Left age ]
                ]

            else
                []

        artwork : List (Svg Msg)
        artwork =
            [ Svg.image
                [ SA.x "29"
                , SA.y "9"
                , SA.width "48"
                , SA.height "48"
                , SA.xlinkHref (Building.image shownBuilding)
                ]
                []
            ]
                ++ charge
                ++ blast
    in
    buildingPortrait
        scenery
        panel
        shownBuilding
        (Building.kindLabel building.kind ++ "; destroyed by sabotage")
        artwork


buildingPortrait :
    Scenery
    -> Panel
    -> Building
    -> String
    -> List (Svg Msg)
    -> Html Msg
buildingPortrait scenery panel building description artwork =
    let
        terrain : Terrain
        terrain =
            Map.terrainAt scenery.map building.position

        name : String
        name =
            Building.kindLabel building.kind

        meter : Html Msg
        meter =
            healthBar (name ++ " health") Nothing building.hp
    in
    H.div
        [ A.class portraitClass
        , A.css
            [ S.col
            , S.g2
            ]
        ]
        [ H.div
            [ A.class portraitArtClass ]
            [ scene
                (Just (backdropPath scenery.map.theme terrain))
                (rumbleTransform panel)
                description
                artwork
            ]
        , portraitCaption
            [ meter
            , H.span
                []
                [ H.text name ]
            ]
        ]


unconfirmedFog : Svg Msg
unconfirmedFog =
    Svg.g
        [ Aria.hidden True ]
        [ Svg.rect
            [ SA.x "-4"
            , SA.y "-4"
            , SA.width "104"
            , SA.height "72"
            , SA.fill S.gray3Str
            , SA.opacity "0.8"
            ]
            []
        , questionMark
        ]


questionMark : Svg msg
questionMark =
    Svg.text_
        [ SA.x "48"
        , SA.y "32"
        , SA.dy "0.35em"
        , SA.textAnchor "middle"
        , SA.fontSize "28"
        , SA.fill S.gray5Str
        , SA.stroke S.gray0Str
        , SA.strokeWidth "0.5"
        ]
        [ Svg.text "?" ]


portrait : Scenery -> Panel -> PortraitDamage -> Unit -> Html Msg
portrait scenery panel damage unit =
    let
        bonuses : { flank : Bool, ambush : AmbushBonus }
        bonuses =
            case panel.encounter of
                Exchange exchange ->
                    if unit.id == exchange.attacker.id then
                        { flank = exchange.attackerFlankBonus
                        , ambush = exchange.attackerAmbushBonus
                        }

                    else if unit.id == exchange.target.id then
                        { flank = exchange.targetFlankBonus
                        , ambush = exchange.targetAmbushBonus
                        }

                    else
                        { flank = False, ambush = AmbushBonus.None }

                _ ->
                    { flank = False, ambush = AmbushBonus.None }

        corner : Css.Style
        corner =
            case unit.spriteFacing of
                SpriteFacing.Right ->
                    Css.property "left" "var(--combat-bonus-inset, 0.5rem)"

                SpriteFacing.Left ->
                    Css.property "right" "var(--combat-bonus-inset, 0.5rem)"

        caption : Html Msg
        caption =
            case panel.encounter of
                Sabotage _ ->
                    if unit.resources == Nothing then
                        H.text ""

                    else
                        playerCaption

                _ ->
                    playerCaption

        playerCaption : Html Msg
        playerCaption =
            case ListUtil.find (\player -> player.playerNumber == unit.playerNumber) scenery.players of
                Just player ->
                    participantCaption scenery.mobile panel damage.stage unit player

                Nothing ->
                    H.text ""

        artwork : Html Msg
        artwork =
            portraitScene scenery panel damage unit

        sceneWithCaption : Html Msg
        sceneWithCaption =
            if scenery.mobile then
                H.div
                    [ A.css
                        [ S.relative
                        , S.mAuto
                        , fullscreenSceneWidth
                        ]
                    ]
                    [ artwork
                    , caption
                    ]

            else
                artwork

        footerCaption : Html Msg
        footerCaption =
            if scenery.mobile then
                H.text ""

            else
                caption

        flankChip : Html Msg
        flankChip =
            if bonuses.flank then
                combatBonusChip "data-flank-bonus" "flank bonus"

            else
                H.text ""

        ambushChip : Html Msg
        ambushChip =
            case bonuses.ambush of
                AmbushBonus.Ambush ->
                    combatBonusChip "data-ambush-bonus" "ambush"

                AmbushBonus.SuperAmbush ->
                    combatBonusChip "data-super-ambush-bonus" "ambush"

                AmbushBonus.None ->
                    H.text ""

        bonusChips : Html Msg
        bonusChips =
            H.div
                [ A.css
                    [ S.absolute
                    , S.top2
                    , corner
                    , S.col
                    , S.g1
                    , S.pointerEventsNone
                    ]
                ]
                [ flankChip
                , ambushChip
                ]
    in
    H.div
        [ A.class portraitClass
        , A.css
            [ S.col
            , S.g2
            ]
        ]
        [ H.div
            [ A.class portraitArtClass
            , A.css [ S.relative ]
            ]
            [ sceneWithCaption
            , bonusChips
            ]
        , footerCaption
        , CombatReadiness.toHtml unit.combatState
        ]


combatBonusChip : String -> String -> Html Msg
combatBonusChip attribute label =
    H.span
        [ A.attribute attribute ""
        , A.css
            [ S.px2
            , S.py1
            , S.bgYellow1
            , S.textYellow6
            , S.border
            , S.borderGray4
            , S.noWrap
            ]
        ]
        [ H.text label ]


participantCaption : Bool -> Panel -> TimedDamage -> Unit -> Player -> Html Msg
participantCaption mobile panel damage unit player =
    let
        unitName : String
        unitName =
            UnitKindLabel.label unit.kind

        hitPoints : HitPoints
        hitPoints =
            case List.minimum (formationImpactStarts panel unit damage.health) of
                Just startsAt ->
                    if panel.elapsed >= startsAt + damage.impactDelay + impactContactDelayMs then
                        damage.health.after

                    else
                        damage.health.before

                Nothing ->
                    damage.health.before

        meter : Html Msg
        meter =
            healthBar
                (player.name ++ "'s " ++ unitName ++ " health")
                (Just unit.playerNumber)
                hitPoints
    in
    if mobile then
        healthBarOverlay meter

    else
        portraitCaption
            [ meter
            , H.span
                [ A.title player.name
                , A.css
                    [ S.px2
                    , S.fontSizeRem 0.875
                    , S.textEllipsis
                    , S.textGray4
                    ]
                ]
                [ H.text player.name ]
            , H.span
                []
                [ H.text unitName ]
            ]


portraitCaption : List (Html Msg) -> Html Msg
portraitCaption content =
    H.div
        [ A.css
            [ S.col
            , S.bgNightwood3
            , S.indentStrong
            , S.textAlignCenter
            , S.shrink0
            ]
        ]
        content


healthBarOverlay : Html Msg -> Html Msg
healthBarOverlay meter =
    H.div
        [ A.css
            [ S.absolute
            , S.top0
            , S.left0
            , S.right0
            , S.pointerEventsNone
            ]
        ]
        [ meter ]


healthBar : String -> Maybe PlayerNumber -> HitPoints -> Html Msg
healthBar label owner hitPoints =
    let
        fill : Css.Style
        fill =
            case owner of
                Just PlayerNumber.Player1 ->
                    S.bgRed1

                Just PlayerNumber.Player2 ->
                    S.bgBlue1

                Nothing ->
                    S.bgGray4

        percent : Float
        percent =
            clamp 0 100 (100 * toFloat hitPoints.current / toFloat (max 1 hitPoints.maximum))
    in
    H.div
        [ Aria.role Aria.Meter
        , Aria.label label
        , Aria.valueMin 0
        , Aria.valueMax hitPoints.maximum
        , Aria.valueNow hitPoints.current
        , A.css
            [ S.bgGray0
            , S.h3px
            ]
        ]
        [ H.div
            [ A.css
                [ fill
                , S.hFull
                , S.widthPct percent
                ]
            ]
            []
        ]


{-| Both confirmed exchanges and landings from concealed guns can have observed
targets. Only the bombarded participant shelters; firing guns keep their artwork.
-}
trenchOccupancy : Appearance -> Panel -> Unit -> CombatFormation.TrenchOccupancy
trenchOccupancy appearance panel unit =
    let
        entrenchedInfantry : Bool
        entrenchedInfantry =
            (appearance.kind == UnitKind.Infantry) && (appearance.entrenchment == Entrenchment.Entrenched)

        underIndirectFire : Bool
        underIndirectFire =
            case panel.encounter of
                Exchange exchange ->
                    (exchange.kind == CombatKind.IndirectFire) && (unit.id == exchange.target.id)

                Impact impact ->
                    Maybe.map (.unit >> .id) impact.target == Just unit.id

                _ ->
                    False
    in
    if entrenchedInfantry && underIndirectFire then
        CombatFormation.ShelteringUnderground

    else
        CombatFormation.Occupied


singlePortraitDamage : Panel -> Unit -> CombatHealth -> PortraitDamage
singlePortraitDamage panel unit health =
    let
        stage : TimedDamage
        stage =
            exchangeDamage panel unit health
    in
    { stage = stage, groundImpacts = stage.trenchImpacts }


targetPortraitDamage : Panel -> Target -> ImpactEncounter -> PortraitDamage
targetPortraitDamage panel target impact =
    let
        targetStages : List TimedDamage
        targetStages =
            targetDamageStages panel target impact

        selectStage : TimedDamage -> TimedDamage -> TimedDamage
        selectStage next current =
            -- A shell after the kill can hit the same ground while the last
            -- unit animation stays in place, including a trench loss marker.
            if (next.health.before.current > 0) && (panel.elapsed >= CombatAttack.anticipationMs + next.impactDelay) then
                next

            else
                current

        groundImpacts : TimedDamage -> List Float
        groundImpacts stage =
            if List.isEmpty (scheduledImpacts panel target.unit stage) then
                [ CombatAttack.anticipationMs + stage.impactDelay ]

            else
                stage.trenchImpacts
    in
    case targetStages of
        first :: later ->
            { stage = List.foldl selectStage first later
            , groundImpacts = List.concatMap groundImpacts targetStages
            }

        [] ->
            singlePortraitDamage panel target.unit target.health


portraitScene : Scenery -> Panel -> PortraitDamage -> Unit -> Html Msg
portraitScene scenery panel damage unit =
    let
        health : CombatHealth
        health =
            damage.stage.health

        insideFortress : Building -> Bool
        insideFortress building =
            (building.kind == BuildingKind.Fortress)
                && (Unit.mapPosition unit == Just building.position)

        appearance : Appearance
        appearance =
            if List.any insideFortress scenery.buildings then
                UnitSprite.appearance (Unit.setEntrenchment Entrenchment.Exposed unit)

            else
                UnitSprite.appearance unit

        loadout : CombatInfantry.Loadout
        loadout =
            infantryLoadout panel unit

        animation : CombatFormation.Animation
        animation =
            { elapsed = panel.elapsed
            , impactDelay = damage.stage.impactDelay
            , attack = attackFor panel unit
            , impacts = impacts
            , armyStyle = armyStyleFor scenery unit
            , infantryLoadout = loadout
            , trenchOccupancy = trenchOccupancy appearance panel unit
            }

        impacts : CombatFormation.Impacts
        impacts =
            if isEntrenchedInfantry unit then
                CombatFormation.TrenchImpacts damage.groundImpacts

            else
                CombatFormation.CasualtyImpacts

        path : String
        path =
            Unit.mapPosition unit
                |> Maybe.map (backdropAt scenery panel)
                |> Maybe.withDefault (backdropPath scenery.map.theme scenery.map.baseTile)

        formationLabel : String
        formationLabel =
            case animation.infantryLoadout of
                CombatInfantry.Bazookas ->
                    ": two-person bazooka teams; "

                CombatInfantry.SmallArms ->
                    case animation.trenchOccupancy of
                        CombatFormation.ShelteringUnderground ->
                            ": sheltering underground in empty trenches; "

                        CombatFormation.Occupied ->
                            ": "

        description : String
        description =
            Unit.label unit
                ++ formationLabel
                ++ String.fromInt
                    (CombatFormation.figureCount
                        animation.infantryLoadout
                        unit.kind
                        health.before.current
                    )
                ++ " before combat, "
                ++ String.fromInt
                    (CombatFormation.figureCount
                        animation.infantryLoadout
                        unit.kind
                        health.after.current
                    )
                ++ " remaining"

        transform : String
        transform =
            if unit.kind == UnitKind.Infantry then
                "none"

            else
                rumbleTransform panel

        formation : List (Svg Msg)
        formation =
            CombatFormation.toSvgWithCalibration
                (BackdropCalibration.find
                    { backdrop = path
                    , unitKind = unit.kind
                    }
                    scenery.calibrations
                )
                animation
                health
                appearance

        groundBursts : List (Svg Msg)
        groundBursts =
            case impacts of
                CombatFormation.TrenchImpacts _ ->
                    []

                CombatFormation.CasualtyImpacts ->
                    List.filterMap
                        (\startsAt -> landingBurst 1 (panel.elapsed - startsAt))
                        damage.groundImpacts
    in
    scene (Just path) transform description (formation ++ groundBursts)


{-| Review artwork with the exact gameplay crop, sprites, and formation placements.
The preview holds an undamaged formation still, without inventing a combat event.
-}
preview : Maybe BackdropCalibration.Calibration -> String -> Int -> Appearance -> Html msg
preview calibration path hitPoints unit =
    let
        health : CombatHealth
        health =
            { before = { current = hitPoints, maximum = 16 }
            , after = { current = hitPoints, maximum = 16 }
            }
    in
    scene (Just path)
        "none"
        (UnitKindLabel.label unit.kind)
        (CombatFormation.toSvgWithCalibration calibration
            { elapsed = 0
            , impactDelay = 0
            , attack = CombatAttack.NotAttacking
            , impacts = CombatFormation.CasualtyImpacts
            , armyStyle = Nothing
            , infantryLoadout = CombatInfantry.SmallArms
            , trenchOccupancy = CombatFormation.Occupied
            }
            health
            unit
        )


scene : Maybe String -> String -> String -> List (Svg msg) -> Html msg
scene path transform description figures =
    let
        background : String -> Svg msg
        background imagePath =
            Svg.image
                [ SA.xlinkHref imagePath
                , SA.x "-4"
                , SA.y "-4"
                , SA.width "104"
                , SA.height "72"
                , SA.preserveAspectRatio "xMidYMid slice"
                , Aria.hidden True
                ]
                []

        content : List (Svg msg)
        content =
            case path of
                Nothing ->
                    figures

                Just imagePath ->
                    background imagePath :: figures
    in
    Svg.svg
        [ SA.viewBox "0 0 96 64"
        , Aria.role Aria.Image
        , Aria.label description
        , A.attribute "data-combat-backdrop" (Maybe.withDefault "" path)
        , SA.css
            [ S.block
            , S.wFull
            , S.minW0
            , S.bgNightwood3
            , S.indentStrong
            , S.aspectRatio { width = 3, height = 2 }
            ]
        ]
        [ Svg.g
            [ SA.class "fightlines-combat-rumble"
            , SA.css
                [ S.transform transform
                , Css.property "transform-origin" "48px 32px"
                ]
            ]
            content
        ]


ruinedCityBackdropPath : MapTheme -> String
ruinedCityBackdropPath theme =
    case theme of
        MapTheme.Snow ->
            "assets/combat-backdrops-anime-v1/snowy-ruined-city.png"

        _ ->
            "assets/combat-backdrops-anime-v1/ruined-city.png"


buildingBackdropPath : MapTheme -> BuildingKind -> String
buildingBackdropPath theme kind =
    case ( theme, kind ) of
        ( MapTheme.Snow, BuildingKind.Fortress ) ->
            "assets/combat-backdrops-anime-v1/snowy-fortress.png"

        ( _, BuildingKind.Fortress ) ->
            "assets/combat-backdrops-anime-v1/fortress.png"

        ( MapTheme.Snow, BuildingKind.Refinery ) ->
            "assets/combat-backdrops-anime-v1/snowy-refinery.png"

        ( _, BuildingKind.Refinery ) ->
            "assets/combat-backdrops-anime-v1/refinery.png"

        ( MapTheme.Snow, BuildingKind.City ) ->
            "assets/combat-backdrops-anime-v1/snowy-city.png"

        ( _, BuildingKind.City ) ->
            "assets/combat-backdrops-anime-v1/city.png"

        ( MapTheme.Snow, _ ) ->
            "assets/combat-backdrops-anime-v1/snowy-depot.png"

        _ ->
            "assets/combat-backdrops-anime-v1/depot.png"


imagePaths : MapTheme -> List String
imagePaths theme =
    List.map (backdropPath theme)
        [ Terrain.Plain
        , Terrain.Forest
        , Terrain.Hills
        , Terrain.Mountains
        , Terrain.Water
        , Terrain.Beach
        , Terrain.Road Road.NorthSouth
        ]
        ++ [ buildingBackdropPath theme BuildingKind.Supply
           , buildingBackdropPath theme BuildingKind.Fortress
           , buildingBackdropPath theme BuildingKind.Refinery
           , buildingBackdropPath theme BuildingKind.City
           , ruinedCityBackdropPath theme
           ]
