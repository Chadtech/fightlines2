# Development guide

Commands, app entry points, and tool workflows for local development.
Use the [architecture source map](../ARCHITECTURE.md) to find code owners and constraints,
[code style](../CODE_STYLE.md) before editing code, and
[code review](../CODE_REVIEW.md) before presenting changes.

- [Local setup](#local-setup)
- [Apps and source layout](#apps-and-source-layout) · [Admin](#admin-app)
- [Development fixture](#development-fixture)
- [Checks and builds](#checks-and-builds) · [check in workflow](#check-in-workflow) · [generated API](#generated-api)
- [Visual regression testing](VISUAL_TESTING.md)
- [Feature switches](#feature-switches) · [production and development bundles](#production-and-development-bundles)
- [Artwork and runtime assets](#artwork-and-runtime-assets)
- [Game archives and replay](#game-archives-and-replay)
- [Audio manager](#audio-manager)
- [Dev panel](#dev-panel)
- [Backdrop review](#backdrop-review) · [combat chart](#combat-chart)

## Local setup

Requires Rust/Cargo 1.89+, Elm 0.19.3, Node.js 24 LTS, npm, and Make.
Install `elm-format` for calibration generation and the development checks.

`.nvmrc` selects Node 24. With nvm, run `nvm install` once, then `nvm use` in
each terminal before running `node` or `npm` directly. Make and local release
preparation can also find the matching installation through nvm or farther down
`PATH` when a fresh Codex shell starts on an older Node.

```sh
npm ci
cp .env.example .env
make run
```

Each startup generates a fresh random seed and saves it in a private
`game-logs/server-start-*.json` record. Set `FIGHTLINES_SEED` only to reproduce a
specific seed for debugging; see [deployment](../DEPLOYMENT.md#game-archives).

## Apps and source layout

| App | Elm entry point | Browser entry files | Compiled Elm |
| --- | --- | --- | --- |
| Player, including matchmaking, lobbies, and live games | [`Fightlines.elm`](../src/Fightlines.elm) | `public/index.html`, `public/main.js` | `public/elm.js` |
| Admin at `/admin` | [`Admin.elm`](../src/Admin.elm) | `tools/admin/index.html`, `tools/admin/main.js` | `public/elm-admin.js` |
| DevTools at `/dev` | [`DevTools.elm`](../src/DevTools.elm) | `dev-tools/index.html`, `dev-tools/main.js` | `public/elm-dev-tools.js` |

All three apps use the common `Shared`, `Effect`, and `ApiRequest` modules.
Open [the tools index](http://127.0.0.1:8080/dev) for links to
`/dev/map-editor`, `/dev/logged-games`, `/dev/backdrop-review`, and `/dev/combat-chart`.
The player app uses `Route.navigate` and `Route.navigateReplacing` to account
for deployment state. Admin and DevTools use `Route.pushUrl` for in-app
navigation. `Route.load` loads a new document, and `Effect.loadUrl` does the
same for a browser-provided URL.

App-specific pages live under `src/Fightlines/Page/`, `src/Admin/Page/`, and
`src/DevTools/Page/`. The game domain, planning, and shared replay runtime live
in `src/Game/`. Game-specific views and checks live in `src/Game/View/` and
`src/Game/Checks/`. Generic controls live in `src/View/`.

## Admin app

`Admin.Page.Login` owns password input; `Admin.Page.Dashboard` owns the single
dashboard, selection, pagination, and polling. Game details and feedback expand
in place. Use **load analytics** to browse recorded player events.
Archive playback opens `Game.Replay` at `/admin/recordings/<id>`;
DevTools uses the same viewer with its own return URL. `Game.Archive` owns shared
archive data and selections. The dashboard's logout button navigates to
`/admin/sign-out`, which clears the admin session and returns to login.

Configure `FIGHTLINES_ADMIN_PASSWORD_HASH` to enable login, using
`cargo run --locked -- --hash-admin-password` and the private environment setup
in [deployment](../DEPLOYMENT.md#admin-dashboard-and-password-setup).
Leaving it unset keeps the app disabled. `make dev` never bypasses Admin login;
its existing `--game-logs` flag separately enables the local DevTools archive API.

## Development fixture

For a ready-to-view test game, run `make dev` and open
[http://127.0.0.1:8080/game/00000000000000000000000000000000](http://127.0.0.1:8080/game/00000000000000000000000000000000).
This seeds the first released map in the catalog (Supply Point in this checkout)
with two dummy players and previews
player 1 without creating a lobby, joining, or changing your identity
cookie. Refresh or bookmark that URL as you work. Restart the server to reset
the fixture and load scenario changes. Stop an existing server before switching
from `make run` to `make dev`.

The fixture is enabled only by `make dev` (or the server's `--dev-game` flag).
The development fixture is a read-only planning preview; use the normal two-player
lobby workflow to test submission and resolution.
Ordinary `make run` keeps the normal lobby workflow.

## Checks and builds

```sh
make combat-theater-calibrations # Generate the Elm catalog from saved backdrop settings
make sprites # Optional: re-export sprites using locally retained source artwork
make build   # Generate the API client and build the production frontend and backend
make check   # Routine formatting, lint, fast tests, and compilation
make check-visual # End-to-end Chromium screenshot comparisons
make check-all # Full checks, including slow AI simulations and visual tests
```

`make check` runs Rust formatting, Clippy with warnings denied, fast Rust tests, Elm
format validation, the behavior checks in `tools/check-*.cjs`, API generation,
and compilation of all three apps and shared views. Documentation-only changes need
content, link, and whitespace checks rather than a full build. Finish with
`git diff --check` and report any incomplete verification.

### Deployment rehearsal

`make rehearse-deployment` builds and runs real local Caddy/server processes in
isolated temporary directories. Set `CADDY=/absolute/path/to/caddy` when needed.
See [deployment draining](../DEPLOYMENT.md#deploying-updates-with-draining) for
interactive and HTTPS rehearsals, test coverage, and the separate Linux/systemd
verification required before production setup.

### Slow simulations

Long AI simulations use Rust's `#[ignore]` attribute with a reason naming
`make check-all`. They still compile during routine checks. `make check-all`
runs the same Rust checks with `--include-ignored`, so both fast and slow Rust tests
run once, then runs `make check-visual`. Install the pinned browser first with
`npm run test:visual:install`; see [visual regression testing](VISUAL_TESTING.md).
Run it before committing and pushing through the workflow below.

See [the November 2026 AI tournament](AI_TOURNAMENT.md) for the method and
results behind Artillery Spotters.

### Hard AI training

Hard embeds [the active checkpoint](../src/ai/learned/coordinated-resupply.json)
and scores the shared planner's forecasts with
[the learned evaluator](../src/ai/learned.rs). The checkpoint's feature names
and order must match [the runtime feature extractor](../src/ai/learned/features.rs).
The evaluator checks the feature layout, neural layer dimensions, and finite
parameters. After installing a candidate, update the reference scores in the
evaluator test and run `cargo test --bin fightlines-server ai::learned::`.

The local archive at `output/fightlines-ml/iterative-tournament-2026-11-24/`
contains the last tournament's frozen engine, `tournament_game.rs` for collecting
training positions, `warm_start.py` for fitting, and the checkpoints and results.
These files live outside Git. To start a new campaign, freeze the current engine
and maps in a separate run directory. The archived `prepare.py` patches an older
planner revision, so adapt it to the current source and use the active checkpoint
as the incumbent. Pair games with sides swapped on identical starts and evaluate
on maps or starting formations held out from fitting. Keep the seeds,
checkpoints, and per-game results so candidates can be compared again later.

### Check in workflow

Ask the agent to **check in all changes** to invoke the workflow in
[AGENTS.md](../AGENTS.md#check-in-workflow). This includes staged, unstaged, and
relevant untracked project files from all current work. The agent prepares or
reuses one version bump, reviews the changes, and runs `make check-all` and
`git diff --check`. It presents the version, file summary, check results, and
proposed commit message for approval before committing and pushing to `main`.

### Generated API

Rust's GraphQL objects and resolvers own the API contract. After changing that
contract, run `make generate-api` to export `schema.json` and regenerate the Elm
modules under `src/Api/`. Never edit those generated files manually. Compile the
callers to check that their selections still match the contract.

### Application version

`VERSION` contains the shared application version: a single positive integer.
Rust embeds it at compile time; `make app-version` generates the committed
`src/AppVersion.elm` constants for all three Elm apps. `VERSION_RELEASED_AT` stores
the version's release timestamp as `YYYY-MM-DDTHH:mm:ssZ`. Frontend builds and
checks regenerate the constants without changing that timestamp. The label beside
the upper-left speaker and the dev panel show the frontend's compiled version and
release time as `YYYY-MM-DD HH:mm:ss` in the browser's time zone. The mobile
layout hides the floating speaker and version label. Every structured server
diagnostic includes the backend's compiled `version` field, so an old browser
tab can be compared with the deployed server.

The check-in workflow runs `make bump-version` once before checks and approval:
`1` becomes `2`, then `3`, and so on. This updates `VERSION`, records the current
UTC time in `VERSION_RELEASED_AT`, and regenerates the Elm constants. The release
time identifies when the version was prepared for check-in, rather than when a
particular server deployed it. Cargo has its own package version.
Reuse a pending version bump when repeating checks or retrying a push. Ordinary
builds can regenerate derived files. The version increments only with
`make bump-version`.
When checking in outside the agent workflow, run `make bump-version` before
the release commit. Deploy the backend and frontend built from that commit.

## Feature switches

Frontend feature switches live in
[`src/Features.elm`](../src/Features.elm). `Features.Feature` is a custom type;
`Features.Model` holds a list of enabled features and checks membership.
`Shared.Model.features` loads from the `features` list under
`fightlines.localStorage` and refreshes on storage notifications. Missing storage
starts with no enabled features; malformed values also record a diagnostic.

Open the dev panel with backtick and select **features** to toggle local features.
Changes persist on this device, including across reloads and other open tabs.
The **placeholder** flag exercises the switch and storage flow.

Each AI checkpoint has its own switch. Enable a checkpoint, then create
a lobby and choose the opponent in the other player's slot.

- **ai checkpoint 040** adds **ai 040**. It uses the
  [November 23 replay-feedback model](../src/ai/learned/checkpoint-040.json)
  with the current game rules and shared tactical planner. It scores the
  original 38 inputs and skips Hard's additional withdrawal and coordinated
  resupply forecasts.
- **ai checkpoint 05h** adds **ai 05h**, the generation five winner of the
  industry league. It combines the 55-input evaluator inherited from 03f
  with 05h's purchase forecasts, factory deployments and transport planning.
  Choose a map with factories to see it buy and deploy reinforcements.
- **ai checkpoint 05b** adds **ai 05b**, the Industry League II champion.
  It retained [04e's network](../src/ai/learned/checkpoint-05b.json)
  and balanced factory strategy. Run `make dev` and open a lobby on
  localhost to try it on draft maps such as Locktown.

Turning a switch off preserves an existing selection until you choose another
opponent. Ongoing games and recordings keep their original opponent. Easy,
Medium, Hard and matchmaking are unchanged.

Army style switches change the current player's tank, truck, and unentrenched
infantry sprites on the live board, including turn playback. Trucks also use
their army style in the live combat theater. If several army styles are checked,
the first one listed in the Features tab wins. Turning off every army style
restores the standard sprites.

## Battlefield presentation

In live games and archive replays, the battlefield is pitched by 10 degrees.
The viewport adds stationary scanlines, RGB phosphor stripes, and a vignette.

Combat facing markers show a chevron for a cardinal
attack move, two lines from the tile corner to the midpoints of its forward
edges for a diagonal attack move, and a straight edge for a ready unit standing
ground. The markers draw above fog shading, which dims the terrain tint ahead
of attack movers. While planning or waiting for the opponent, saved friendly
orders show their opening facing. Other visible units with a facing from the
previous turn keep a fainter line. During playback, markers move with their
units at steady brightness. They follow the recorded heading used for
contact fire, including the diagonal portion of a right-angle turn. The
chosen final facing appears on arrival. Opposing units
show markers only while visible on the battlefield. Older recordings show only
the cues they captured.

The dev panel's **outlined combat facing** switch uses a deeper chevron and a
dark outline for cardinal and diagonal attack moves. It starts off.

The minimal battlefield layout is automatic. See
[touch navigation and narrow layouts](../ARCHITECTURE.md#touch-navigation-and-narrow-layouts)
for how the shared viewport state drives it and the
[design system](../DESIGN_SYSTEM.md#game-board) for the layout.

## Production and development bundles

`make build` compiles the Rust server with `--release` to
`target/release/fightlines-server` and the release supervisor to
`target/release/fightlines-supervisor`. `cargo run` still selects the game server
by default. Set `FIGHTLINES_ENV=production` when running
that server behind HTTPS; this enables secure cookies and rejects development
server flags. Ordinary local runs default to `development`. Runtime hosting policy
is separate from the frontend build flag below. See
[deployment](../DEPLOYMENT.md#digitalocean-droplet-with-https) for Caddy and systemd examples.

`make build` defaults to `PRODUCTION=true` for hosting. `make dev`, `make editor`,
and `make logs` use `PRODUCTION=false`; standalone `make frontend` and `make run`
also default to non-production. Override a command explicitly with
`PRODUCTION=true` or `PRODUCTION=false` when needed.
Production builds compile the player and Admin Elm apps with `--optimize`;
development builds retain Elm's development mode.
The generated `public/build-config.js` supplies the player app's
`isProduction` startup flag. All three apps use `public/elm-interop.js` for
shared startup flags, dialogs, audio, and browser storage.
The frontend target copies the Admin entry files to `public/admin.html` and
`public/admin.js` in every build. Development builds also copy the DevTools
entry files to `public/dev-tools.html` and `public/dev-tools.js`.
The player script handles clipboard commands; the tools script handles map
thumbnail commands.
The server serves the DevTools entry point for `/dev` and every path under
`/dev/`; Elm owns the individual tool routes and unknown-page handling. Other
app links load a new document. Tool data and mutations still require their
existing server flags and authorization checks. Production builds emit
the player and Admin apps and remove previous DevTools outputs from `public`, preserving
the sources in `dev-tools/`.
Live-game turn playback remains available. Rebuild with `make frontend` to restore
the development tools.

## About content

The home and game menus share the **about** dialog in
`src/Fightlines/View/About.elm`.
The `Section` type defines the available sections; `all` controls which appear
and their display order. Edit `sectionTitle` and `sectionBody` to fill in each
section. Contact uses real email, X, and GitHub links, requesting a new tab or
window with `target="_blank"`; email opens the visitor's configured mail handler.
Plain text sections use `View.Prose.paragraphs`: single source newlines become spaces
and blank lines create paragraph spacing. The privacy dialog shares that formatter.
The creator portrait source is `aboutPhotoSource`; its original proportions are
preserved. Rebuild the frontend after editing.

Edit the `PrivacyPolicy` branch of `sectionBody` in the same module to update
the privacy policy section.

## Artwork and runtime assets

Builds use the committed runtime sprites and desert SVG in `public/assets/`. Source artwork,
experiments and older exports are kept locally and ignored by Git. `make sprites`
requires that local `artwork/` directory; a fresh clone can build and run without it.
Local asset URLs use document-relative paths (`assets/...`, `audio/...`, and
`map-thumbnails/...`) so the server-supplied document base selects the deployment.
Backdrop calibration keys use the same relative paths as the artwork catalog.
The export scripts remain in `tools/`. Back up source artwork separately.

## Game archives and replay

Run `make logs` (or start the server with `--game-logs`) and open
[/dev/logged-games](http://127.0.0.1:8080/dev/logged-games) to browse recordings by name,
players, map, date, outcome, and completed turns. Choose **replay game** to inspect
the starting board, play/pause the game, jump between turns, or switch player views.
**play** continues through the remaining recorded turns; choosing a turn or using
**previous**/**next** plays that turn. Combat and loss dialogs use the usual controls.
Replay inspection and combat portraits show the recorded order, defensive
readiness, and weapon availability. Enable **show orders** to overlay the selected
turn's routes, stationary orders, facing, unloads, targets, and interrupted moves.
Selecting a unit emphasizes its order. Fog limits orders and readiness to the
viewed player's units; disable **fog of war** to inspect both sides.
`make dev` also enables these pages. On a development server with `--game-logs`,
anyone who can reach the server can view recordings. Production uses the
authenticated [Admin dashboard](../DEPLOYMENT.md#admin-dashboard-and-password-setup).
Recordings survive restarts when the server reuses its archive directory.

## Audio manager

Game images warm in the background on lobby entry and map-theme changes, and
again on game entry (including direct links). `Game.Assets` gathers paths from
the rendering modules, prioritizing battlefield artwork before combat sprites
and theme-specific backdrops. No loading screen or readiness gate is involved.
Each app has one image/audio loader with four concurrent tasks, a 15-second
timeout per attempt, and up to three attempts with brief backoff. Failed images
warn in the console. Audio failures also enter shared diagnostics, visible in
the player and DevTools dev panels. Later requests can
retry exhausted failures. This reduces first-use pop-in without guaranteeing
that every asset is ready on a slow connection.

On larger layouts, the floating speaker toggles all audio, including during
native dialogs. `Shared` owns the typed mute state across routes in each
app. The `audioMuted` Boolean in `fightlines.localStorage` remembers the setting
across reloads and all three apps. Storage events synchronize open tabs.
Audio port messages use `{ "tag": "audio", "event": ... }`; the shared interop
passes `event` to the audio manager. `Audio.SetMute` uses `{ "muted": true }` or
`{ "muted": false }` as its event. Muting zeros the master gain, stops active voices, invalidates
pending playback, and discards new playback requests. Unmuting restores the previous
volume; current movement and ambience resume on the next playback snapshot.
The game menu's settings dialog edits the existing skip preferences and audio
levels. `audioVolumes` stores percentages for `master`, `combat`, `movement`,
`ambience`, and `interface`. All three apps restore and synchronize them across tabs.
Missing values preserve the existing mix (50% master, 100% per channel); malformed
mixes use that default and retain a diagnostic. `Audio.SetVolumes` updates master
and channel gain buses without restarting active voices or changing playback timing.

Updates can request audio with `E.audio Audio.affirm`, `Audio.cancel`, or
`Audio.confirm`; `Audio.none` produces no sound. The apps share a JavaScript
manager that loads and caches clips, unlocks
audio after player interaction, and stops playback when the page is hidden.
The three UI cues use physical switch recordings: a desk-lamp switch press for
affirm, its release for cancel, and the approved old-switch audition A for
confirm. They last 230ms, 230ms, and 300ms respectively; source credit and
extraction details are in `public/audio/README.md`.
`Audio.chatReceived` plays the approved 233.5ms recorded radio beep and crackle
on the interface channel. Live lobby/game polls emit it once for new messages
from another sender. `Audio.chatSent` plays a higher recorded beep with the same
cutoff crackle (220ms) immediately when a valid send or retry begins. Both use
the interface channel. Initial history, duplicate polls, send responses and
your own poll echoes remain silent.
`LobbyPage.receive` compares roster sizes for `Audio.lobbyPlayerJoined` (the
approved two-beep pager) and `Audio.lobbyPlayerLeft` (the scanner beep). Both
use the interface channel, including AI additions/removals. Initial loading,
unchanged rosters, side swaps, and started-game snapshots stay silent. Human
membership currently persists when a browser tab closes; audio follows roster
changes rather than browser connectivity.
Live-game messages select their UI cue in `GamePage.playAudio`, including nested
view and playback messages. Opening menus, selecting objects, adjusting discrete
camera controls, and choosing orders play `affirm`. Saving orders, confirming
cargo choices, submitting, resigning, and continuing dialogs play `confirm`.
Closing, backing out, and declining cargo choices play `cancel`.
Keyboard actions use the same cue categories. Hover, focus, continuous pointer
input, automatic playback controls, and other server responses remain silent.
Combat playback emits `Audio.tankFire` at tank muzzle flashes and bazooka
launches, and `Audio.fieldGunFire` at field-gun muzzle flashes. Cues follow
the same clock and stagger as the sprites in live games and logged replays.
Resuming playback preserves the shot sequence. The manager preloads and cycles
five procedural firing variants per cue, with up to eight overlapping combat
voices independent of UI feedback.
`Audio.combatImpact` uses five original procedural small-explosion variants at
projectile contact, including nonlethal hits, unconfirmed indirect landings,
building follow-ups and sabotage. It shares the combat voice limit and the same
clock-crossing behavior; supply exhaustion stays silent.
Infantry small-arms fire synchronizes the approved heavy 1.920-second recording
with the full firing animation, including its overlap with target impacts.
Each recorded firing formation has one voice and its own return-fire phase.
Snapshots carry the elapsed clip position and remaining firing time. Replay
pause, map peeks, mute, leaving combat and hidden tabs stop the voice. Resuming
seeks to the current animation position. Static trench artwork stays silent.
The source manifest and credits are in `public/audio/README.md` and
`public/audio/combat/infantry-fire-sources.json`.
During battlefield playback, each visibly moving infantry, field gun, truck or
tank plays its approved movement loop: 12.909-second marching for infantry and
field guns, six-second engines for vehicles. Each starts from an independent
random offset. Consecutive movement tiles, other units' intermediate arrivals,
and camera adjustments keep the same voice. Stopping fades it out over 20ms.
Casualty dialogs, replay pause, navigation, and hidden tabs silence movement.
Live games and logged replays share this behavior. Source and license status
are documented in `public/audio/README.md`.

Combat theaters also synchronize `Audio.syncAmbience` snapshots from their displayed
scenes. Five approved CC0 field recordings cover plains (Oklahoma prairie choice C),
forest, snow, desert and beach. Matching environments share one centered loop;
distinct environments blend quietly with gentle stereo positioning. Scene changes
crossfade over 350ms. Held cards and map peeks preserve loops; replay pause and
leaving the theater fade them out, while hidden pages stop immediately. Assets load
on demand. Run `python3 tools/build-combat-ambience.py` to rebuild from retained
local recordings with FFmpeg. Credits and processing are in `public/audio/README.md`
and `public/audio/ambience/sources.json`.

## Dev panel

Press backtick in the player app or DevTools to toggle the dev panel.
The left navigation selects the errors tab, which lists shared session errors
newest first. Choose **test error** to add an error to that same history.
Press Escape, press backtick again, or choose **done** to close the panel.
The panel preserves its selected tab and error history when it opens again.
Audio-manager failures enter this history through the shared JavaScript port.
Entries include the audio operation and error details (including
a stack trace when available), and retain the browser console warning. Each
operation is reported only once per audio-manager instance to avoid repeated
playback failures filling the history.

## Backdrop review

Open `/dev/backdrop-review` in a development build to compare combat backdrops
with infantry, tanks, trucks, or field guns using the gameplay renderer. Select
a backdrop and unit type in the single scene editor, adjust the placement sliders,
then choose **save calibration**. Check **face left** to preview the opposite facing;
unchecking restores right-facing units without changing the calibration.
The copy controls sit to the right of the scene, or below it on narrow screens.
For infantry, choose **entrenched infantry** under **infantry position** to preview
two team-colored trench segments. Each has its own **y position** and **size**
slider: smaller y values place that trench higher, and size sets its width from
10–45% of the panel while keeping its bottom anchored. Trench 1 sits behind
trench 2 in the direction the infantry face; mirroring preserves their identities.
All four settings save for each backdrop, alongside that backdrop’s
exposed-infantry calibration. The team selector under **more preview options**
chooses the same red or blue artwork used in live games and replays.
Each backdrop and unit type has its own calibration and retains its draft when
switching selections. Backdrop choices come from the server's combat backdrop asset
directory, including images without saved calibrations. Extra preview controls
include team, health, and a custom image path.

Saving requires a localhost server started with `--map-editor` (`make dev` or
`make editor`). It writes `public/backdrop-calibrations.json`, preserving other
backdrop/unit pairs. Run `make combat-theater-calibrations` to generate
`src/Game/CombatTheaterCalibrations.elm`, then rebuild the frontend to use the
saved settings in gameplay and replays. `make frontend` (including `make dev`,
`make run`, and `make build`) and `make check` generate the catalog automatically.
Generation validates paths, artwork existence, unit kinds, and numeric bounds;
invalid input fails without replacing the generated module. Commit both the JSON
and generated Elm file with the artwork. The reviewer loads saved JSON directly
and previews edits immediately; unsaved adjustments stay in that page. Backdrops
without saved settings retain their original gameplay placements. Use **copy calibrations** to select a saved source and a destination backdrop,
then choose a **unit type**. **copy and save [unit type] calibration** replaces
only that unit type at the destination. Copying stays disabled until a unit type
is selected, and the source must have saved settings for it. Check **all unit types**
to explicitly enable **copy and save all unit calibrations**; this replaces all
matching destination unit settings while preserving types absent from the source.
For example, reuse road settings for snowy road, then fine-tune if needed.

## Combat chart

Open `/dev/combat-chart` to compare every armed attacker against infantry, tanks,
field guns, and trucks. Readiness and facing appear side by side, with open-ground
and hills/forest columns. Change attack type, both units' health, attacker aim,
ready defender order, infantry entrenchment, and fortress protection. Indirect
fire shows only field guns and ready/unready columns, with no facing controls.
Select a value to inspect remaining HP and the exact damage factors. Values
come from Rust's ordinary combat calculator through the read-only `combatChart`
query; changing settings never changes a game. Comparisons assume a legal hit,
independently of firing coverage, supply affordability, and return fire.
