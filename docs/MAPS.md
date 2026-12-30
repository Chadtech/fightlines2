# Maps and authoring

Runtime catalog behavior, local editing, and scenario notes. Return to the
[project overview](../README.md) or the [player guide](PLAYING.md).

- [Runtime catalog](#runtime-catalog)
- [Edit maps locally](#edit-maps-locally)
- [Editor navigation and fixtures](#editor-navigation-and-fixtures)
- [Scenario catalog](#scenario-catalog)

## Runtime catalog

New lobbies choose **supply point** when present, otherwise the first available
map. Joined players see the selected map; only the host can change it before
starting. The game retains that selection.
The lobby and editor load their map catalogs from the backend. Maps are runtime
JSON files discovered in `FIGHTLINES_MAP_DIR` (default: this checkout's `maps/`),
identified by their filename stems. Add a valid `lowercase-hyphenated-id.json`
file to add a map without rebuilding the server or frontend.
Each definition has `"releaseStatus": "Draft"` or `"Released"`; an omitted status
defaults to `Draft`. Public map lists and new games accept only released maps.
Localhost requests with `--map-editor` can list, select, and playtest all maps.
Remote requests remain limited to released maps even when the editor is enabled.
Released maps with `"matchMaking": true` form the public match making pool.
The field defaults to false. Match making always excludes drafts, including for
local editor users, and chooses uniformly from the eligible maps. The current
pool is Supply Point, Ridgeway, Three Crossings, Convoy Country, Bastion Pass,
Frostbend, Crescent Bay, Long Meadows, Cedar Clearing, The Millstone,
The Seam, Stillevatn, and T Island.
In the editor, toggle
**match making** and save to change a map's eligibility without a rebuild.
An empty pool prevents new queue entries and games, with an explicit error;
existing matched games keep their original boards.
The catalog places `supply-point` first when present, then sorts the other IDs
alphabetically. New lobbies default to the first available map. Saved edits affect
new games; active games and archived boards retain their own layouts.
Map saves also generate a PNG thumbnail from the submitted map's SVG through a
browser canvas. The map library uses these images for its list and keeps an SVG
for the selected large preview. Generated images live in `public/map-thumbnails/`
and ship with the frontend. To regenerate a thumbnail, open the map in the local
editor and save it again; resave each map after changing shared map artwork.
Thumbnail generation failures keep the existing saved map intact and show an
error in the editor.

**Tobruk** adapts Battlefield 1942's asymmetric desert assault to a 29 × 21 board.
Player 1 (red) attacks from the southwest with five tanks; player 2 (blue)
defends six garrisoned fortresses in two staggered lines before the eastern harbor.
Broken ridges separate the approaches, with a southern road for flanking and
supply caches behind the defensive positions. It uses the normal elimination
victory rules. The layout and forces remain editable in the map editor.

The default Supply Point scenario is a 17 × 17 map with mirrored starting
forces, forests, hills, and mountains. Both sides start with a tank behind
their home supply depot, trucks beside it, and two field guns covering the
flanks. Three infantry per side face the contested supply depot in the center.
Player 1 has red units and player 2 has blue units. Either participant can
control either starting army.

## Edit maps locally

Run `make editor`, then open http://127.0.0.1:8080/dev/map-editor. `make dev`
also enables the editor alongside the development game.

Choose **new map**, enter a unique name, and choose **create draft** to start a
blank 17 × 17 map. Spaces in names become hyphens in filenames. Resize, choose a
theme, and set up each side before choosing **save map**. A side can start with
an infantry unit, tank, or field gun. To start without any of those units, give
the side a city and a factory with a passable infantry deployment square.
The first save creates a new catalog file; existing maps are never replaced by
new-map creation. New drafts stay available in the map selector until refresh.

Choose a map and paint terrain by clicking or dragging. Place starting units for
either player, choose their facing, and place supply depots, fuel depots,
fortresses, cities, factories, or refineries. Pick a player when placing a city,
factory, or refinery.
To give a factory fuel access on every deployment square, place a friendly
refinery on any of the eight tiles around it. Two refineries per side provide
128 fuel per turn while both survive. Each stores its fuel separately.
Mirrored buildings with an owner belong to the opposite side. Larger brushes,
horizontal mirroring, themes, tile sizes,
resizing, and undo/redo speed up authoring. Mirroring units swaps players and reflects
east/west facing. East and west set a truck's initial sprite orientation.
North and south use the team's default truck sprite orientation.
Shrinking a map crops terrain and objects outside the new bounds; undo restores
them. Drafts survive switching maps within the page, but refresh discards unsaved edits.

The **water** terrain brush paints animated water. Infantry, tanks, trucks, and
field guns cannot enter or cross it, unload onto it, or start there. Water leaves
line of sight clear and uses the same artwork in every theme.

The **road** brush connects adjacent road squares as you paint, choosing straights,
corners, T-junctions, and crossroads. Replacing a road square with another terrain
updates its neighbors. Mirroring, brush sizes, undo/redo, and resizing include
these shape changes. Saved maps store explicit terrain values:
`RoadNorthSouth`, `RoadEastWest`, `RoadNorthEast`, `RoadSouthEast`, `RoadSouthWest`,
`RoadNorthWest`, `RoadNorthEastSouth`, `RoadEastSouthWest`, `RoadNorthSouthWest`,
`RoadNorthEastWest`, and `RoadCrossroads`. The listed directions are the open exits.
The game renders the stored shape without deriving road connections at runtime.
Isolated tiles and dead ends use straight sprites. All road shapes allow entry
from any adjacent land square, use plain movement and supply costs, and provide
no cover or sight obstruction. Vehicle fuel savings apply when entering a road
square; roads do not require units to follow their drawn exits.

Rocky cliff banks and foam automatically follow land beside water, including
corners. Paint **beach** to create a sandy shore with a gentle waterline instead.
Beaches use plain movement and supply costs for all current units, allow ordinary
passenger unloading, and provide no cover or sight obstruction. Water still blocks
every current unit. Beaches are separate terrain for future vessel landing rules;
naval movement and landings are not implemented yet.

**Save map** validates and writes the corresponding `maps/*.json` source file.
New games read the current runtime files; existing games keep their initial
board. Choose **play in new tab** to create a normal lobby and test the saved map.
Ship the map directory with production deployments; map changes require no rebuild.
The editor edits every map in the server catalog. Use **release status** to
choose **draft** or **released**, then **save map** to apply it. New maps start
as drafts. Unreleasing a map also prevents waiting public lobbies from starting
it; active games and archived layouts are unaffected.

Choose **delete map** and confirm. For a saved map, this permanently deletes
its JSON file. For an unsaved new map, it discards the local draft. The editor
selects another map and requires at least one saved map to remain. Active games
and replays use their own boards.

The `maps`, `createMap`, `saveMap`, and `deleteMap` operations on `/graphql`
require the `--map-editor` flag and a localhost connection. Mutations also
require a matching Origin. Ordinary `make run` leaves editing disabled. See
[DEPLOYMENT.md](../DEPLOYMENT.md).

## Editor navigation and fixtures

Edit terrain with the map editor or the sparse features in `maps/*.json`;
water uses `"terrain": "Water"`. In the editor, drag to paint; hold Space and drag,
use the middle mouse button, or choose **hand · pan** to move the canvas. Scroll to
zoom around the pointer. The controls beneath the canvas zoom out/in, restore
100% (32 pixels per tile) when clicking the percentage, or **fit map**. Plus/minus
zoom, arrow keys pan, and Home fits the map outside form fields. Tab and Enter
activate tiles. Navigation preserves the brush and stays out of undo history.
All servers read saved map files when starting new games; no rebuild is required.

Rust rule tests use stable layouts in
[`tests/fixtures/maps/`](../tests/fixtures/maps/), outside the runtime catalog.
The combined-arms fixture preserves the terrain, unit IDs, and starting order
that the rule tests expect. Crossroads is a compact fixture for simulating
AI turns from both sides. Tests with small custom boards can use ASCII
sketches where `#` is forest, `%` hills, `^` mountains, `~` water, `:` beach,
and spaces or `.` plain.
Buildings and units are placed separately. Map files store building placements
under the `depots` key. The map editor’s GraphQL API uses `buildings`.

## Scenario catalog

These descriptions and force counts describe authored scenarios and can change
when a map is edited. The files in [`maps/`](../maps/) are the source of truth.

The released catalog includes **supply point**, **el alamein**, **blood gulch**,
**sidewinder**, **black forest**, **ridgeway**,
**three crossings**, **lake of pennsylvania**, **convoy country**, **bastion pass**,
**frostbend**, **tobruk**, **crescent bay**, **long meadows**, **cedar clearing**,
**the millstone**, **the seam**, **stillevatn**, and **t island**. Drafts for
local playtesting include Arabian Flats, Black Forest Industry, El Alamein
Industry, Kurbobruk, Locktown, Ridgewater, and Winter Front. Each map has its
own starting force, with full starting resources.
Each `maps/*.json` definition includes a `description` shown with its preview in
the map library. The editor API preserves this text when saving battlefield edits.
The catalog below reflects the current map files. Counts are per player;
asymmetric forces use **red / blue**. All layouts remain editable.

| Map | Size | Infantry | Tanks | Field guns | Trucks | Total |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Supply Point | 17 × 17 | 3 | 1 | 2 | 2 | 8 |
| El Alamein | 25 × 21 | 5 | 6 | 3 | 4 | 18 |
| Blood Gulch | 25 × 21 | 6 | 1 | 1 | 2 | 10 |
| Sidewinder | 33 × 29 | 7 | 1 | 3 | 3 | 14 |
| Black Forest | 33 × 25 | 10 | 1 | 6 | 2 | 19 |
| Ridgeway | 15 × 13 | 3 | 1 | 2 | 1 | 7 |
| Three Crossings | 21 × 17 | 3 | 2 | 1 | 2 | 8 |
| Lake Of Pennsylvania | 40 × 29 | 4 / 6 | 2 / 3 | 2 / 3 | 4 / 3 | 12 / 15 |
| Convoy Country | 25 × 19 | 3 | 2 | 1 | 2 | 8 |
| Bastion Pass | 25 × 21 | 5 | 2 | 2 | 2 | 11 |
| Frostbend | 27 × 21 | 5 | 2 | 3 | 2 | 12 |
| Tobruk | 29 × 21 | 6 | 5 / 2 | 2 / 3 | 3 / 2 | 16 / 13 |
| Crescent Bay | 33 × 25 | 3 | 2 | 3 | 2 | 10 |
| Long Meadows | 25 × 13 | 3 | 1 | 2 | 2 | 8 |
| Cedar Clearing | 21 × 15 | 4 | 1 | 2 | 2 | 9 |
| The Millstone | 23 × 23 | 4 | 1 | 2 | 2 | 9 |
| The Seam | 21 × 15 | 4 | 1 | 2 | 2 | 9 |
| Stillevatn | 27 × 19 | 3 | 2 | 2 | 2 | 9 |
| T Island | 23 × 21 | 3 | 1 | 2 | 2 | 8 |
| Arabian Flats (draft) | 27 × 21 | 1 | 0 | 0 | 1 | 2 |
| Black Forest Industry (draft) | 47 × 31 | 4 | 1 | 1 | 2 | 8 |
| El Alamein Industry (draft) | 43 × 29 | 4 | 8 | 2 | 6 | 20 |
| Kurbobruk (draft) | 39 × 29 | 3 | 0 | 2 | 1 | 6 |
| Locktown (draft) | 21 × 15 | 2 | 1 | 1 | 1 | 5 |
| Ridgewater (draft) | 17 × 23 | 3 | 1 | 2 | 1 | 7 |
| Winter Front (draft) | 64 × 64 | 64 | 24 | 16 | 24 | 128 |

Opposing formations face toward the battlefield. El Alamein staggers the eastern
base three tiles south of the western base; several maps use mirrored formations,
while Tobruk and Lake of Pennsylvania use asymmetric armies.
El Alamein spreads tanks in two columns across the northern and southern
approaches, screened by infantry with guns and trucks behind them. Blood Gulch
places infantry on the forward flanks, a tank on the central approach, and its
gun and trucks near the base. Depot squares stay clear.

- **Arabian Flats** draws on the open bases of Arabia in Age of Empires II.
  Each side starts with one truck and one infantry unit. Three cities sit near
  home and two more lie out on the open flanks. One refinery sits beside the
  factory and a second faces the center. Five supply depots serve the two bases,
  the center, and the flanks. On turn one, each truck can pick up both the
  infantry and a crate at the nearest depot. Skipping the crate lets the
  infantry reach the exposed enemy refinery on turn two if the center stays clear.
- **Black Forest Industry** connects two large clearings with a winding road.
  Four factories surround the home supply depot in each clearing. Each factory
  has two refineries within one square. Each side's 16 cities earn $8,192 per
  turn and its eight refineries produce 512 fuel per turn. The pass widens to two tiles
  at the bends and narrows to one in the middle. From the first bend outside
  red's clearing, a truck can follow the road to the opposite bend in three
  turns or head due east through the woods to reach blue's clearing in 17.
  A tank taking that forest route spends 378 of its 512 fuel. Infantry need
  fresh supplies along the way.
- **El Alamein Industry** mirrors two armies across a roadless desert ringed
  by mountains. The outer ranges leave three tiles open around each end of
  the central ridge. The ridge is at most five tiles wide. Both armies can
  truck field guns forward and shell the opposite side on turn three. Tanks
  cross in single file through either pass. A side channel off the north
  pass leads to a supply depot. Each tip has a fuel depot and a supply depot.
  An empty fortress stands between each base and the ridge. Each base has
  two factories, eight cities, and two supply depots. Four refineries sit
  diagonally around each factory, leaving all five deployment squares open.
  The eight refineries at each base produce 512 fuel per turn. Every starting
  tank can reach the nearer ridge-tip fuel depot. From there, a clear 23-tile
  route to the nearer enemy factory costs 483 of a full tank's 512 fuel.
- **Kurbobruk** gives both sides Tobruk's defensive role on a desert island.
  The two fronts are offset across open sand and broken mountain ridges.
  Each side starts with infantry in three forward forts, field guns in two
  rear forts and one truck at the home base. The artillery line protects
  twelve cities, four factories and two groups of four refineries. Together
  they provide $6,144 and 512 fuel per turn. Two more factories sit between
  the lines, one behind each end of the infantry line. At the factory near
  the coastal road, deploy vehicles on the factory or its adjacent fuel
  depot to refuel at turn end. The factory near the center road needs
  fuel deliveries for vehicles. Both can send infantry and guns straight
  to the front.
- **Locktown** has two causeways and eight cities along each riverbank.
  Two cities flank each crossing and four line the road between them.
  Each side earns $4,096 per turn while all eight cities stand. The starting
  field gun can reach one enemy city beside the northern causeway.
  Four refineries produce 256 fuel per turn on each side. Two sit beside
  the inland factory, so either can fuel vehicles on all five deployment
  squares. The other two sit at the ends of the rear roads. Infantry can
  follow the wooded bank and turn inland to raid the southern refinery.
- **Cedar Clearing** has one supply depot and one fuel depot, both in the
  central clearing. Trucks approach along an exposed road, while infantry can
  advance through the woods on either side.
- **The Millstone** is an alpine ring road with four alternating outposts.
  Red starts north and south, and blue starts east and west. Each army's tank
  and supply depot sit opposite its fuel depot. Both posts start with a field
  gun beside a truck. Fuel convoys pass an opposing post on either road route,
  while infantry can cross the central massif through four mountain passes.
- **The Seam** splits two desert valleys with a mountain ridge. Red's tank
  starts in the north and blue's in the south. Each battery starts across the
  ridge from its own tank, with a truck beside both field guns. A supply depot
  sits behind each battery, and a fuel depot sits near each tank. The guns can
  shell either valley. Infantry can climb the ridge to spot or switch fronts,
  and vehicles can follow the road around either end.
- **Long Meadows** is a wide battlefield mirrored left to right. A clear crest
  in the northern hills gives infantry and field guns good sight, with scattered
  peaks that leave gaps for vehicles. A dense forest belt in the south breaks
  sightlines and conceals units. The hills and woods each have a central supply
  depot, and two fuel depots sit along the open meadow between them. Red starts
  in the southwest and blue in the southeast, each in a compact formation with
  two trucks by its rear supply depot.
- **Crescent Bay**: a green coastline curls around a large bay. The armies
  start on opposing headlands across a three-tile channel. Infantry lookouts
  can spot the opposing shore gun at the start. The shore guns are six tiles
  apart, while vehicles follow the coast around the western bend, with supply
  and fuel depots along the road.
- **Stillevatn** has a glacial lake between two snowy shore roads. Staggered
  supply depots draw convoys along the banks. Pines provide cover for infantry,
  and a mountain rises from an island in the lake.
- **T Island** starts the armies at opposite ends of a T-shaped island. A
  mountain ridge cuts across the coastal road. A separate road runs south
  through woods and hills to supply and fuel depots.
- **Winter Front**: a vast snowy battlefield with the maximum 256 starting units,
  organized into four combined-arms groups per side. Four broad causeways cross
  a winding river; alpine lakes have both sandy beaches and rocky cliff banks.
  Snowy plains, forests, hills, and mountain passes surround a connected road
  network containing all eleven road shapes. Mirrored supply lines include
  32 supply depots, 16 fuel depots, and 16 fortresses across the whole map.
  Infantry start in eight forward bastions; eight more strongpoints guard the
  crossings. Trucks support long supply runs, fuel deliveries, and troop transport.
  The layout and forces remain freely editable in the map editor.
- **Bastion Pass**: a mirrored green mountain pass built around seven fortresses.
  Each side starts with infantry occupying two rear bastions; three empty
  strongpoints sit on the northern, central, and southern road approaches.
  Wooded flanks and infantry-only mountain routes offer ways around the guns.
  Two field guns and two tanks per side support assaults, while infantry can
  occupy a fortress for protection or spend a later turn sabotaging it.
  Fortresses supply no resources: four rear supply depots, two rear fuel depots,
  and contested forward supply and fuel caches make deliveries and interdiction useful.
  Infantry cannot dig in on fortress squares, even where the underlying ground is plain.
- **Convoy Country**: a desert battlefield built around fuel-efficient,
  exposed roads and concealed woodland approaches. A direct east–west highway,
  two road loops, and a central connecting road offer flexible convoy routes.
  Hills overlook the approaches, and forest pockets beside the highway offer
  ambush positions. The central crossroads has the only forward fuel depot.
  Home supply depots sit near the highway bends in the northwest and
  southeast. Each army has a home fuel depot, and two contested supply caches
  sit in the northern and southern woods. Infantry can infiltrate the woods.
  Tanks and loaded trucks trade fuel, time, and provisions for concealment.
  Two trucks per side allow fuel deliveries, supply runs, passenger transport,
  and escorts.
  Between the northern loop's two corner junctions, the 14 road steps cost a tank
  210 fuel, an empty truck 56, and a full truck 84. Detouring two tiles north,
  across the forest belt, and back south takes 18 steps. The 17 non-road entries
  and one road entry cost a tank 372 fuel, an empty truck 140, and a full truck
  210. These totals span several turns and exclude replenishment. Forest also
  slows vehicles.
- **Lake of Pennsylvania**: an irregular lakeside battlefield with uneven
  starting armies, wooded shores, mountain defenses, and winding roads. Narrow
  land routes connect the bases around the water, while scattered supply and
  fuel depots stretch logistics across the shoreline.
- **Three Crossings**: a green river battlefield with red starting in the
  northwest and blue in the southeast. The terrain has 180° rotational symmetry,
  and each starting corner has a fuel depot. Small mountain clusters sit along
  the southwest and northeast edges.
  Northern and southern causeways and a central island crossing are the only land
  routes between banks. Each crossing has a neutral supply depot. Forests
  conceal the bank approaches, and hills overlook the crossings. Rocky banks
  surround the river, with mirrored beach coves and sandy island corners. Each player
  commands three infantry, two tanks, a field gun, and two trucks.
- **Ridgeway** is a compact desert map with one S-shaped mountain valley. A
  continuous road follows the valley between the northeastern and southwestern
  starting areas. Terrain, depots, and starting forces have 180° rotational
  symmetry. A neutral supply depot sits at each bend, and each starting area
  has a supply depot and a fuel depot. Each player has three infantry, one tank,
  two field guns, and one truck.
- **Ridgewater** stretches Ridgeway's S-shaped valley through snowy mountains.
  Two lakes extend from opposite edges, so even infantry must round both bends.
  Each side has five cities at home that earn $2,560 per turn. Two refineries
  sit beside the factory and a third stands at the bend. Together they
  produce 192 fuel per turn. Supply depots sit at both bends and in the center.
  The forward guns can cover the approaches to the central depot on turn one.
  A gun at the depot can reach the refinery at either bend. All buildings
  in the two home bases remain out of range.
- **El Alamein**: large armored forces face off across open desert divided by a
  broken mountain ridge. Gaps funnel vehicles into exposed approaches, while
  scattered supply and fuel depots reward control of the passes.
- **Blood Gulch**: opposing base depots in a grassy canyon with curved,
  uneven walls, winding flank shelves, and exaggerated central hill spurs.
  Broad clearings surround both bases, connected by an open middle route.
  Forest patches along the walls provide concealed hiding spots. Two additional
  supply depots sit on the northern and southern flanks of the middle field,
  roughly where the original map's teleporter exits are. Each base has supply,
  fuel, and a fortress.
- **Sidewinder**: a snowy horseshoe inspired by Halo, hemmed in by mountains.
  A long road follows the southern bend, with a shorter route through the central
  woods. Exposed vehicle routes compete with slower concealed approaches;
  scattered supply and fuel depots support both.
- **Frostbend**: a smaller snowy horseshoe inspired by Sidewinder, with a
  wooded saddle across the middle and a long convoy road around the south.
  Each side has a rear supply and fuel depot. Contested supply depots sit
  in the saddle and at the bend, with a fuel depot at the southern tip.
- **Black Forest**: two irregular clearings separated by thick forest, inspired
  by Age of Empires. Scattered trees and small grass pockets soften sections of the
  tree line, offering concealed infiltration positions. A narrow, winding
  open passage leads to the central fuel depot. Five supply depots support each
  side, including one in a separate glade reached through a thin woodland neck.
  Each player has ten infantry, six field guns, two trucks, and one tank. Forest
  remains traversable for slow concealed flanking. The winding passage is the
  only continuous open-ground route.

Map themes (green forest, desert, and snow) change the appearance of ground,
hills, and forests without changing terrain types, movement costs, or sight.
El Alamein uses the desert theme; Supply Point and Blood Gulch use
green forest, as does Black Forest. Sidewinder uses dedicated textured snow ground
and snowy hill artwork, with brightened, desaturated forests. Ridges use the
existing traversable hill rules. Supply depots provide finite provision stocks for automatic
replenishment and explicit crate loading; Ridgeway also has fuel depots.
