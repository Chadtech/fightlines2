module Game.PlaybackAudio exposing
    ( Inputs
    , PlaybackAudio
    , refresh
    , silent
    , stop
    , sync
    , transition
    )

import Audio
import Effect as E exposing (Eff)
import Game.Map exposing (Map)
import Game.PlaybackPresentation as PlaybackPresentation
import Game.TurnPlayback as TurnPlayback



----------------------------------------------------------------
-- TYPES --
----------------------------------------------------------------


type alias Inputs =
    { animation : Maybe TurnPlayback.Playback
    , map : Map
    , movementPaused : Bool
    , skipLossDialogs : Bool
    }


type alias PlaybackAudio =
    { movement : List Audio.MovingUnit
    , ambience : List Audio.AmbientScene
    , infantryFire : List Audio.FiringInfantry
    }



----------------------------------------------------------------
-- HELPERS --
----------------------------------------------------------------


project : Inputs -> PlaybackAudio
project inputs =
    { movement =
        PlaybackPresentation.movingUnits
            { playback = inputs.animation
            , paused = inputs.movementPaused
            , skipLossDialogs = inputs.skipLossDialogs
            }
    , ambience =
        PlaybackPresentation.ambience
            { map = inputs.map
            , playback = inputs.animation
            , paused = False
            }
    , infantryFire =
        PlaybackPresentation.firingInfantry
            { playback = inputs.animation
            , paused = False
            }
    }



----------------------------------------------------------------
-- API --
----------------------------------------------------------------


silent : PlaybackAudio
silent =
    { movement = []
    , ambience = []
    , infantryFire = []
    }


sync :
    { before : PlaybackAudio, after : PlaybackAudio }
    -> Eff msg
sync { before, after } =
    E.batch
        [ E.audio
            (Audio.syncMovement
                { before = before.movement, after = after.movement }
            )
        , E.audio
            (Audio.syncAmbience
                { before = before.ambience, after = after.ambience }
            )
        , E.audio
            (Audio.syncInfantryFire
                { before = before.infantryFire, after = after.infantryFire }
            )
        ]


transition : { before : Inputs, after : Inputs } -> Eff msg
transition { before, after } =
    if before == after then
        E.none

    else
        let
            cues : List (Eff msg)
            cues =
                PlaybackPresentation.audioBetween
                    { before = before.animation
                    , after = after.animation
                    }
                    |> List.map E.audio

            loops : Eff msg
            loops =
                sync
                    { before = project before
                    , after = project after
                    }
        in
        E.batch (loops :: cues)


{-| Reannounce the active loops when playback holds on the same frame.
-}
refresh : Inputs -> Eff msg
refresh inputs =
    let
        audio : PlaybackAudio
        audio =
            project inputs
    in
    sync
        { before = audio
        , after = audio
        }


stop : Inputs -> Eff msg
stop inputs =
    sync
        { before = project inputs
        , after = silent
        }
