# Playing FightLines

Detailed controls, game rules, and playback behavior. For setup, see
[run locally](../README.md#run-locally); for maps, see the [map guide](MAPS.md).
Rust owns the authoritative rules; this guide explains the intended behavior.

- [Starting a game](#starting-a-game)
- [Turn playback and game flow](#turn-playback-and-game-flow) · [chat](#chat)
- [Battlefield and movement](#battlefield-and-movement)
- [Digging in](#digging-in) · [fuel](#fuel) · [transport](#transport-and-unloading)
- [Sight and fog of war](#sight-and-fog-of-war)
- [Supplies and replenishment](#supplies-and-replenishment)
- [Orders and turn submission](#orders-and-turn-submission)
- [Ambush combat](#ambush-combat) · [attack move](#attack-move)
- [Fuel depots and drums](#fuel-depots-and-drums) · [refineries](#refineries) · [stand ground](#stand-ground)
- [Mountains](#mountains) · [indirect fire and buildings](#indirect-fire-and-buildings)

## Turn playback and game flow

Start an invite game, queue for a human opponent, or play against the AI.
Both sides plan and submit orders before the turn resolves. The camera
holds its view while visible action fits. When it needs to pan or zoom, unit
movement continues and the camera keeps the visible action in frame. If an
action starts outside the view, the camera brings it on screen immediately
and eases into its framing from there. Your saved view returns when playback
finishes.

When opposing units visibly collide during movement, the battlefield holds for
350ms. A painted burst flashes between them as a short thud plays at the
movement volume. If combat follows, the hold comes before the combat theater.

Fuel, finite supply stocks, replenishment, and directional ambush combat are
authoritative. Active games remain in memory, while private game archives on disk
retain starting boards, accepted orders, and turn results for debugging. See
[game archives](../DEPLOYMENT.md#game-archives) for storage and replay commands.
The create-lobby and join forms prefill the player name saved in this browser.
Each planning turn opens with a gold turn-introduction card, a pop-in animation,
and drifting shine. From turn two, it also reports your previous turn’s unit losses,
confirmed enemy losses, known HP damage inflicted, and total supplies consumed.
Spending includes movement, combat readiness, firing, and upkeep; replenishment
and stock discarded with destroyed units are not spending. Choose **begin turn** or press Escape to continue. Checking
**skip this dialog** dismisses it and remembers the preference in this browser.
When the previous turn has an animation, **replay turn** on this card rewatches it
and returns to the card. Replay is available only here, before beginning the turn.
Choose **surrender** in the desktop bottom controls or under **menu** on a phone
to concede, including after submitting orders. Confirm with **surrender**,
or choose **keep fighting** to cancel. If you concede, your
opponent wins and both players see the game-over card.
Choose **home** in the menu to return to the home screen. If the game is
still ongoing, confirm with **surrender and go home**. Finished games return
home without a surrender prompt. After a game ends, you can keep inspecting
the final battlefield in the open tab, even after the server removes the
session.

In production, games against human or AI opponents end if a human player stops
interacting for two minutes and then lets a 60-second warning expire. Only the
inactive player sees the warning. Choose **i’m still here**, press Escape, or
interact to reset it.
Automatic polling and passive mouse movement do not count. Refreshing preserves
the server's timer. Submitting protects you while waiting for your opponent. The
opponent receives a normal victory marked as a win due to inactivity. If both
human players have exactly the same expired deadline, the result is a draw.
Automatic playback receives up to five minutes of activity allowance per turn,
and the first-game briefing up to two minutes. Refreshing does not restart these
allowances. The inactivity timer is disabled in development mode, the default
for local runs.

Opponent updates use half-second status polling plus network time.
The combat theater also remembers its **automatically close** checkbox. When
enabled, each encounter continues half a second after its animation finishes.
Attacking tanks use red and blue versions of the approved drawn firing sequence.
The flash precedes recoil by 30ms; the tank recovers directly to its original
level stance as smoke clears, completing in 620ms. Tanks fire 90ms apart; recorded return fire starts
45ms after the first formation. Field guns use red and blue versions of the
approved eight drawings: the chief signals, the crew braces, the barrel and breech
recoil through the muzzle blast, and everyone recovers. Their flash follows 320ms of preparation;
each crew recovers in 840ms, with the same 90ms formation stagger. Both sides use
their matching team artwork, mirrored toward the opponent. This also plays for
observable indirect-fire guns. Hits and casualties wait until the last firing figure
recovers, followed by a short travel beat. Units that only receive fire stay
still. Live games and logged replays share this sequence.
A `flank bonus` chip in a formation's outer top corner means its shot benefits
from hitting a battle-ready defender outside its front arc. An `ambush` chip
marks either the ×1.125 bonus for ambushing an attack mover or the ×5 bonus for
infantry ambushing a ready tank from the side or rear. A shot can earn both a
flank chip and an ambush chip.
Indirect fire ignores both units' facing.
Unready defenders take ×2 damage from every direction, with no additional flank
bonus. Field guns and trucks always count as exposed defenders. Return fire can
earn its own chip. Older recordings without this shot metadata omit the indicator.
Infantry sabotage shows a demolition charge beside the building. Tank sabotage
shows the tanks firing on the left and the building exploding on the right.
Both leave wreckage. Supply-exhaustion
losses open a separate theater where skulls and crossbones pulse slowly three times
over the formation before its figures vanish together, followed by the usual loss
acknowledgment. Both scenes share the continue, see-map, and automatic-close controls.

## Starting a game

Open the game and choose **match making** to find a human opponent.
Enter your user name and choose **find a game**. The waiting page shows an
activity bar, your elapsed wait, and **leave queue**. If a matchmaking game
has started since the server started, it shows how long ago. Matchmaking chat
shows recent messages from earlier visitors and lets you post while you wait.

After 30 seconds, **play vs. ai** and **text me** appear together. The AI
option continues to **get ready** against Frontier-3. The **text me**
dialog lets you enter a cell phone number with its country code and choose
**send verification code** when SMS delivery is available. Enter the six-digit code
from the verification text within 10 minutes, then choose **confirm and set
alert**. After confirming, you can close the tab and receive one additional
text if someone else joins within 24 hours. Use **cancel verification** or
**manage text alert** to cancel.

When another player joins, a **get ready** step shows your opponent and the
randomly selected map, with a shared 16-second countdown. Both enter the game
automatically when it ends, with random sides. Refreshing recovers your queue
visit, resumes the remaining countdown, or opens your active matched game.
Closing the page stops heartbeats and removes you from the queue after 30 seconds.
Choose **leave queue** to exit immediately. If a game has already
been created, the page shows the ready step or opens that game when ready.
Matchmaking state resets on server restart, along with the live games. Recent
chat and pending text alerts are stored separately.

Choose **create a lobby** for an invite game or an AI opponent.
On `/new`, enter your user name and a lobby name, and choose **Create lobby**.
The lobby has setup controls in the left card and two numbered player slots in
the right card; the cards stack on narrow screens. Each player can choose
**your side**: **player 1 (red)** or **player 2 (blue)**. Choosing the other side
swaps assignments with the opponent, including an AI. Hosting permissions stay
with the host, and sides lock when the game starts.

For a solo game, select **ai** in the other side’s dropdown, then choose
**start game**. Frontier-3 controls that side and responds automatically
when you submit each turn. It plans from its own view of the battlefield.
It can remember previous sightings and aim artillery at unseen ground.
Your submitted orders, supplies and fuel stay private.

Frontier-3 weighs attacks and withdrawals against options such as moving
field guns by truck and dropping supplies for nearby troops. On maps with
factories it can spend its cash, deploy reinforcements and load trucks.

Switching back to **human** reopens the second slot before starting; a joined
human cannot be replaced through the controller selector. Before starting, the host
can choose **kick** beside a joined guest to remove them and reopen the slot.
The guest returns to the join page on their next update. Kicking does not ban
that browser; they can join again through the invite link while a slot is open.

For a human opponent, share the invite link with another player, who enters a name and chooses
**Join lobby**. The host chooses **choose map** to open a separate library screen.
Each map has a thumbnail; selecting one shows a larger preview, dimensions,
and description. Choose **use this map** to save the selection and return to the
lobby, where the other player sees the updated map. **back to lobby** and browser
back discard the preview. The host then chooses **Start game**.
Before starting, the host can choose **close lobby** in the bottom action bar.
Confirming closes it for everyone, disables the invite link, and returns the host
home. **cancel** or Escape keeps the lobby open. Guests can use **home** to leave
the page without closing the lobby.

Unstarted lobbies are automatically removed after 30 minutes without a successful
join, setup change, or chat message. Automatic polling does not renew the timer.

Joined browsers navigate to the game page within about two seconds. The initial
scenario requires exactly two players; a third player cannot join.

Use separate browsers or browser profiles to test multiple players. Tabs in
one browser share an identity cookie, which lasts 30 days and allows reconnecting
without duplicate roster entries. Clearing it loses host access. Player names
must be unique within a lobby and are trimmed and limited to 40 characters.

Lobby names are also trimmed and limited to 40 characters, and appear in the
join and lobby headers.

## Chat

Press C while the battlefield is active or choose **chat** in the top header.
Both are unavailable during turn playback. If playback starts while chat is open,
the dialog closes and keeps your draft for later.
In the lobby, C focuses the chat field. Game chat opens a centered dialog
and focuses its message field. Enter or
**send** sends the message and immediately closes the dialog; Escape or the close
button cancels. Failed sends retain the draft and show a floating HTTP error
notification with retry and dismiss actions. Reopening chat restores a failed
draft for editing. Gameplay shortcuts are suspended while chat is open; form controls and
other dialogs keep their normal keyboard behavior. C does not interrupt typing in
text fields or native select controls. Cmd+Enter (Ctrl+Enter on
other platforms) remains the submit-turn shortcut outside dialogs.

Incoming messages appear briefly over the battlefield, with names colored by
player side. New messages from another sender play a short radio beep and crackle
in both the lobby and game, following mute and interface volume settings.
**message history** expands the complete conversation, including
lobby messages, grouped by turn with the newest messages at the bottom. History is
scrollable and is not limited to the last turn. Closing chat leaves no persistent
chat panel in the game. In the lobby, a dedicated chat panel below the players
keeps a fixed-height, scrollable inset green message list and its input visible.
History opens at the newest messages and follows new arrivals while you are at
the bottom; scroll up to read older messages without being moved. Sending clears the input; lobby
messages stay in that panel rather than overlaying the page. Messages are limited
to 500 characters on one line, with up to 1,000 messages per conversation. Rapid
sends can temporarily hit a rate limit; the error gives a retry delay. If the
server's chat storage budget fills, existing history stays available and new
messages are rejected without interrupting the game.

Entering a running game shows its latest in-game messages after the turn intro,
including messages sent before your browser reached the game page.

Before a server update closes an old session, `server` sends chat reminders with
ten minutes, five minutes, one minute, and thirty seconds remaining. They appear
and sound like incoming chat and remain in message history. They do not count
toward the 1,000 player-message limit. The production drain limit defaults to six
hours after the update; the local interactive rehearsal uses ten minutes.

Anyone who knows the lobby/game ID can use its chat API; visitors are labeled
`visitor` and receive no battlefield or player-action permissions. Accepted
messages are recorded before the server acknowledges them. Recorded-game
replays expose the conversation through **message history**, separately from
the simulation and orders.

## Battlefield and movement

Click a unit or depot to inspect it; units
and depots can also be selected with Tab and Enter/Space. Drag the battlefield
with the primary mouse button to pan; scroll to zoom around the cursor. The right-side
panel has selection details and unit actions; the bottom-left control panel has
pan arrows, zoom and reset controls. Games open at 100%, centered on the whole-map overview.
Reset restores this centered overview. You can zoom out to 35%. At maximum
zoom, tiles reach the size they have on Supply Point at 300% on desktop or
600% on mobile, with at least the overview available on every map.
Arrow keys or WASD pan the map while the order popup is closed and no move or
ambush direction is being chosen.
Plus/minus zoom without requiring battlefield focus; Home resets the view while the battlefield is focused.
On a phone, drag with one finger to pan or use two fingers to pan and zoom.
After choosing **move** or **attack move**, drag one finger along the route and
lift it on a reachable destination, or tap a highlighted destination directly.
Hold your drag near the edge of the visible map to pan and reveal more tiles
at the same zoom.
For **attack move**, tap a highlighted starting square to stay in place or
choose a route, then tap a direction to set the final facing.
In the phone layout, portrait shows a rotate prompt. In landscape, the
selected unit opens a scrollable rail on the right over the full-width map.
Friendly units available for planning have **orders** and **details** tabs.
Tap **close** at the bottom of the rail to deselect and keep saved orders.
Mobile dialogs fill the viewport.

The panel remains fixed while the board moves. Terrain uses detailed 80s anime
illustrations, with a grass tile in every square, defined hill ridges and tree
silhouettes, and a subtle grid.
Units use detailed illustrated anime sprites with red and blue team colors,
packed into 256px square cells and smoothly scaled to the board.
Field guns use separate realistically proportioned, elongated portraits in the
right panel and combat theater, with matching red/blue colors and sprite facing.
Infantry, tanks, and field guns use an illustrated red arrow for ambush and
stand-ground facing during planning and playback. Saved attack moves show the
selected facing at the route endpoint.
The arrow's ivory impact tip protrudes slightly beyond the tile edge.
Movement turns units along each successfully traveled segment. Interrupted units
face their last traveled segment; units stopped before moving retain their facing.
Side-profile sprites flip for east/west facing and keep their last horizontal
orientation through north/south movement and ambush, including after refresh.
Markers overlay the artwork, brighten on selection, and pulse in unison over two seconds,
fading completely out briefly before returning. Reduced-motion preferences keep them steady.
The infantry, tanks, and trucks use four-frame rigid-part idle loops in light sky blue
and warm orange-red, with staggered phases and fixed part shapes. Field guns use four independently drawn howitzer elevation frames, with the
operator bending naturally at the rear controls and the carriage staying planted. Supply depots are separate concrete buildings with rounded roofs,
neutral material colors and no team-colored outlines.
Click the selected unit again to deselect it while keeping its saved move.
Press Escape to clear the current selection and path preview while keeping saved moves.
When choosing an ordinary order on desktop, the close button, **cancel (esc)**,
or Escape dismisses the order menu and keeps the unit's details visible. Press
Escape again to clear the selection.
Press `.` to select the next of your on-board units without orders, cycling through
them and opening its orders. Saved orders remain intact; the shortcut is inactive
while a dialog is open or orders are locked.
While a unit's order menu is open, press `m` for move, `h` for hold position,
`a` for attack move, `b` for ambush, `g` for stand ground, `i` for indirect fire,
`d` for dig in, or `x` for sabotage. Each order shows its key beside its name.
Keys immediately choose enabled orders; unavailable orders are ignored.
Use Up/Down arrows or W/S to navigate the menu.
Select one of your units, choose **move** to highlight reachable
squares. Click a highlighted square to save a move. Hover or drag across
squares to preview your route, and release on a reachable square to finish a
drag. Retrace the line to shorten it. Skipped squares connect from the current
path tip within the remaining budget. If the traced route exceeds the budget, an affordable
route from the unit is chosen when one exists. Saving stops hover previews and hides reachable-square highlights.
Select the unit and choose the full-width **revoke order** button beneath its
portrait to remove the saved plan and
keep the unit selected with its order popup closed. Click the unit again to
reopen orders, then choose **move** to trace a new route. Arrow keys or WASD extend
or retrace the previewed route; Enter saves it without panning the map. Reachable
squares support Tab and Enter/Space. C opens chat and preserves the route preview.
Press Escape to leave route selection. Clicking the selected unit cancels
**move** or chooses the starting square for **attack move** if available. Paths remain visible when
switching units. Unsubmitted plans are local drafts and disappear on refresh.
Routes can pass through allied units and can pass through or end on an enemy's
starting square. Your unit can enter if the enemy vacates the square in time.
If the enemy is still there when your unit tries to enter, both units stop.
Allied squares can be destinations when the occupant has a saved move away
or when loading a compatible truck. Plan the allied departure first. Revoking
that departure also revokes moves and factory deployments that depend on its
freed square. A saved move reserves its destination. Eligible passengers may
share a truck’s planned destination while it has cargo room. Changing or
clearing the move frees the square. Routes can pass through reserved
destinations. Depots are passable.
The selection panel shows the selected unit's illustration, name, and player,
with expandable unit and gauge explanations. Every unit starts with 16/16 hit points, supplied by the server. Combat damage uses weapon matchup, health, readiness, facing, cover, and ambush advantage; see [combat_factors.md](../combat_factors.md). Healing is not implemented yet.

## Digging in

Infantry can choose **dig in** to spend their whole turn and 4 supplies plus
normal upkeep. They cannot move or fire while digging and gain entrenchment only
after all combat resolves. Entrenchment persists through holding, ambush, stand
ground, and facing changes; infantry and field guns do very little damage to
them, while tank hits deal 75% of their otherwise capped damage (at most 12 HP
before fortress protection). Entrenchment grants no
automatic firing: choose ambush on later turns to intercept enemies. Infantry
lose their entrenchment when they try to move or board a truck. They leave
no trench behind. Infantry cannot dig on roads, supply or fuel depots,
fortresses, or building wreckage, or on their unloading turn. Adjacent tiles
remain eligible.

## Fuel

Map trucks start with 256/256 fuel and tanks with 512/512. New vehicles
draw fuel from friendly [refineries](#refineries) next to their factory
as they deploy. From any exit, **move** is available immediately if the
vehicle can reach a legal destination with its remaining fuel.
A tank with enough supplies can still **attack move** in place, even at
zero fuel. Choose a direction to fire from the deployment square.

Tanks spend 21 fuel per off-road tile and 15 per road tile. A full tank can
travel 24 tiles off road or 34 tiles on roads before refueling.
Trucks spend 8 fuel plus 2 per occupied
cargo slot (passenger, supply crate, or fuel drum) on non-road tiles, or 4 plus 1
per occupied slot on roads. Each occupied slot adds 25% to empty-truck consumption,
so a full truck uses 50% more fuel. Cargo is counted at departure. Fuel is separate from
terrain movement points. Interrupted routes pay only for successfully traveled tiles; holds consume none.
Neutral fuel depots refill living tanks and trucks at turn end from finite stocks. Movement previews and submitted paths must fit both remaining
fuel and the per-turn movement budget.

## Transport and unloading

Trucks have two cargo berths shared by allied infantry, field guns, supply crates, and fuel drums; tanks cannot board.
To pick up a unit on the map, move a truck onto a waiting unit, move a unit onto
a waiting truck, or plan either unit’s move first and send the other to its destination.
Compatible occupied squares appear alongside ordinary movement choices. The route preview and saved order warn when the move will pick up or board a unit.
Loading happens only at the destination, after paying the moving unit's
usual movement costs. A waiting receiving unit gets a hold order automatically;
an already moving unit keeps its saved route. Multiple units may converge on the same
truck destination when its two berths can fit all incoming passengers, existing
cargo, and planned pickups. Unloading that turn does not free boarding space.
Moving a passenger onto a truck skips the cargo picker and keeps the truck’s
planned pickups and unloads. To carry a crate and a passenger, order the truck to move
or hold and select the crate first. Then move the passenger to the truck’s
destination. If you ordered the passenger first, revoke the truck’s automatic
hold to start over.
Boarding requires both units to reach the destination alive; interrupted routes
use ordinary occupancy rules so failed rendezvous leave units on separate squares.
Revoking a passenger’s boarding move keeps the truck’s route and any other
passenger’s orders, even when the last rider cancels. Revoking the truck’s
order clears dependent boarding moves. Both rules apply to factory deployments.
If the truck is coming to a passenger’s current square, revoke the passenger’s
automatic hold and move it away to skip the pickup. Without a new order it
holds by default and can still board.
Passengers disappear from the board and travel with the truck. They still pay
turn upkeep but spend no walking supplies while riding, grant no sight, and need
no separate hold order. Select a truck to see its cargo count and select a
passenger from its inset cargo list for inspection. Choose **hold position** on a
loaded truck to unload beside its current square, even when it has no fuel.
After choosing the truck's move destination, an **unload** checklist offers its
passengers, carried supply crates or fuel drums, and **proceed without unloading**.
Canceling the checklist or leaving unload-square selection cancels the whole truck
move and any chosen exits. Proceeding without unloading keeps the move. Select cargo
that can all be placed, then choose adjacent squares around the truck's planned
destination. Passengers require free squares. Passenger unloads and factory
deployments reserve their squares for whichever order is saved first. Crates
may share with allied units. The truck moves first. Unloading uses the
passenger's normal terrain and supply costs. Both passengers may unload
onto different squares in the same turn. Blocked truck moves or occupied exits
leave the affected passengers aboard. An exit occupied by a concealed enemy can
be submitted; if the enemy remains there at resolution, the passenger stays aboard
and spends no unloading supplies. Revoking the truck's order also removes
its unload choices.
After choosing cargo exits and finishing any freight-loading choice, **order unloaded
infantry** shows who can move or attack after unloading. Select a portrait to open the infantry's
orders at its unload square. Plan a move, attack move, stand ground,
or hold. Saving an order advances directly to the next infantry on the map.
Once you order an infantry unit to leave its unload square, another unloaded
infantry unit can use **move** or **attack move** to finish there. Revoking
the first move also revokes the move that depends on it.
In the dialog, **hold remaining infantry** saves a hold at each unordered
infantry's exit and keeps the truck plan.
They receive a fresh movement allowance after dismounting, but pay both unloading
and action supply costs, with upkeep charged once. Orders resolve after transport
and before indirect fire. A blocked exit or stopped truck prevents the follow-up
action. An ambush hit on the unload square stops the passenger there before
its move or attack move begins. Field guns still only dismount.
Choose **cancel truck order** in the dialog, use the order controls to cancel,
or press Escape during this sequence to clear the truck move, all unload
choices, and any infantry orders already entered.
After the last unloading infantry receives an order, the sequence is complete;
Escape then clears selection and keeps the saved plan. Revoking the truck order
also revokes its infantry orders.
Enemy resources and passengers are concealed outside combat. Direct-fire
encounters involving your units appear even when the enemy is concealed and reveal
both participants’ before/after health; supplies and fuel stay hidden. Crate cargo is separate from the truck's own provisions.
Living units with visible resources show a broken red heart on light gray below
75% health. At 25% or below, supplies show a dark `ø` on amber with a black border,
and fuel shows a red `E` on black. Warnings start in the upper-left corner
and run across the top. A third warning wraps below the first to leave room
for a factory's deployment indicator. Warnings blink together every two seconds,
remain bright after orders are saved, and leave the lower corners for cargo.
Reduced-motion preferences keep them steady.
Concealed resources never produce warning badges.
Trucks carrying passengers show a gold blinking silhouette badge in the tile's
lower-right corner. Supply crates use a turquoise box and fuel drums use a
red drum in the lower-left corner. On a refinery with a visible fuel count,
cargo badges stack on the right. Each badge adds `2` when two of its cargo
type are aboard. Mixed cargo shows both badges. Cargo stays visible between
blinks and remains steady with reduced motion enabled. Empty trucks have
no cargo badge.

## Sight and fog of war

Your units and surviving cities, factories, and refineries share sight.
Each factory and refinery sees only its own square, even on hills or mountains.
Destroyed buildings grant no sight.

Infantry and field guns see 3 tiles. Cities, trucks, and tanks see 1 tile.
Sight uses a circular radius measured between tile centers.
A hill grants units and cities +1 sight and lets them see over
intervening hills and forests. Mountains still block sight from hills. For
observers on ground terrain, intervening hills, mountains, and forests block
sight beyond them when the sight line crosses their tile. Merely touching a
corner does not block sight, so open diagonal tiles remain visible; the blocking
hill itself remains visible. Forests
normally conceal enemy units inside, even adjacent to an observer or an allied unit
in the same forest. Your own units and their occupied tiles are always visible. Unseen tiles are darker and desaturated, preserving terrain detail;
the terrain and fixed depot locations remain known. Hidden enemies and their
paths are withheld from game responses.
Direct fire immediately reveals the shooter, even in forests or beyond normal
sight. Damaging an enemy unit or building with indirect fire reveals the
field gun. Sabotaging an enemy building reveals the infantry at that building.
An enemy that blocks your unit's entry into a forest tile is also revealed
at that tile. Each reveal lasts through the following turn or until the
revealed unit leaves the tile, whichever comes first. A revealed unit can
regain concealment by moving directly into another forest tile. Each qualifying
attack or contact starts a new reveal. Enemy resources stay concealed.
After the game ends, the fog lifts across the whole battlefield, revealing all
remaining units, resources, depot stocks, and freight. The final turn plays with
normal visibility before the reveal; refreshing a finished game keeps the board revealed.
Both players share a movement timeline, with units advancing together at their
scheduled arrivals. Sight refreshes at each arrival boundary. Enemies appear when they enter
sight. When a visible enemy moves into fog, it moves toward the edge of its last
visible square and fades out; its hidden destination and remaining route stay concealed.
Hidden positions and route segments are withheld from responses.

## Supplies and replenishment

Infantry start with 192/192 supplies, field guns with 512/512, tanks with
128/128, and trucks with 96/96. Every unit spends 4 supplies per resolved turn,
even when holding or stopped by an encounter.

Infantry spend 13 supplies per plain, road, or beach tile and 17 per hill,
forest, or mountain tile. Field guns spend 24 supplies per tile. Movement
reserves the turn's upkeep, so infantry need at least 17 supplies to enter a
plain, road, or beach and 21 to enter hills, forest, or mountains. Field guns
need at least 28. Tanks and trucks use fuel and spend no supplies on movement.
Units below these thresholds can still hold.

For example, marching two plain tiles per turn costs 30 supplies including
upkeep. After five such turns without combat or resupply, infantry have 42
of their original 192 supplies left. Riding in a truck costs only upkeep.

Units become exhausted when supplies reach zero after turn upkeep. They remain
alive at their current health but cannot fight, and have two full turns to receive
supplies. For example, a unit exhausted at the end of turn 5 dies at the end of
turn 7 if still unsupplied. Replenishment is checked before upkeep and countdown
expiry; supplies must remain after upkeep to clear exhaustion. A delivery spent
entirely on upkeep does not reset the countdown. A later exhaustion starts a fresh
two-turn countdown. Exhausted units still occupy their square, provide sight, and
count toward victory; ordinary movement, transport, and action costs still apply.
A dead truck also loses its passengers, but an exhausted truck keeps them until
it actually dies. Exhaustion deaths use the existing skull-and-crossbones theater.

The low-supplies badge remains at 25% or less. At zero supplies it changes to a
burgundy badge with an ivory skull; selecting the unit shows how many turns remain
to resupply. Enemy resource warnings and countdowns remain concealed.

**Resting in a friendly city** costs 3 supplies per turn. A surviving city
provides 1 supply before the usual 4 upkeep to each friendly unit ending the
turn on its square, including truck passengers. A unit holding there with
20 supplies ends the turn with 17. The city alone cannot clear exhaustion.
Its supply goes toward upkeep even when the unit starts full. Units receive
it before drawing from depots or crates. Movement and combat still cost the
same, and orders still require the usual upkeep reserve.

Supply depots start with 768 supplies, enough to fill three 256-supply crates.
After movement, transport, and combat, depots and crates automatically replenish
living units on their square or one cardinally adjacent square. Depots and
ground crates supply either side. Carried crates supply the
truck, its passengers, and adjacent units on the truck's side. Sources deliver
until eligible units reach their provision capacity or stock runs out.
Distribution proceeds one supply at a time through recipients in stable ID
order, rotating the first recipient each turn.
Replenishment happens before upkeep, so supplies arriving this turn can avert
exhaustion. They cannot fund movement or firing earlier in that turn.
Combat deaths cannot be rescued. Supply sources never refill one another;
empty crates disappear and free their cargo berths. Supply sources do not restore vehicle fuel; fuel depots do.

Move a truck onto a depot. Saving its destination opens a **load supply crates**
or **load fuel drums** dialog with an illustrated card for each available load.
Select cargo up to the number of free berths, then choose **load cargo**. Stock
gauges show how much each selected load will carry, including a partial last
load. Choose **proceed without loading** to keep the planned move and unloads.
Holding on a depot also offers this choice. On the turn you deploy a truck,
you can drive it to a depot or deploy directly onto one and hold to load cargo.
Trucks with no free cargo berths skip the loading dialog and keep their saved
orders.

Move or hold on visible freight away from a loading site to open **pick up
supply crate** or **pick up fuel drums**. Select the freight and choose **load
cargo** to collect it when the turn resolves. Choose **proceed without loading**
or press Escape to leave it on the ground. Either player can collect neutral
freight, and its remaining stock is preserved.

If visible freight sits on a depot, a friendly refinery, or a friendly factory,
**load cargo** lists the ground freight and building cargo together. Choose
either source or both. For example, an empty truck can pick up a crate on the
ground and load a drum from the fuel stored at that refinery.
If one source becomes unavailable, the truck still collects what it can from
the other source at its destination.

Passenger unloads free berths for freight loading in the same turn. A truck can
also unload fuel drums beside a supply depot and load supply crates in that turn.
If an exit is blocked, the truck loads only what fits alongside the cargo still
aboard. Ready factory passengers board first, followed by ground freight and
then stock from the building.

Loading is always explicit and shares cargo capacity with passengers. Each
crate takes up to 256 supplies from the depot; the last crate may be partially
filled. Moving or holding a loaded truck opens the shared **unload** checklist.
Select passengers, crates, or both, then choose their adjacent squares on the map.
Cargo choices are disabled when the selected cargo cannot all be placed. Passengers
need distinct free squares and sufficient supplies; crates may share squares with
allied units and passenger exits, but not other crates or enemies.
The inspector shows freight stock. Gold square outlines with a supply crate or
fuel drum symbol mark the available exits. The symbol sits in the center
unless the square also shows an infantry diamond or refinery fuel count.
In those cases it moves to the top. Once chosen, the square's outline becomes
dotted and a dotted line connects it to the truck's planned position.
Supply crate unloading and depot loading take separate turns. Picking up ground
freight takes a separate turn from unloading freight. Revoke the truck order to
clear the whole plan. A blocked truck or a freight exit occupied by an enemy or
other freight leaves cargo aboard. Competing loaders alternate player priority by
turn and may receive less than planned when depot stock runs out. Passing a depot
never automatically loads cargo.

Click a depot to see its illustration, supply stock gauge, and terrain in the
right panel, with depot and stock explanations behind info markers. Ground crates
show their stock and delivery timing. Depot positions remain known,
but stock is concealed outside sight. Previously seen ground crates and fuel drums
remain darkened in fog, showing last-seen stock until the tile is visible again;
enemy truck cargo stays concealed. Supplies do not restore hit points.

## Orders and turn submission

Your first active game opens an illustrated briefing before the turn
introduction. It shows how to get supplies on your map, including where to
load a truck and how far a crate reaches. Select a heading marked **ⓘ** for
details, or the **ⓘ** beside the skull to check the resupply deadline.
Escape closes an open tip first. Close the briefing with **got it — let's
play** or Escape. This browser remembers your choice across games and
reloads, independently of the turn-introduction preference.

The right panel opens when a unit, depot, or tile is selected and closes when
selection clears. Selected units show their name and player, inset portrait,
gauges, and resource details in the panel. Illustrated orders open in a popup beside
the selected unit on the board.
The order popup’s info button opens a green inset, beveled, scrollable guide.
Each row pairs its order sprite with the name and an explanation.
Close or Escape returns to the popup without changing orders.
Available orders appear as move, attack move, ambush, hold position, indirect fire,
stand ground, dig in, then sabotage. The guide and keyboard navigation use the same
sequence, with dig in and sabotage grouped last as specialized actions.
Carried units have inspection details
and no independent orders. While the
popup is open, up/down arrows or W/S cycle available orders even before the list has
focus; Enter or Space chooses the focused order. Cancel closes the popup
and clears selection.
Choosing move opens destination planning; **cancel order (esc)** cancels that
preview and clears selection, just like Escape. Choosing hold position or saving a
destination replaces the order list with the chosen order and **revoke order**.
Revoking returns to the orders.
Escape clears selection without removing saved orders. Orders remain editable
until the turn is submitted.

On desktop, the centered header contains a small FightLines logo between the raised
**menu** button and an inset turn number, followed by an always-visible **chat**
button. The inspector stays hidden until an object is selected, then opens over
the right edge at full height. Closing it
or pressing Escape clears selection without shifting the map sideways.
On desktop, the bottom-left control strip contains **submit turn**,
pan/zoom/reset controls, and **surrender**.
On phones, the header shows **menu**, both players' names with your name first,
the turn number, any available cash, **chat**, and **submit turn**.
The submit button pulses gold during planning. While waiting for the other
player, the button reads **turn submitted** and a gray bar sweeps through the
track beneath it. Reduced-motion settings keep these effects steady.
Press Cmd+Enter (Ctrl+Enter on other platforms) to submit while no order menu,
move/direction selection, unload workflow, dialog, or pointer gesture is active.
In the units-without-orders warning, use Tab to reach an action and Enter to
activate it. Escape or **keep planning** returns to planning.

Submitting with unassigned units opens a warning listing the units that will
hold position. Choose **keep planning**
or **submit anyway**. Check **skip this dialog** to remember the preference in this
browser; future submissions let unassigned units hold without showing the warning.
Checking the box still leaves the current turn waiting for **submit anyway**.
Submission locks your orders. The waiting screen shows the accepted plan even
after refresh. Once both players submit, factory reinforcements deploy and the
server moves the units. Units advance by whole squares on a shared timeline:
arrival time is accumulated terrain movement cost divided by the unit's full
movement allowance. Tanks can catch infantry; choosing a shorter route or having
less fuel does not slow a unit down. Routes crossing at different times can miss.
When opponents claim the same square simultaneously, a coin flip gives one side
priority for that collision. The winner enters the square, the loser stays in
its preceding square, and both stop. Opposing swaps stop both in place.
An enemy still occupying a square blocks entry and stops both units; an enemy
successfully departing at the same instant frees its square unless they swap.
Allies can pass through each other. If an encounter would leave a passing unit
on an allied square, it stops at its preceding free square. Interrupted routes spend movement resources
only for tiles actually traveled. Ambushes can interrupt movement at arrival boundaries.
Transport follows initial movement. Successfully dismounted infantry then
resolve their follow-up orders before indirect fire and resource settlement.
Both clients replay server-projected frames with shared timing and their own fog.
Planning then opens with empty drafts. Refresh during playback shows the completed
board. Allied starting squares become available once their occupants have moves
planned. Final destinations remain distinct, except for truck loading. A concealed enemy
is handled during resolution rather than causing a submission error.

New players cannot join after a game starts. All lobbies and games disappear
when the server restarts.

## Ambush combat

Infantry, tanks, and field guns can choose **ambush**, then point around the
unit and click a direction, or press an arrow key / WASD. This saves a
stationary, revocable order with its chosen facing.
Red dotted squares preview the firing area and remain visible for saved orders.
Infantry cover the adjacent square directly ahead. Tanks cover the two squares
straight ahead, requiring their own or allied sight of the target. Field guns cover
all three squares straight ahead, plus the two squares beside the middle square,
forming a five-square plus sign that rotates with the chosen direction.

Ambush readiness costs 4 supplies for infantry and 8 for tanks and field guns,
in addition to normal turn upkeep. Firing costs 4 supplies for infantry, 16 for
field guns, and 24 for tanks. Base weapon power is 4 for infantry, 8 for tanks,
and 12 for field guns. The [damage factors](../combat_factors.md) determine
the actual hit. Readiness is charged even without a target, and upkeep
is reserved before firing. Units without enough supplies for readiness cannot
choose ambush; a unit can maintain readiness without enough supplies to fire.
Infantry and field guns must wait until the turn after unloading from a truck
to ambush.
Ambush orders last for one resolved turn.

Firepower falls with the square of the attacker's current HP divided by the
target's current HP, capped at full power. Equal HP gives full weapon power even
when both units are wounded: 5 HP against 5 HP hits as hard as 16 HP against
16 HP. A 5 HP attacker against a 10 HP target has one-quarter power. This also
applies to attack moves and indirect fire.

An observable enemy that steps onto a covered square can trigger the ambush
immediately. Factory deployments count as arrivals on the chosen square before
anyone moves. Enemies unloading into the area or emerging from concealment can
also trigger immediate fire. An ambusher fires at most once per turn, choosing
the nearest eligible observable enemy in its firing area.

An enemy already on the board at the start of the turn can step directly out
of the area safely. Stepping onto another covered square can trigger the ambush.
An enemy that stays on its starting square is checked after movement and
transport, or immediately if it attempts an attack-move shot from that square.

Shared vision or a position reveal enables ambush fire through intervening
forests, hills, and mountains.
Terrain still blocks sight normally, and unrevealed enemies in forests remain
concealed.

An ambush stops a unit on the square where it was hit for the rest of the
turn, even on attack move. If the mover is attacking another unit, the
ambusher fires first. A survivor fires at its original target using its
remaining health. A destroyed mover never gets that shot.

If the mover attacks the adjacent ambusher itself, both fire in the same
volley using their health before the exchange. This includes a mover that
can fire and whose next step leads onto the ambusher's square. Any other
ambushers targeting the mover fire before that exchange.

A surviving attack mover can still fire if an enemy later tries to enter
its square from the front. Opposing ready ambushers can exchange fire in
one volley too.

Every combat exchange involving your units opens the theater, even when the enemy
is concealed on the battlefield. Before the exchange, playback freezes the battlefield and surrounding
animations. The two participants are spotlighted for 300ms while every other tile
darkens, then one ambush card pops open with enlarged sprites facing each other.
Each participant stands on the backdrop matching its occupied terrain and the map's theme.
Units in cities stand on an asphalt street below glass-fronted shops
and apartments. Once a city is destroyed, units fight on the same street
beneath collapsed buildings. On snow maps, snow blankets the balconies
or the frozen ruins.
Depot tiles use a shared industrial loading-yard backdrop for supply and fuel
depots, with a snowy variant on snow maps. Entrenched infantry retain their
trench interior.
Infantry uses eight smaller, staggered figures at full health, with one figure
removed for every two HP lost. Partially intact figures remain visible. Other
unit kinds use four figures at 13–16 HP, three at 9–12, two at 5–8, one at
1–4, and none at zero; each represents four HP. The scene holds for
one second after the card's opening animation before impacts begin.
Health bars show HP during encounters and building strikes. Lost figures receive
a horizontal projectile strike and illustrated shockwave over 100ms,
disappearing beneath the impact. Each strike kicks both
backdrops and formations into a brief violent shake that settles over 160ms.
Surviving figures remain; hits within one count band show an impact without
removing a figure.
Visible encounter health is shared for both players; enemy supplies and fuel remain concealed.
Each pair stays open until the player selects **continue** or presses Enter. Hold
**see map** to hide the card and spotlight the two shining combatants on the frozen
battlefield. The camera centers on the visible combatants throughout the exchange
and zooms out only when needed to fit them with a tile of padding. Release or
leave the button to restore the card. Your saved pan and zoom return when
playback finishes. Concealed enemies
remain absent from the battlefield and do not influence this camera framing.
Reciprocal shots share one display; overlapping ambushes show successive health losses, carrying remaining health into the next pair;
after each lethal pair, the card closes and its casualties vanish in a brief
explosion, leaving a skull marker during the loss pause before the next theater
opens. Reciprocal casualties share the existing pause. After all pairs, playback shows small target explosions and updated health
before movement resumes. Firing tanks and field guns use their illustrated firing sequences, synchronized
with the weapon audio described in the [development guide](DEVELOPMENT.md#audio-manager). There are no connecting
shot lines or floating damage numbers. Reduced-motion mode uses steady highlights and impact marks.
Hidden participants' actual formations never appear in the panels.
Destroyed units are removed before the next planning turn;
destroyed trucks also lose their passengers. Hidden shooters and targets are
withheld from combat effects, and enemy resource gauges outside the combat card remain concealed.
Victory is checked after each resolved turn. A side stays in the game while it
has a living infantry unit, tank, or field gun, including embarked passengers.
It can also stay in the game with a surviving factory that can deploy a combat
unit. The unit can be in production, ready to deploy, or a future infantry
purchase funded by cash on hand or future income from cities. If both sides
lose the ability to field combat units in the same turn, the game is a draw. A
large result card appears after playback, even when turn introductions are
skipped. The finished battlefield stays available to inspect, and no further
turns can be submitted.

## Attack move

Infantry and tanks can **attack move** in place or along a route. If the
starting square is highlighted, select it or press Enter before tracing a
route to stay there. If it is the only legal destination, you go straight to
choosing a facing. All four directions are available in place, even with zero fuel.

A truck coming to pick up infantry reserves their square. The infantry can
still attack elsewhere if they can reach another legal destination. With no
legal destination, **attack move** is disabled. The truck keeps its route.

An attack in place checks the square directly ahead after factory deployments
and before the first movement step. If your side can see an enemy there, your
unit fires before the enemy can move away. An enemy advancing on attack move
can fire back at the same time if your unit is in front of it.
Dismounting infantry make this check at the start of their movement phase,
after unloading.

To advance, trace a route as for **move**. Release a drag, click a destination,
or press Enter to confirm the route. You cannot face back along the last step.
In either case, point to preview your facing. Click, press Enter/Space on a
focused direction, or press an arrow/WASD key to save.

Preview paths are solid red, and saved paths are dashed red. Once the route is
set, the endpoint arrow shows the selected final facing. At a right-angle
turn, the unit faces diagonally for the last third of the step into the
corner and the first third of the step out. On two steps east then south
that take the same time, it faces east, southeast, and south for one third of
the move each. A staircase of three or more alternating perpendicular steps uses a
diagonal combat heading through that stretch.
For example, a northeast advance takes ×1.25 facing damage from its north and
east edges and ×1.75 from its south and west edges while ready.
Allies remain passable, but attack move cannot load or unload passengers.
Enemy squares may be chosen as destinations.

During an advance, an enemy can stop your unit by trying to enter its
square from any direction. Your unit fires if the enemy is in front. A
diagonal front covers both forward edges. Trying to enter an enemy-held
square or swap places with an enemy stops your unit on the preceding
square. A collision can trigger combat even with a concealed enemy.

If an enemy contests your next square at the same instant, both units stop.
The coin flip decides who enters the square. Your unit fires whether it
wins or loses, even if the enemy approaches from the side.

On reaching its destination without a collision, your unit checks one
square ahead in its chosen final facing. It stays in place and fires if
your side can see an enemy there after simultaneous arrivals. This stops
the target's remaining movement. An enemy still advancing on attack move
can fire back in the same exchange if your unit is in front of it.

Once stopped, your unit can fire again each time an enemy tries to enter
its square from the front that turn. It uses its chosen final facing at the
destination and keeps its current heading if stopped short. An enemy that
later stops one square away or tries to enter from the side or rear draws
no fire.

For example, a tank advancing east fires at an enemy coming from the south
if both try to take the same square at once. If the tank gets there first
and faces east, the same approach from the south is a flank. The tank can
still fire at each new enemy trying to enter from the east.

Following allies stop behind a unit halted by contact, preserving the column's
order and the leading unit's attack. A leader on a normal move stops without firing.
If allied traffic forces a participant back to a free square, direct fire occurs
only if the participants are still cardinally adjacent after that adjustment.
Opposing attack movers that fire in the same encounter resolve their shots
simultaneously. If both fire into each other's fronts, both shots are halved
before damage caps and rounding, and both routes stop for the turn. The same
rule applies to the two forward edges of a diagonal advance.
Ambushes, indirect fire, and shots outside a mutual frontal attack-move exchange
use their usual factors.

Planning reserves supplies for readiness, one shot, and upkeep. Only steps
actually taken cost movement resources. Readiness costs 4 supplies for
infantry or 8 for tanks once per turn, even without an encounter. Each shot
costs another 4 supplies for infantry or 24 for tanks. A surviving unit can
keep firing in later encounters as long as it can pay for the next shot
and still cover upkeep. Each encounter has its own `attack move` scene in
the combat theater, with health and supplies carrying over between battles.

Unit losses pause playback with a `unit lost` dialog below the battlefield. The lost
unit stays highlighted while the rest of the map and controls darken. The dialog
uses Rust-recorded loss causes to identify the attack type and responsible player's
unit, supply exhaustion, or a lost carrier. A destroyed truck and its lost passengers share one dialog and
one **continue** action; unrelated losses have separate dialogs. The adjacent
**skip this dialog** checkbox remembers your preference and preserves the
explosion, sprite disappearance, and skull marker while skipping future dialogs.

## Fuel depots and drums

Fuel depots are available for manual map placement and start with 4096 fuel.
They refill vehicles on their square or one cardinally adjacent square up to
capacity, after movement and combat and before upkeep. Both players share the
finite stock, using the same rotating distribution priority as supply depots.
Fuel depots offer a **load fuel drums** dialog with the same available-load
choices and fuel quantities.
Each drum stack occupies one berth and holds up to 1024 fuel, drawn from depot
stock. Drums on the ground refill nearby vehicles from either side. Carried
drums refill the truck and adjacent friendly vehicles. Drums refill vehicles
before upkeep, retain remaining fuel when picked up or unloaded, and disappear
when empty.
Fuel depot inspectors and stock bars conceal
quantities outside sight and show low/empty warnings like supply depots.

## Refineries

Each refinery starts with 256 fuel and stores up to 4,096. The blinking
square in the lower-left corner shows available fuel, even when a truck
is parked on it. The count and inspector gauge subtract fuel reserved
for deployments and drum loads. Revoking an order frees its fuel.
The digits are red below 256 fuel, yellow
from 256 through 1,024, and green above 1,024.
Select the square to inspect the refinery. It stays selectable between
blinks and remains steady with reduced motion. During play, only the owner
can see this count.

Move a truck onto a friendly refinery or hold it there to **load fuel drums**.
This works on the turn you deploy the truck. Choose **move** to drive from
the deployment square to the refinery, or **hold position** if you deploy
directly onto it. **Proceed without loading** keeps the deployment and any
planned route.
The picker offers the fuel left after planned deployments. For example, if
a new truck takes 256 fuel from a refinery holding 640, it can load the
remaining 384 into a drum. Each drum holds up to 1,024 fuel. Saving a drum
order reserves that amount for the truck. It must reach the intact refinery
to collect the load.

After movement, combat, and loading, each surviving refinery produces 64 fuel
up to its capacity. Depots and drums refill vehicles first. Each refinery
then shares its own fuel, including this turn's production, among friendly
vehicles on its square or one square north, east, south, or west. This
includes newly deployed vehicles that finish in range. The first recipient
rotates each turn as at depots.

A refinery with 1 HP still stores and produces fuel at the normal rate.
When it falls, its remaining fuel is lost. Other refineries keep their stock.

## Stand ground

Choose **stand ground** for infantry, tanks, or field guns to stay in place.
Infantry and tanks gain defensive readiness; exposed field-gun crews gain no
damage reduction from preparation. Choose its direction on the map or with an
arrow key / WASD, just like ambush. It never fires and costs normal upkeep plus
4 readiness supplies for infantry or 8 for tanks and field guns each turn.
An arrow and a dotted red square directly ahead show the chosen facing while
planning and on saved orders, including infantry unloading from trucks.
Choosing a direction saves the order, which counts toward turn readiness and
can be revoked before submission.

## Mountains

Mountains give units and cities +2 sight radius and a view over intervening terrain,
while forests still conceal their contents. They block sight from hills as well
as ground-level sight.
Infantry spend 2 movement points per mountain square (1 extra), so entering one
uses their full turn movement budget. Tanks, trucks, and wheeled field guns cannot
enter or pass through mountains, including passenger unloading. Mountains use the
existing rough-terrain provision surcharge and grant no additional combat cover.
Green, snowy, and desert maps use matching mountain sprites. Combat theater
scenes reuse the corresponding hill backdrops. Place mountains with the map
editor or use `^` in an ASCII test fixture.

## Indirect fire and buildings

Indirect fire ignores both the gun's facing and the defender's facing. It receives
no side or rear bonus. Readiness, relative health, terrain cover, trenches,
friendly cities, and fortresses still affect damage.

Depots, fortresses, cities, factories, and refineries can be destroyed by indirect
fire or sabotage by infantry or tanks. Fuel depots have 1 HP, refineries have 2 HP,
supply depots, cities, and factories have 3 HP, and fortresses have 8 HP.
Each shell removes 1 HP. Building damage is independent of any damage to
a unit on the same tile.
Ordinary direct combat damages only units. Ground supply crates and fuel drums
are unaffected.

Fortresses protect any unit occupying their square, reducing incoming direct
and indirect damage by 75%, rounded with a minimum of 1 HP per hit. The bonus
stacks with terrain and entrenchment, applies to either player, and stops when
the fortress is destroyed. Adjacent units receive no bonus. Fortresses provide
no supplies, fuel, or loadable freight. Place them with the **fortress** brush in
the map editor's **buildings** group; depots use that group too.

Only cities generate cash. Each player starts with $1,024 per city they own.
At the end of each resolved turn, every surviving city pays its owner $512.
On maps with cities, the game header shows your available cash in green.
Buying a unit or supply crate at any factory lowers this amount immediately.
Revoking a unit purchase or refunding a crate restores the cash.
Each factory shows your estimated income per turn next to **available cash**.
You can also see the estimate in **menu** or by hovering over the cash total.
During playback, the header keeps the opening cash balance
and income estimate, then updates both when playback ends.
The new-turn report shows how much you earned on the turn that just ended.

A city's red or blue paint shows its starting owner, which stays the same
throughout the game. A surviving city reduces direct and indirect damage to
its owner's units on its square by **25%**. This stacks with terrain cover
and applies before the 16 HP damage cap, so a powerful hit can still destroy
a unit in one shot. The city protects its occupants through the volley that
destroys it. It also [supplies friendly units on its square](#supplies-and-replenishment)
but provides no fuel.

Factories also keep their starting owner, shown by their red or blue walls.
Click a surviving friendly factory to open its purchase, production, and storage
lists. If a unit is on the factory, click the unit and choose its portrait for
orders or inspection, or **factory** to open the building. The factory choice
shows how many units and crates you can deploy. Press Escape to go back.

On narrow screens, these lists appear as tabs. The factory opens on
**storage** when a unit or crate is ready to place and **purchase** otherwise.
The **storage** count shows what you can place now. The **production** count
shows occupied unit slots. Buying keeps you on **purchase**.

Cash is shared across your factories. Each factory keeps its own units
and supply crates.
Infantry cost $1,072, trucks $2,072, field guns $4,224, and tanks $8,224.
Each price includes the unit's full starting supplies at the same rate as a
supply crate ($1 per 4 supplies). For example, infantry cost $1,024 plus $48
for 192 supplies. Vehicles draw fuel separately from nearby refineries at
deployment.

Each factory can build four units at once. Buying a unit reserves cash and
one slot in **production**. Each occupied slot shows how many turns remain.
Units take two turns to build. A unit bought on turn 1 enters **storage**
on turn 3 and frees its slot immediately. Before submitting, choose **revoke**
on a new unit purchase to free its slot and recover the cash.

Supply crates go straight into **storage** without using a production slot.
You can deploy them or load them onto a truck the same turn you buy them.
Before submitting, choose **refund** in storage to undo a crate purchase.
You can refund only as many new crates as you have left unassigned at that
factory. If all crates are assigned, revoke a placement or truck order first.
Finished units and crates can stay in storage without limit.

During planning, a helmeted silhouette on a green square blinks in the upper-right
corner of your factory when you can deploy a unit or supply crate. It disappears
once you assign the last available unit or crate, including pickups by truck.
With reduced motion enabled, the indicator stays steady.

When a unit is ready, choose **deploy**, then select a highlighted square on
the map. The factory square and its four orthogonal neighbors are eligible
when free and passable. The unit appears on the chosen square with its order
menu open. Choose **hold position** to deploy there or **move** to leave
that square. Infantry and tanks can **attack move** in place or along a
route. Vehicles need enough fuel to travel. Saving the order leaves you
on the battlefield. Click the factory again to open its dialog. Before
submitting, you can revoke the deployment there or select the unit on the map
and choose **revoke order**. The unit returns to its factory's **storage**,
ready to deploy again.

For a ready truck, **deploy** sends it out empty. Choose **load** to fill
its two berths first. Check any combination of supply crates, ready infantry,
field guns, and fuel drums. Each takes one berth. The truck fills its own
tank first. Drums use the fuel left in nearby friendly refineries and can be
partly full. The preview shows the truck's fuel use with the selected cargo.

Click **choose deployment square**, then give the truck its usual order.
Choose **hold position** or **move** to open the **unload** checklist for
the cargo you loaded at the factory. You can unload beside the truck’s final
square on this turn, including giving unloaded infantry their next orders.
Choose **proceed without unloading** to keep everyone and everything aboard.
Revoking the deployment cancels those orders and frees the cargo and fuel.
If the deployment square is blocked or contested, the cargo stays at the
factory and the fuel stays in the refineries.

For ready infantry, you can also click a friendly truck parked immediately
north, east, south, or west of the factory. The infantry start aboard and the
truck stays parked. Each infantry needs a free berth. Revoke the deployment
at the factory to free that berth. Revoking the truck's order cancels its
direct pickups.

If you've already ordered a truck to move to an empty square beside the
factory, select that square to deploy one infantry there for pickup. The
infantry wait on the map and board if the truck arrives. If the truck stops
short or you revoke its move, the infantry stay on that square.

Reinforcements deploy with full provisions before any units move. A visible
reinforcement can be ambushed on the factory or an adjacent deployment square,
even if its first planned step would take it out of danger. Infantry deployed
directly aboard a parked truck cannot be targeted separately. Newly deployed
infantry and field guns can board a truck that same turn. Choose a free
deployment square, then **move** onto the truck or its planned destination.
A truck with fuel can also move to pick up a passenger. The truck needs
a free berth, and an attack move cannot be used to board.

Reinforcements can move to an enemy's starting square if the enemy leaves
in time. They can be intercepted by enemy attack moves, spend movement resources
along their route, and pay normal upkeep. Apart from boarding a parked truck,
deploying onto an occupied or contested square leaves the unit at its factory. A
destroyed factory loses its queued units and purchases.

Supply crates cost $64 each and hold 256 supplies. Choose **deploy** beside
a ready crate, then select a highlighted square directly north, east, south,
or west of the factory. Choose a friendly truck to load the crate before
movement, including a truck you just deployed. The truck needs a free berth
before unloading, room for its planned pickups, and enough fuel to drive its
route with the added cargo. On other squares the crate stays on the ground
and can share the square with a friendly unit.

If you place the truck second, choose whether to pick up the supply crate
before ordering the truck to move or hold. This works with visible ground
crates and crates you just placed. Choose **proceed without loading** to
leave the crate on the ground.

Each crate placement needs its own square clear of enemies and other freight.
Reopen the factory to **revoke** a placement before submitting. A blocked or
contested placement leaves the crate at the factory.

You can also load ready crates directly onto a truck. Move a truck onto
your factory or hold it there to open **load factory cargo** when cargo is
ready and the truck has room. Select individual crates, ready infantry, or
field guns from the scrollable list.
Each takes one of the truck's two berths. Crates and units reserved for a
truck cannot deploy separately that turn. The truck loads after moving and
unloading. When freight is on the factory square, the same
[loading rules](#supplies-and-replenishment) apply.
Cargo stays at the factory if the truck fails to arrive. Destroying a factory
destroys its remaining stock.

**Available fuel** shows how much stored fuel the factory can still draw
from friendly refineries on the eight squares around it, including diagonals.
New tanks draw up to 512 fuel and trucks up to 256, in the order you save their
deployments. A refinery west of the factory can fuel a tank deploying to
the east before it moves or faces an ambush. If several refineries can
supply the factory, it draws from west to east, then north to south within
each column. Fuel reserved for drums stays set aside.

Revoking a deployment frees its fuel. A blocked or contested deployment
uses none. If no fuel is available, the vehicle can still deploy empty.
At turn end, vehicles can refuel as usual from nearby refineries, fuel
depots, and drums. Infantry and field guns use no fuel.

Place factories with the **factory** brush in the map editor's **buildings** group.

Infantry and tanks already on a surviving building can choose **sabotage**, spending
the whole turn and normal supply upkeep without moving or firing. If they survive
combat, they destroy the building and any stock before loading or replenishment.
Sabotaging a city of either side also refills the saboteur's supplies to
capacity before normal upkeep.
Infantry cannot sabotage during a dismount. Destruction has no blast damage.
Destroyed buildings remain passable and inspectable.
You can see the current condition of your cities, factories, and refineries even
after destruction.
Other buildings in fog show their last observed condition.

Only on-board field guns can choose **indirect fire**. Select any tile within a
9-tile circular radius, including fog-covered and occupied tiles. Intervening
terrain does not block the shell. The gun stays in place and fires once after
movement and unloading finish; whoever occupies the tile then takes damage,
including friendly units. Units that leave before impact escape, and units that
arrive can be hit. An empty tile wastes the shot. Guns destroyed or loaded before
impact cannot fire.

You see shells strike your cities, factories, and refineries even when the hit
destroys the building.
Any damage to an enemy unit or building reveals the gun's firing position.
For example, the first hit on an intact factory reveals the gun even though
the factory still has 2 HP. If several guns deal damage, each one is revealed.
When the gun is concealed, a faded field gun and question mark appear beside
the landing.

Each indirect attack costs 108 supplies, even on a miss. The gun spends 8 for
readiness, 96 for the shell, and 4 for upkeep. A fully supplied gun can fire
four turns in a row and have 80 supplies left.

Damage uses normal
field-gun power, health, matchup, defender readiness/facing, and target cover;
the gun's initial facing does not reduce aim. Surviving guns fire simultaneously.
Saved targets remain marked and can be revoked. Target tiles support Tab and
Enter/Space. Every fired shell shows a tile impact, including shots into fog;
unseen enemy hits, casualties, and damage reports remain unconfirmed. Hidden
hits and empty shots use the same playback timing. Landings without a confirmed
target show the landing terrain under **indirect fire impact**, with
the same continue, see-map, and automatic-close controls as confirmed combat.
