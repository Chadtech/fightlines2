# Architecture

FightLines uses Elm for browser interaction and presentation, and Rust for
authoritative state and simulation. Actix serves the apps and their Juniper
GraphQL API. Rust exports rule values for local previews and validates submitted
orders against the authoritative board. The prior prototype lives in `old/`.

| To change | Start here |
| --- | --- |
| Session identity, lobby setup, and matchmaking | [`store.rs`](src/store.rs), [`lobby.rs`](src/lobby.rs), [`match_making.rs`](src/match_making.rs) |
| Turn submission, inactivity, and results | [`game.rs`](src/game.rs), [`game_activity.rs`](src/game_activity.rs), [`turns.rs`](src/turns.rs) |
| Rules and resolution | [`unit_order.rs`](src/unit_order.rs), [`movement.rs`](src/movement.rs), [`movement_resolution.rs`](src/movement_resolution.rs), [`combat.rs`](src/combat.rs), [`supplies.rs`](src/supplies.rs) |
| AI planning and logistics | [Frontier-3 search](src/ai/search.rs), [spatial scoring](src/ai/spatial.rs), [position evaluation](src/ai/learned.rs), [tactics](src/ai/artillery_spotters.rs), [factories](src/ai/industry.rs), [logistics](src/ai/search/operations.rs) |
| Editable orders and live turn phases | [`GamePage`](src/Fightlines/Page/GamePage.elm), [`CurrentTurn`](src/Game/CurrentTurn.elm), [`TurnLifecycle`](src/Game/TurnLifecycle.elm), [`OrderPlanning`](src/Game/OrderPlanning.elm) |
| Fog, replay, and presentation | [`visibility.rs`](src/visibility.rs), [`game_archive.rs`](src/game_archive.rs), [`TurnPlayback`](src/Game/TurnPlayback.elm), [`PlaybackPresentation`](src/Game/PlaybackPresentation.elm), [`Replay`](src/Game/Replay.elm) |
| Runtime maps and authoring | [`map_id.rs`](src/map_id.rs), [`map_definition.rs`](src/map_definition.rs), [`map_editor.rs`](src/map_editor.rs), [`MapEditor`](src/DevTools/Page/MapEditor.elm) |
| Requests and access | [`graphql.rs`](src/graphql.rs), [`ApiRequest`](src/ApiRequest.elm), [`server_limits.rs`](src/server_limits.rs), [`admin.rs`](src/admin.rs) |
| Release routing and retirement | [`deployment.rs`](src/deployment.rs), [`deployment_routing.rs`](src/deployment_routing.rs), [supervisor](src/supervisor/), [deployment tools](tools/deployment/) |

See the [development guide](docs/DEVELOPMENT.md) for app entry points and commands,
the [player guide](docs/PLAYING.md) for gameplay, the [design system](DESIGN_SYSTEM.md)
for UI decisions, the [map guide](docs/MAPS.md) for map authoring, and the
[runbook](DEPLOYMENT.md) for hosting and storage.

## State and identity

- The registry resolves a public ID to an individually locked entry. Release the
  registry lock before taking an entry lock. Map reads, AI computation,
  resolution, and archive writes happen outside the registry lock. The entry
  lock protects membership checks and mutations for that lobby or game.
- Starting a game consumes its lobby and retains the ID and lock. The old invite
  URL resolves the started game for existing members. Roster order, map side,
  host permission, and the HTTP-only browser session credential are distinct.
  Authorization and fog follow the viewer's assigned side.
- The initial `lobby` and `matchMaking` queries can issue an HTTP-only visitor
  cookie. Both joins require an incoming credential so a retry can recover
  the same seat, queue visit, or match if the response is lost. Creating or
  joining confirms the same token in the player cookie, which always wins over
  a visitor cookie from a delayed anonymous response in another tab.
- Active state is in memory. The server owns expiration and inactivity.
  Polling leaves activity clocks alone. Matchmaking owns its queue separately,
  with visit tickets, presence leases, and a shared ready deadline. A committed
  match wins a cancellation race, and a failed game creation preserves the
  waiting player.
- The operator dashboard reads cached status projections from
  [`admin_server/dashboard.rs`](src/admin_server/dashboard.rs). A busy entry can
  still return its last completed status. Operator credentials are independent of
  player sessions.

## Turn resolution and persistence

- Keep accepted actions separate from movement attempts. Rust validates the
  complete plan before locking it. The waiting view displays the viewer's
  accepted plan from one snapshot. Collision retries can shorten attempted
  movement without rewriting accepted orders. The actual paths, resulting board,
  and projected playback describe what happened.
- Movement arrivals use an exact shared timeline. Successful factory deployments
  count as simultaneous arrivals for ambushes before the first movement step.
  A one-square attack move needs an explicit facing and no travel fuel.
  Its visibility check and combat resolve at the start of its movement
  phase, with deployments in place or after dismounting.
  Passengers aboard trucks have no targetable board position. Existing units
  retain their usual chance to leave an ambush area on their first step.
  Resolve occupancy and allied retreats before checking contacts at settled
  positions. Select attack and ambush targets before resolving damage.
  Ambushers targeting a mover attacking someone else fire first. Build
  direct exchanges from the surviving participants and their remaining HP.
  Transport follows initial movement. Dismounted infantry act in a
  second movement phase that preserves readiness, health, supplies, and spent
  ambush shots. Attack movers can answer later frontal collisions in either
  phase while they can afford another shot and upkeep. Indirect fire follows
  that phase. Replenishment precedes upkeep and exhaustion.
- [Factory orders](src/factory.rs) reserve crate placements, truck preloads
  and destination pickups against one balance per factory, including that
  turn's purchases. [Elm](src/Game/Factory.elm) projects the same stock and
  limits refunds to unassigned purchases. Resolution credits purchases before
  deployments. Only units occupy production slots. Offline verification keeps
  the old two-turn crate countdown for format 5 game logs.
- Each refinery owns its fuel in `Building.stock`. [Factory fuel](src/factory/fuel.rs)
  reserves destination drum pickups against opening stock, then allocates fuel
  in deployment order. Fill each vehicle's tank before its preloaded drums.
  Draw from intact friendly refineries within one square
  of the factory, including diagonals, in coordinate (x, y) order. Use that
  allocation for route validation and the Elm preview. Debit the reserved
  amounts only on successful deployment, before the opening frame and ambushes.
  Blocked exits leave their allocations in stock. Preloaded crates and passengers
  share factory reservations with other orders and count toward berth limits and
  movement costs from the exit. Only a successful deployment removes them from
  the factory. A deploying truck can unload its preloads after holding or
  moving. Submit exits with the deployment and infantry follow-ups as unit
  orders starting at their exits. Attach those follow-ups to the validated
  deployment so a contested spawn skips them too. Return the transport and
  follow-ups in the owner's accepted orders for the waiting view.
  A deploying truck can load at a supply or fuel depot under the same stock
  and berth rules as an existing truck. Only a friendly refinery pickup
  reserves a specific fuel amount. Reserve it at the end of the route
  or at the deployment square if the truck holds. Only successful
  deployments join ordinary transport orders. Load the reserved amount after
  combat only if the truck reaches the intact friendly refinery. Each surviving
  refinery produces fuel before automatic replenishment. Depots and freight
  refill first, then each refinery serves nearby friendly vehicles by final position.
  Keep refinery stock private to its owner during play, independently of
  which players can see the building's condition.
- If an accepted deployment or factory pickup loses a reserved unit, skip
  the affected action and keep resolving the turn.
  Return typed issues alongside the successful transition. Only live games
  publish these issues to the server log and private Admin reports, after
  committing the turn and releasing the game lock. Simulations and archive
  verification must not publish reports.
- Game creation and submissions prepare their changes before publishing a
  private archive record. Publish the record before committing live state.
  Failed writes preserve the prior state. Retrying a locked submission
  preserves the accepted orders. Resignation and inactivity record terminal
  outcomes without resolving pending orders.
- Lobby and matchmaking games use the same AI controller. Frontier-3 scores
  legal plans using its pre-turn view, previous sightings, its own inventory
  and assumed enemy resources. Keep hidden units and submitted human orders
  out of the search. Only the selected plan updates AI memory. Commit that
  memory together with the resolved turn after successful archive publication.
  A server-wide permit covers AI planning through publication.
- [`game_log.rs`](src/game_log.rs) owns versioned archives. Preserve readers for
  earlier records when extending the format. Browser replay shows captured
  boards and frames. Replay inspection reconstructs orders for successful
  factory deployments from the submitted intent and recorded opening frame.
  Offline verification reruns captured orders through the current engine, which
  may differ from the original.

## Observability and fog of war

- `visibility.rs` and `game::observed_board` project player snapshots, summary
  events, reports, and each playback frame. Concealed enemy units, private
  resources, and hidden route segments stay out of the player response.
  Planning validates visible occupancy and resolves concealed blockers against
  the full board. A rejection must never identify a hidden blocker.
- Keep tile sight, unit concealment, remembered freight, and position
  reveals distinct. A known tile can contain a concealed unit.
  Remembered objects support inspection without granting current targeting or
  pickup information.
- Position reveals expire when a unit leaves the revealed tile or at the end
  of the following turn. Apply that rule before checking ambushes at movement
  arrivals and use the same visibility for playback.
- Encounter portraits can show information omitted from the map. Camera
  framing, routes, map effects, audio, and loss notices must use only their
  permitted projected inputs. Damaging an enemy unit or building with indirect
  fire or successfully sabotaging an enemy building reveals the attacker just
  like direct fire. Owners see impacts on their buildings in fog without gaining
  sight of the tile or its occupants from the impact alone.
- Preserve the projected final-turn frames before revealing the complete
  battlefield. In archive replay, the viewer can opt out of fog. Live clients
  cannot request the authoritative board of an active game.

## Frontend

FightLines, Admin, and DevTools have separate entry points and typed routes.
Each app owns page dispatch and initial loading and failure states. Pages own
coordinated interaction state, use [`Shared`](src/Shared.elm) for common browser
state, and return [`Effect`](src/Effect.elm) values for the app to interpret.
Keep views pure and correlate asynchronous responses with their originating
page, request, and turn as applicable.

The live game owns planning, submission, polling, and turn introductions.
Admin and DevTools share a replay page with its own playback controls and
no live order state. Both live play and replay compose the same battlefield,
navigation, inspection, theater, and playback modules. Advance presentation
from recorded frames. Keep camera, input, dialogs, and audio on the same
playback state so pause, continuation, and navigation cannot replay stale cues.

### Movement planning

- `OrderPlanning` owns draft selection and the active planning workflow.
  `CurrentTurn` and `TurnLifecycle` gate those transitions to editable planning.
  Keep pending orders local until submission. A failed submission restores
  editable drafts unless a newer authoritative snapshot has advanced the turn.
- Reuse server movement rules for previews. Movement uses integer half-points
  (two per displayed point). Fuel and provisions are independent budgets.
  Draft reservations and transport dependencies belong to the planning model.
- [`PlannedTransport`](src/Game/PlannedTransport.elm) derives occupancy and
  projects dismount positions for planning. [`UnloadPlanning`](src/Game/UnloadPlanning.elm)
  owns cargo and exit choices. [`OrderDependencies`](src/Game/OrderDependencies.elm)
  removes routes and passenger orders that depend on a revoked order.
  Physical positions and resources remain server-owned.
- Record invariant failures at the existing failing branch via
  [`InvariantCheck`](src/InvariantCheck.elm). Preserve the transition's safe
  fallback. Checked planning failures enter browser diagnostics and travel in
  bounded batches to [`planning_error.rs`](src/planning_error.rs).

### Touch navigation and narrow layouts

[`ScreenSize`](src/ScreenSize.elm) and the platform signal determine phone
layout. Pages that need viewport state update and measure it. Keep the layout
classifiers for state and styles aligned. The phone selection rail overlays the
map, and desktop/replay workspace camera insets account for actual panel overlap.
Preserve selection and drafts on rotation, and keep interactive controls outside
the map gesture surface. Render the SVG at the displayed zoom size so WebKit can
paint at the displayed resolution. Start with [`BattlefieldNavigation`](src/Game/BattlefieldNavigation.elm),
[`Camera`](src/Game/Camera.elm), and [`BattlefieldWorkspace`](src/Game/View/BattlefieldWorkspace.elm).

## GraphQL and generated client

Rust resolvers and domain objects own the contract. Run `make generate-api`
after changes to the contract. `schema.json` and `src/Api/` are outputs.
Pages own their selections and use `ApiRequest` and `Effect.request`.
JavaScript interop runs through the shared bootstrap and typed ports.

GraphQL execution and serialization run on Actix's blocking pool. Document
limits apply before execution. Request and AI permits remain held until their
work finishes even if the browser disconnects. Read permissions are enforced at
the resolver, including for direct requests. Editor writes require local editor
access. The development archive flag and authenticated Admin access are
independent, and production rejects development flags. See the
[runbook](DEPLOYMENT.md#http-requests-and-limits) for limits and access details.

## Maps, assets, and tools

- Runtime map JSON owns authored terrain, buildings, and starting forces.
  Release status gates the public catalog, and matchmaking also requires its
  own map opt-in. Live games and archives retain their original layouts.
  Editor saves use a snapshot of the
  submitted draft and its thumbnail, so later edits stay independent. Publish
  the thumbnail before replacing the map definition.
- Keep local asset URLs document-relative so the page can use its release's
  scripts, images, and sounds. Asset warming is background work and never
  blocks navigation or turns. Keep source and license details with the
  [artwork](public/assets/README.md) and [audio](public/audio/README.md).
- The backdrop editor saves calibration JSON. Live play and replay use the
  generated Elm catalog. The combat chart calls the same Rust damage
  calculator as game resolution. See the [development guide](docs/DEVELOPMENT.md#backdrop-review)
  for the calibration and chart workflows.

## Chat and operational data

- [`chat.rs`](src/chat.rs) keeps the transcript and retry receipts under the
  session entry's lock. Lobby-to-game transfer preserves order and receipts.
  Record messages before acknowledgment. A durable chat write uses its own
  budget, separate from turn publication. Chat access does not confer game
  membership. In Elm, poll responses advance the transcript cursor so a send
  response cannot skip earlier messages.
- Matchmaking chat and text alerts share private, bounded storage across
  releases. Chat moderation uses a one-way browser session key. A new queue
  arrival schedules eligible alerts while holding the queue lock. The delivery
  worker records its claim before calling the provider outside those locks.
  On managed deployments, the worker checks the registry's current release
  under the supervisor lock and keeps that lock shared through submission.
- Keep diagnostics, player analytics, feedback, and game records in their
  private stores. Analytics groups events by a random document ID, separate
  from the credential cookie. Reporting failures do not change gameplay.
  Keep credentials and raw GraphQL payloads out of operational logs.
  Operator reads can span retained releases while each release owns its writes.
  See [diagnostics and data storage](DEPLOYMENT.md#server-diagnostics).

## Deployment draining

The supervisor owns release activation, routing, and retirement. Game processes
own admission and status. New lobby and queue admission share a gate with the
status snapshot used for retirement. Draining stops new sessions and allows the
existing lobbies and games to finish.

Stable public session URLs resolve through a persisted owner record. Documents
use a release-specific base for scripts, assets, and GraphQL. Preserve owner
records after retirement and reserve old ports until routing no longer points
at them. A failed cutover after routing may have changed must preserve the
candidate, since it may already own sessions. A fresh empty status can retire a
release early. A fixed deadline provides the final cutoff. See the
[release workflow and rehearsal](DEPLOYMENT.md#deploying-updates-with-draining).
