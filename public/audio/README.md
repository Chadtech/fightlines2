# Runtime audio

## Infantry movement

`movement/infantry-stib-2x.ogg` is the approved 12.909-second stereo, 48kHz
marching loop, encoded at Vorbis quality 6 from its WAV master without changing
pitch or channel layout, with a baked-in −6dB gain reduction.

- Source: [marching-loop.aif by stib](https://freesound.org/people/stib/sounds/240724/).
- License: **CC0**, as listed on the source page.
- Downloaded rendition: [public high-quality MP3](https://cdn.freesound.org/previews/240/240724_470543-hq.mp3).
- Processing: Rubber Band R3, `--fine --tempo 2 --pitch 0`, halves the
  25.818-second recording's duration while preserving pitch.

The source, page snapshot, WAV master, MP3 audition and hashes remain in the
ignored `audio-experiments/infantry-marching-stib-v1/` directory. No EQ,
normalization, downmixing, or baked-in fades were added. Infantry and field guns
share this marching loop and use the same per-unit random offsets, continuity,
visibility gating and start/stop fades as vehicle movement in live games and
logged replays.

## Vehicle movement

The approved six-second mono, 48kHz loops are encoded at Vorbis quality 6 from
the local audition WAV masters, with a baked-in −6dB gain reduction:

| Runtime file | Recording | Source excerpt |
| --- | --- | --- |
| `movement/tank-monosfera-6s.ogg` | [tank_engine.wav by monosfera](https://freesound.org/people/monosfera/sounds/572294/) | 27.8–34.4s |
| `movement/truck-volvo-6s.ogg` | [Volvo Semi Truck OB Highway Drive Med 03 M2 by Richard King / Pro Sound Effects](https://www.prosoundeffects.com/sound-effects/PSE_KCVV4/GnTXs/volvo-semi-truck-ob-highway-drive-med-03-m2) | 32.0–38.6s |

Both excerpts use a 600ms equal-power overlap, a 35Hz high-pass filter and gentle
short-term level smoothing limited to ±2dB. The audition masters have an overall
RMS of −22dBFS; the quieter runtime files measure approximately −28dBFS. The approved
audition Vorbis files, WAV masters, extraction metadata and source hashes are retained in
the ignored `audio-experiments/vehicle-movement-recordings-v1/` directory under
`tank-revision-v2/` and `truck-revision-v2/`.

All three movement recordings apply the same reduction directly in the runtime
files, including the marching loop shared by infantry and field guns. Re-export
from the retained WAV masters with FFmpeg's `-af volume=-6dB -c:a libvorbis -q:a 6`,
preserving the existing attribution metadata. Keep the audition masters at their
original gain; apply this reduction once when encoding runtime assets. Duration,
loop timing, sample rate, channel layout and browser playback gain are unchanged.

The tank source is **CC0**, extracted from its public high-quality MP3 rendition.
The Volvo source is **paid**, and this development asset derives from its public
audition MP3. Purchase/use a licensed master and re-extract the same approved
section before distributing the game; possession of the preview is not a license.

Each moving vehicle has its own looping browser source with an independent
random start offset. Refreshing a movement snapshot retains existing voices;
removing a unit fades only that voice out. Only observed battlefield movement
produces audio. Pauses, camera holds, loss dialogs, page changes and hidden tabs
stop it. The six-second recordings have no baked-in start or stop fades; the
manager applies 15ms/20ms fades when movement actually starts/stops.

## UI switches

The switch cues are excerpts from two **CC0** recordings by **Joseph Sardin**
on BigSoundBank:

- [Switch desk lamp, sound 0036](https://bigsoundbank.com/interrupteur-s0036.html):
  [original WAV](https://bigsoundbank.com/UPLOAD/bwf-en/0036.wav).
- [Old switch, sound 0540](https://bigsoundbank.com/vieil-interrupteur-s0540.html):
  [original WAV](https://bigsoundbank.com/UPLOAD/bwf-en/0540.wav).
- [Source licensing](https://bigsoundbank.com/licenses.html). Both source pages
  identify the recordings as CC0, permitting commercial use and editing without
  mandatory attribution.

| Cue / file | Approved audition | Source excerpt | Duration |
| --- | --- | --- | --- |
| `affirm` / `ui-affirm-switch-v1.ogg` | Desk-lamp press | 0036: 1.865–2.095s | 230ms |
| `cancel` / `ui-cancel-switch-v1.ogg` | Desk-lamp release | 0036: 2.265–2.495s | 230ms |
| `confirm` / `ui-confirm-switch-v1.ogg` | A, old switch | 0540: 3.035–3.335s | 300ms |

The runtime Vorbis files are encoded at quality 6 directly from the approved
WAV auditions. Affirm and cancel retain their original mono 44.1kHz recording
and gain, with a 1ms fade in and 12ms fade out. Confirm is mono 48kHz, with a
1ms fade in and 30ms fade out, peak-normalized to −8 dBFS in the audition.
No pitch shifting, EQ, compression, synthesis, or reverb was added.
Artist, source URL, and CC0 license are embedded in the Ogg metadata.

Source WAVs, page snapshots, audition WAVs, exact extraction intervals and source
hashes are retained in the ignored `audio-experiments/command-console-switch-0036/`
and `audio-experiments/command-console-confirm-v1/` directories. Normal builds
need only the runtime Oggs.

## Invalid selection

`invalid` / `ui-invalid-buzzer-v1.ogg` is an original synthesized relay buzz.
The approved `A-single.wav` audition keeps the first 145ms of the two-buzz
version with a 10ms fade at the end. The comparison boosted the reference
switch click by 9dB. To preserve that balance with the in-game click, the
mono 48kHz runtime file uses `-af volume=-9dB -c:a libvorbis -q:a 6`.
It plays once on the interface channel for a rejected planning choice.

## Factory purchases and deployments

Both interface cues are 326ms, mono, 48kHz. The source recordings come from
the public high-quality MP3 previews on Freesound under
[CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).

- `factory-purchase-v1.ogg` uses the approved `factory-audition-v4/B-quick.wav`.
  The original B audition uses 0.074–0.574s of
  [Cash Register Fake by CapsLok](https://freesound.org/people/CapsLok/sounds/184438/).
  B-quick joins 132–214ms and 248–500ms of B with an 8ms crossfade and
  a 7ms fade-in, shortening the rattle while preserving the bell.
- `factory-deploy-v1.ogg` uses the approved `factory-audition-v3/H-2.5x.wav`.
  H layers an [air release by mcpable](https://freesound.org/people/mcpable/sounds/131934/),
  [roll-up garage door by FOSSarts](https://freesound.org/people/FOSSarts/sounds/761944/),
  [metal door slam by craigsmith](https://freesound.org/people/craigsmith/sounds/483191/)
  and [hydraulic elevator door by DanJFilms](https://freesound.org/people/DanJFilms/sounds/845142/).
  Rubber Band 4.0.0 (`--fine --tempo 2.5`) shortened the 815ms mix without
  changing pitch. The approved edit includes 2ms and 9ms edge fades and +3.2dB.

The ignored `audio-experiments/factory-audition-v1/` through
`factory-audition-v4/` directories retain the WAVs and `sources.json` edit
details. Re-export directly from the approved WAVs with FFmpeg
(`-c:a libvorbis -q:a 6`), preserving the artist, source URLs and license
in the Ogg tags. Both masters already include all timing and gain changes.

## Chat notifications

`chat-received-radio-v1.ogg` is the approved **C2** audition: the first beep
followed by the original crackle from a real Cobra walkie-talkie, recorded with
a Zoom H4n. It is mono, 48kHz, and 233.5ms long, encoded at Vorbis quality 6
directly from the approved WAV master.

- Source: [Walkie Talkie famous beep by SEF7](https://freesound.org/people/SEF7/sounds/701326/).
- License: [CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/),
  listed on the source page and embedded with the author/source in the Ogg.
- Public rendition: [high-quality MP3](https://cdn.freesound.org/previews/701/701326_15203576-hq.mp3).
- Processing: retain 0–0.114s and 0.319–0.440s, removing the two middle tones;
  join with a 1.5ms linear crossfade. Preserve the audition's mono downmix,
  edge fades and −4.917906dB gain, with original pitch and speed.
- [Source manifest](chat-received-radio-v1.json) records source/master/runtime
  hashes and extraction details.

The source, page snapshot, approved master and `simplify-c.py` remain under the
ignored `audio-experiments/chat-notifications-recordings-v1/` directory.
`chat-sent-radio-v1.ogg` uses the third, higher beep (approximately 2kHz) from
the same Cobra recording, immediately followed by its original cutoff crackle.
It is mono, 48kHz and 220ms long. Extract 0.220–0.440s from the original C
audition master, add a 1ms fade-in, and preserve its gain, 4ms ending fade, pitch
and speed. The final 119.5ms of the WAV master is sample-identical to the
receive cue's cutoff. Encode as Vorbis quality 6. Its
[source manifest](chat-sent-radio-v1.json) records provenance and hashes; the
WAV master remains in the same ignored auditions directory.

`chatReceived` and `chatSent` use the interface volume channel and the ordinary
mute, gesture-unlock and hidden-page behavior. Live lobby/game polls request one cue
for a batch containing new messages from another sender. Initial history,
duplicate polls, send acknowledgments and the player's own poll echoes stay silent.
Lobby/game send helpers request `chatSent` immediately after accepting a valid
submission, including Enter, the send button and retry. Blank messages and
attempts blocked by a pending submission stay silent.

## Lobby presence

The approved lobby cues retain their recorded pitch, speed, stereo layout and
44.1kHz sample rate. Runtime Oggs are encoded at Vorbis quality 6 directly from
the approved WAV auditions, without further gain changes or effects.

| Cue / file | Source | Edit | Duration |
| --- | --- | --- | --- |
| `lobbyPlayerJoined` / `lobby-player-joined-pager-v1.ogg` | [Fire Pager by jason](https://soundbible.com/1766-Fire-Pager.html), public domain | Two consecutive beeps from 0.345–0.555s, with their original spacing | 210ms |
| `lobbyPlayerLeft` / `lobby-player-left-scanner-v1.ogg` | [Store Scanner Beep by zerolagtime](https://freesound.org/people/zerolagtime/sounds/144418/), CC0 | 0–0.300s, preserving the beep and short decay | 300ms |

The pager uses the source WAV. The scanner uses the public high-quality MP3
rendition; its creator credits the original recording to bsumusictech and had
already removed background noise and added light reverb. The approved edits
add only linear edge fades (pager: 1ms in/5ms out; scanner: 1ms in/20ms out) and
constant gain to −9dBFS peak. No pitch shifting, time stretching, EQ or additional
reverb was added.

[Source manifest](lobby-presence-v1.json) records exact intervals, gain, licenses
and source/master/runtime hashes. Source files, page snapshots and approved WAV
auditions remain in the ignored `audio-experiments/lobby-presence-v1/` directory.

Both cues use the interface channel and existing mute, gesture-unlock and
hidden-page behavior. Lobby snapshot updates play once when the roster grows
or shrinks, including adding/removing AI. Initial loading, repeated polls,
side swaps and started-game snapshots stay silent. Closing a human player's
tab currently retains their membership, so it does not produce a departure cue.

## Matchmaking ready

`match-making-ready-v1.ogg` is the approved three-second trim of
`simple-welcome-stretched`: a simplified retro synth welcome with a low opening
note and a fuller final chord. It plays once when matchmaking enters get-ready,
including when resuming an active countdown, through the interface volume channel
and ordinary mute, gesture-unlock, and hidden-page handling. Countdown updates
and game navigation do not replay it.

- Source: [monophonic synth fanfare sound by _def](https://freesound.org/people/_def/sounds/751890/).
- License: **CC0 1.0**, as listed on the source page.
- The source was made with Ableton Live's Wavetable synthesizer to evoke analog
  synthesizers. This is an edited synth recording.
- Processing: simplify the original melody to its opening and final note;
  layer the final note with supporting pitches, add short stereo reflections,
  and low-pass at 8.5kHz. Stretch the entire 2.15-second audition to six seconds
  with pitch preserved, then retain exactly the first three seconds.
- Runtime: stereo, 48kHz Vorbis quality 6, encoded directly from the approved
  three-second WAV master with no further processing or gain change.

[Source manifest](match-making-ready-v1.json) records the derivation, source and
master hashes, and runtime hash. Recordings, preparation scripts, and auditions
remain in the ignored `audio-experiments/match-ready-*` directories.

## Previous gamelan UI cues (inactive)

The three UI cues are excerpts from **Javanese Court Gamelan 2 - Indonesia** by
**RTB45**, a single 3:55.816 performance by the court musicians of the Royal
Palace of the Sultan of Yogyakarta, Java, Indonesia, recorded 6 November 2014.
They retain the performance's original pitches and shared recording character.

- Source and author: [Javanese Court Gamelan 2 - Indonesia by RTB45](https://freesound.org/people/RTB45/sounds/255543/)
- License: [Creative Commons Attribution 4.0 International](https://creativecommons.org/licenses/by/4.0/)
- Downloaded rendition: the complete public
  [high-quality MP3 preview](https://cdn.freesound.org/previews/255/255543_2409224-hq.mp3).

The previous UI set used these audition picks, with short, quickly fading tails:

| Cue / file | Audition pick | Role | Source excerpt | Duration |
| --- | --- | --- | --- | --- |
| `affirm` / `ui-affirm-gamelan-v4.ogg` | C06 | Open menu, revoke order | 01:35.484–01:35.664 | 180ms |
| `cancel` / `ui-cancel-gamelan-v4.ogg` | C19 | Close menu, keep planning | 01:06.482–01:06.642 | 160ms |
| `confirm` / `ui-confirm-gamelan-v4.ogg` | C07 | Submit turn, submit anyway | 00:49.067–00:49.287 | 220ms |

Changes from the original: excerpts trimmed and downmixed to mono, high-pass
filtered to reduce accompanying low instruments (80 Hz for affirm, 650 Hz for
cancel, 65 Hz for confirm), with a 1ms attack edge fade. The chosen audition
clips were shortened, retaining their first 35ms before an exponential fade to
−45 dB at the end, plus a final 15ms fade to zero. Peaks are normalized to
−8 dBFS. No pitch shifting, synthesis, or added reverb. These are ensemble
excerpts and retain some accompanying resonance.

The complete recording, source-page snapshot, original audition clips and
previous runtime versions are kept locally under the Git-ignored
`audio-experiments/gamelan-performance-v3/`. The current extraction script,
lossless masters, comparison preview and exact hashes live in its `snappy-v4/`
folder. Rebuild from the repository root with
`python3 audio-experiments/gamelan-performance-v3/snappy-v4/extract.py` when those
local sources exist. Normal game builds use the runtime Oggs and do not need the
source recording. This credit and the embedded Ogg attribution accompany those
clips.

The previous isolated demung cue remains in `audio-experiments/gamelan-metal-v2/`;
the rejected xylophone cue remains in `audio-experiments/gamelan-v1/`.

## Infantry firing

`combat/infantry-fire-heavy-v1.ogg` is the approved heavy 1.920-second stereo,
48kHz burst, encoded at Vorbis quality 6 from its approved WAV master with
a baked-in 2× amplitude boost (approximately +6dB).
`combat/infantry-fire-sources.json` retains the runtime and master hashes, source
URLs, licenses, and processing. Its three recorded layers are CC0 recordings
by qubodup: [M240H burst](https://freesound.org/people/qubodup/sounds/67566/),
[50 Cal MG](https://freesound.org/people/qubodup/sounds/239138/), and
[Machine Gun Burst](https://freesound.org/people/qubodup/sounds/482121/).
The mix uses their public high-quality MP3 renditions, continuous overlapping
weapon layers, a slowed heavy gun, reduced upper-frequency chatter, and original
low-frequency noise percussion attached to the recorded attacks. It retains
the audition's short edge fades; the baked-in boost raises its approximately
-20 LUFS target to -14 LUFS.

Live games and logged replays synchronize one voice per visibly firing
small-arms formation to the animation clock. Sound starts at the matching clip
offset and stops at the remaining firing deadline, including when the final
firing figure disappears. Return fire keeps its 45ms offset. Pauses, camera
holds, map peeks, leaving combat, mute, and hidden tabs stop the voice; resuming
seeks to the current animation position. Formation voices share the decoded
clip, blend at `1 / sqrt(count)` gain, and are independent
of impact/UI voice limits. Bazookas and the static entrenched artwork do not
trigger this sound.

Sources, page snapshots, generation scripts and the approved master remain in
the ignored `audio-experiments/infantry-fire-heavy-v1/` directory. Normal builds
need only the committed runtime asset and manifest.

## Tank firing

`combat/tank-fire-01.ogg` through `combat/tank-fire-05.ogg` are the five original
procedural tank-fire effects from the first sound-design pass. They are copied
unchanged from
`audio-experiments/first-pass-v1/public/audio/fightlines-v1/combat/combat.tank-fire-{01,02,03,04,05}.ogg`.
These mono, 48kHz Vorbis recordings last about 1.6 seconds each. The archive's
manifest and WAV masters retain the generation provenance; no gamelan recording
is used in these effects. Normal builds need only the committed runtime Oggs.

The audio manager preloads all five, cycles them per tank shot or bazooka
launch, and allows up to eight overlapping combat voices. Playback requests
follow the same theater clock and shot stagger as the firing sprites.

## Field gun firing

`combat/field-gun-fire-01.ogg` through `combat/field-gun-fire-05.ogg` are distinct
original procedural field-gun effects from the same first sound-design pass.
They are copied unchanged from
`audio-experiments/first-pass-v1/public/audio/fightlines-v1/combat/combat.field-gun-fire-{01,02,03,04,05}.ogg`.
Each lasts 1.8 seconds; the archive's manifest and WAV masters retain provenance.
These effects do not use the gamelan recording.

The manager preloads and cycles all five independently of tank variants, sharing
the eight combat voices. Each cue starts at its crew's muzzle flash, after
320ms of preparation, for direct fire, return fire, and visible indirect fire.

## Movement collisions

`movement/collision-thud-v1.ogg` is the approved 350ms thud from
[Car Accident with Squeal and Crash by HoBoTrails](https://freesound.org/people/HoBoTrails/sounds/426021/),
listed as CC0 1.0. The edit uses 1.402–1.752s of the public high-quality MP3
preview, at −1.2dB with a 2ms fade in and a quadratic fade from 85ms to 350ms.
The approved stereo 44.1kHz WAV was encoded as Vorbis quality 6 without another
gain change. Live games and replays play one thud at the start of each visible
collision hold through the movement volume channel.

## Truck passengers

`movement/truck-in-v1.ogg` and `movement/truck-out-v1.ogg` use the approved
Sound boot effects from `audio-experiments/truck-audition-v1/B-in.wav` and
`B-out.wav`. Both 640ms stereo masters were encoded at Vorbis quality 6
without gain changes. Live games and replays use the movement channel for
boarding and dismounting when the passenger appears in both projected frames.

## Combat spotlight

`combat/indirect-fire-spotlight-v2.ogg` is a 430ms edit of
[Anime_drama_shing_sword_2.wav by Euphrosyyn](https://freesound.org/people/Euphrosyyn/sounds/529019/),
released under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/).
The edit uses 0.025–0.455s of the public high-quality MP3, with a 6ms fade in,
a half-sine fade over the final 130ms, and −6.5dB of gain. The runtime clip
is stereo 48kHz Vorbis quality 6. Live games and logged replays play it through
the combat channel when both combatants are spotlighted before the theater.
Indirect-fire spotlights play the same cue for confirmed and unconfirmed
landings.

## Combat impacts

`combat/impact-01.ogg` through `combat/impact-05.ogg` reuse the five original
procedural small-explosion effects, copied unchanged from
`audio-experiments/first-pass-v1/public/audio/fightlines-v1/combat/combat.explosion-small-{01,02,03,04,05}.ogg`.
These mono, 48kHz Vorbis clips last about 1.1–1.2 seconds. The ignored archive
retains the manifest and WAV masters; normal builds use the runtime Oggs.

Live games and logged replays play them at the theater's projectile contacts,
20ms after each illustrated strike starts. This includes formation damage,
unconfirmed indirect landings, the later building strike, and sabotage.
Unconfirmed landings use the same generic blast without implying hidden damage.
Supply exhaustion has no impact cue. The manager cycles the five variants,
allows overlapping hits, and shares the eight-voice combat limit with firing.
Pauses, unchanged clocks, rewinds, and encounter changes do not replay cues.

## Combat-theater ambience

The five approved real field recordings are released under **CC0 1.0**, allowing
commercial use, adaptation and redistribution without required attribution.

| Runtime loop | Recording and author | Source selection |
| --- | --- | --- |
| `ambience/plains.ogg` | [Tall Grass Prairie, Oklahoma](https://freesound.org/people/felix.blume/sounds/215414/) — Félix Blume | 30–51s; approved plains choice C |
| `ambience/forest.ogg` | [Wind in the Trees](https://bigsoundbank.com/forest-wind-in-the-trees-s0904.html) — Joseph Sardin | 20–41s |
| `ambience/snow.ogg` | [Wind during snow storm #1](https://freesound.org/people/guyburns/sounds/473815/) — guyburns | 30–51s |
| `ambience/desert.ogg` | [Wind through cactus spines, Atacama](https://freesound.org/people/felix.blume/sounds/156414/) — Félix Blume | 20–41s |
| `ambience/beach.ogg` | [Sea Waves](https://bigsoundbank.com/sea-waves-s0698.html) — Joseph Sardin | 20–41s |

The public MP3 renditions were retained with their source pages and auditions in
ignored `audio-experiments/outdoor-ambience-recordings-v1/`. The original plains
pick, Wind in Tall Grass, was rejected and is not a runtime asset. Each selected
21-second section removes sub-bass below 45Hz, is level-matched to −24 LUFS,
and overlaps its final and first
second with a linear crossfade to produce a continuous 20-second stereo loop.
The body plays first, followed by the tail/head blend, so no edge fade or silence
is baked into the repeating recording. Export uses stereo 48kHz Vorbis quality 5.
Source URLs, licenses, hashes, exact processing and output hashes are committed in
`ambience/sources.json`; artist, source and license are also embedded in each Ogg.

Rebuild with `python3 tools/build-combat-ambience.py` when the retained source
recordings and FFmpeg are available. Normal builds use only the runtime files.

Theater scenes select plains for ordinary green terrain, forest for green forest,
snow or desert for those themes, and beach for water or beach in any theme.
Buildings inherit the destination terrain/theme. Only displayed, projected
participants contribute: hidden guns do not add a sound. The later building
scene uses only its destination environment.

Matching environments share one centered voice. Distinct environments blend at
`0.65 / sqrt(distinct environments)` gain per recording, with gentle stereo
positioning matching the portraits. Existing voices continue through ordinary
updates, held cards and map peeks; changes fade over 350ms. Replay pause and
leaving the theater fade them out. Hidden tabs and page exit stop immediately.
Ambience loads on demand, uses independent random loop offsets, respects master
volume, and has no effect on simulation or recorded results.
