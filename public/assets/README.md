# Runtime sprite assets

The board images, desert SVG, and small illustrated order-menu experiment exports are committed. Normal builds use
these exports directly. Source artwork, prompts, previews and obsolete exports
are retained locally and ignored by Git; back them up separately. The scripts in
`tools/` and `make sprites` can regenerate exports when the local `artwork/`
directory is available. A fresh clone does not include that directory.

- `collision-burst-anime-v1.png`: transparent 640 × 320 collision effect,
  downscaled from the approved built-in imagegen illustration. The battlefield
  centers its painted flash between the units and aligns the two-tile image
  with their contact axis. The original PNG is in
  `artwork/effects/collision-burst-v1/`.

- `fightlines-logo-v1.png`: transparent 2146 x 732 home-page wordmark, created
  with built-in imagegen. Tall italic ivory lettering sits over a thick yellow
  underline, with a flush g descender and a small explosion at the right.
  Local approved variations and prompts are retained in `output/imagegen/`.
- `creator-portrait.jpg`: user-supplied 828 x 949 creator portrait, moved unchanged
  from `IMG_1544.jpg`. The shared About dialog preserves its original proportions.
- `omar-bradley-cutout-v1.png`: transparent monochrome portrait extracted from
  the supplied Omar Bradley photograph with built-in imagegen. The home page
  displays it as subdued decoration after the logo enters. The source photograph,
  generated master, and exact extraction prompt are retained locally in
  `artwork/home/omar-bradley/`.
- `home-battlefield-{snow,desert,logistics}-v1.png`: the three user-supplied
  battlefield screenshots from October 14, 17, and 18, 2026, copied unchanged.
  The home page applies a dark green monochrome filter, feathered mask, and slow
  staggered drift/fade cycle in CSS after its entrance animation.
- `misc_sheet.png`: 16 x 464 legacy atlas, with 16px cells. Selection corners
  use row 2. Copied from the original FightLines sprite sheet.
- `terrain-grass-illustrated-v2.png`: opaque grass tile, rendered in each grass-map cell.
- `roads-illustrated-v1/`: transparent straight, corner, T-junction, and crossroads
  sprites over themed ground. Stored road terrain selects the sprite and a fixed
  rotation. Junction arms reuse the approved straight sprite's shoulders and lane
  markings. Built-in imagegen supplied the painted artwork; local masters and
  prompts are in `artwork/terrain/illustrated/roads-v1/`. The terrain exporter copies
  `straight.png`, `corner-v2.png`, `t-junction-v2.png`, and `crossroads-v2.png`.
- `terrain-snow-plains-illustrated-v1.png`: opaque painted snow ground with cool
  blue-gray wind ripples, shallow drifts, and sparse exposed dormant grass and
  stones. Shared by snowy board tiles, editor previews, and terrain inspection,
  without a brightness filter. Built-in imagegen produced the master and exact
  prompt in `artwork/terrain/illustrated/snow-v1/`; the terrain exporter copies it.
- `terrain-desert.svg`: editable sandy floor used under every desert-themed cell,
  including El Alamein.
- `terrain-hills-illustrated-v7.png`, `terrain-hills-snow-illustrated-v7.png`, and
  `terrain-hills-desert-illustrated-v7.png`: transparent green, snow, and desert hill
  overlays, generated with built-in imagegen on October 14, 2026. Each fills its
  square with one larger rounded hill surrounded by four smaller hills, two in front and two behind, with a balanced silhouette, muted ground-matching colors,
  and soft slope shading. Sources and exact prompts are in `artwork/terrain/illustrated/v7/`;
  `tools/build-terrain-sprites.cjs` exports all three without additional color filters.
- `terrain-forest-illustrated-v3.png`: transparent illustrated forest overlay.
- `terrain-water-illustrated-v1.png`: opaque 2048 × 1024 atlas with 32 frames
  in eight columns and four rows of 256px cells. The approved painted crest
  lifecycle rebuild forms, advances, breaks, and dissolves individual waves.
  Board, editor, and inspector animate the atlas with direct 1.92-second stepped
  transforms, without inherited frame variables on the application shell.
  `water-animation.js` aligns newly created sprites to an invisible CSS timeline;
  it does not advance animation frames. Terrain tiles with matching fog and
  destination-dimming treatment share a filter group; overlays retain their
  separate appearance rules.
  Combat/loss focus pauses sprites and timeline; reduced motion holds frame one.
  `combat-backdrops-anime-v1/water.png`
  is the matching still for indirect-fire impacts. Local masters, generation
  prompts, and metadata live in `artwork/terrain/illustrated/water-v1/`;
  `tools/build-terrain-sprites.cjs` copies both runtime exports.
- `coast-illustrated-v1/`: gentle sandy water edges and opaque beach ground.
  Generated with built-in imagegen
  on October 21, 2026 in the established detailed 1980s anime background style.
  The beach edge faces north and keeps genuine alpha beyond the shore.
  Beach corners bend the straight beach edge through a quarter turn,
  preserving its sand, foam, and shallow-water depth at both adjoining edges.
  The renderer rotates them from neighboring terrain, while
  animated water stays beneath. Beach combat and impact scenes use
  `combat-backdrops-anime-v1/beach-ocean.png`. Sources and generation requests live
  in `artwork/terrain/illustrated/coast-v1/`; the terrain exporter copies them.
- `coast-illustrated-v2/`: directional cliffs for a fixed camera looking from
  the south. `cliff-front-edge.png` exposes a tall wall when water is south of land;
  `cliff-back-edge.png` is a thin bottom-edge rim when water is north of land.
  A narrow left-edge side sprite and front/back corner sprites are mirrored for
  the opposing side, preserving downward elevation rather than rotating faces.
  Artwork stays within each water cell. Built-in imagegen created the variants
  from the original cliff references; masters and exact prompts are saved in
  `artwork/terrain/illustrated/coast-v2/`. The terrain exporter copies all five.

Intact map buildings fill a 216px square frame with a 20px transparent margin
on all four sides of each 256px tile. Ruins share the foundation width and
bottom margin of intact buildings.

- `supply-depot-illustrated-v1.png`: neutral concrete building with a rounded
  barrel-vault roof.
- `destroyed-depot-illustrated-v1.png`: shared wreckage for destroyed supply and
  fuel depots: a dark blast crater ringed by shattered concrete and twisted steel,
  with no recognizable original building. Built-in imagegen matched the depots'
  elevated front view and painted anime style. The revised wreckage follows four
  broken sides and corners of a square foundation instead of an oval rim.
  Its front edge rests on the intact depots' foundation line. Map,
  inspector, and depot strike scenes use the same sprite. The local master and
  exact edit prompt are `artwork/buildings/illustrated/destroyed-depot-v2.png`
  and `destroyed-depot-v2-prompt.txt`; the v1 runtime filename remains stable.
- `city-central-tower-v2.png` and its `-red` and `-blue` variants: a three-tower
  city in a transparent 256px cell. The red and blue roofs and façades identify
  the owning side on the battlefield, in the editor and in combat. See the
  [city sprite prompts](../../design/buildings/city/PROMPTS.md) for the art sources.
- `city-central-tower-destroyed-v1.png` and its `-red` and `-blue` variants:
  city ruins with collapsed floors and a broken central tower. Team paint
  stays visible on the surviving façades. Each transparent 256px cell
  matches the intact city's foundation width and baseline.
- `factory-flat-pitched-roof.png` and its `-red` and `-blue` variants: a
  sloped-roof factory with dark charcoal windows and a loading door. All three
  sprites share the same glass. The team variants carry their wall color onto
  the smokestack. The revised masters are in `artwork/buildings/illustrated/`.
  Destroyed factories use the shared building wreckage, and factory
  impacts use the depot's industrial yard backdrop.
- `refinery-left-flare.png` and its `-red` and `-blue` variants: a group of
  process columns, exposed pipes, and a left-side flare tower. The painted
  columns, front pipe, and tank identify the owner. Destroyed refineries use
  the shared building wreckage. The ImageGen masters and prompts are in
  [the refinery design files](../../design/buildings/refinery/PROMPTS.md).
- `fortress-illustrated-v2.png`: neutral reinforced-concrete fortress with thick
  solid sloping walls and an open roof fighting deck, protected by angular
  concrete battlements with open-topped firing gaps. Built-in imagegen
  matched the depots' slightly elevated front view and painted anime style.
  Used on the battlefield, in inspection and combat, and by the editor. The
  local master and exact prompt are
  `artwork/buildings/illustrated/fortress-front-v2.png` and
  `fortress-front-v2-prompt.txt`. The earlier export with enclosed firing slits is
  archived locally at
  `artwork/buildings/illustrated/retired/fortress-illustrated-v1.png`, alongside
  the ignored v1 master and prompt in the parent directory. These comparison
  files stay out of Git and the public assets. The building exporter exports
  the v2 master; only v2 is used in gameplay.
- `supply-crate-illustrated-v1.png`: three closed wooden military supply boxes,
  two on the ground and one of equal size on top, almost directly seen from the
  side with shallow visible tops. The stack fills a nearly square silhouette.
  Rough planks and nailed wooden battens, in a transparent 256px
  square cell with a 232px footprint. Neutral material colors and smooth map
  scaling at 75% tile size. The pile represents one supply item.
- `units_illustrated-v4.png`: 1024 x 3072 atlas with four 256px frame columns.
  Rows 0–2 are red/blue/neutral infantry, 3–5 tanks, 6–8 trucks and 9–11 field guns.
  Infantry, tanks and trucks use rigid-part idle loops; field guns use four drawn
  elevation poses. Frames cycle every 400ms with stable unit ID phase offsets.
- `army-infantry-v1/`, `army-tanks-v1/`, and `army-trucks-v1/`: six style atlases
  per unit kind.
  Each 1024 × 512 sheet has four 256px idle frames and red and blue team rows.
  The Features tab switches these atlases on the live board, using the same
  animation clock and facing as the standard atlas. The infantry sheets are
  the team-colored exports from the army infantry idle artwork. The tank
  sheets are the board exports from the tank idle artwork in `design/tanks/`.
  The United States atlas uses the approved
  [v32 master](../../design/tanks/united-states/concept-v32.png).
  The truck sheets use the [red and blue style masters](../../design/trucks/TEAM_COLORS.md).
  Run `node tools/build-army-truck-atlases.cjs` to rebuild them with planted
  wheels and the standard four-pose truck suspension motion.
  Styled trucks hold the first frame in the combat theater, just like default
  trucks. On the board, styled trucks cycle through the four poses unless
  reduced motion is enabled.

Terrain, buildings and units use smooth scaling. Selection corners use pixelated
rendering. Eastern units are mirrored to face west. Depots have no ownership
outlines or team labels. The illustrated assets were generated and edited with
built-in imagegen on October 6–7, 2026.

## Pack horse still

`pack-horse-illustrated-v1.png` is a transparent 1536 x 1024 still sprite of an
olive-uniformed infantryman leading a powerful bay draft horse carrying military
supplies. Built-in imagegen created the detailed 1980s anime illustration on
November 4, 2026. The original generated alpha is preserved. The local master
and exact prompt are `artwork/units/illustrated/pack-horse-v1/neutral.png` and
`prompt.txt`. This standalone asset is not yet selected by gameplay rendering.

`pack-horse-illustrated-v2.png` is a fresh 1536 x 1024 drawing with a normal
pack horse, taller and more compact proportions, and additional military supplies.
Built-in imagegen created it on November 4, 2026, preserving generated alpha.
Its local master and exact prompt are in `artwork/units/illustrated/pack-horse-v2/`
as `neutral.png` and `prompt.txt`. It is also a standalone still.

## Tank firing animation

The earlier `tank-firing-rigged-v1/{red,blue}.png` are 1536 x 512 atlases with
eight 384 x 256 cells in four columns and two rows. The original 256px tank begins
16px from each cell's left edge; the remaining width holds its muzzle effects.
Frames use rigid parts of the approved team masters, with pixel-identical treads,
small suspension recoil, a short barrel slide, and an exactly matching return pose.
The firing frames last 45, 65, 85, 100, 110, and 120ms before returning to rest;
the theater supplies anticipation, firing stagger, and hit timing.

Run `node tools/build-tank-firing.cjs` to rebuild that earlier study
from local masters under `artwork/units/illustrated/rigged/` and the separately
generated flash/smoke sources in `artwork/units/illustrated/combat-theater/tank-firing-effects-v1/`.
The approved orange-red and sky-blue tank masters are the base color references
for future illustrated teams; UI palette swatches remain separate.

The active combat-theater tank atlases are `tank-firing-drawn-v6/{red,blue}.png`:
2240 x 576 with ten 448 x 288 cells in five columns and two rows. The sequence is
ready, ignition, sharp backward rock, peak rock with smoke, return, damped return,
settled dust, drifting dust, last dust, and matching rest. Ignition precedes the
hull rock by 30ms; the hull returns to level by 370ms while dust spreads and
thins through 1050ms. There is no anticipation dip or forward overshoot.

The barrel uses one original ready-pose bitmap in every frame, with translation
and rotation only. Its length, diameter, and ring spacing never change. Existing
muzzle effects follow its fixed tip. Complete generated hull/effects drawings,
registration metadata, the common barrel, and generation prompts are retained in
`artwork/units/illustrated/combat-theater/tank-firing-drawn-v6/neutral/`.
Run `node tools/build-tank-firing-drawn.cjs` to rebuild its transparent
1792 x 1152 frames, atlas, contact sheet, and normal/slow preview GIFs.

Built-in imagegen produces the team palette references using the approved
orange-red and sky-blue tank masters. The exact prompts live in
`tank-firing-drawn-v6/team-prompts.json`, with the references in
`{red,blue}/color-reference.png`. A color-only palette transfer applies those
colors to the approved neutral pixels, preserving alpha, every silhouette,
and the fixed barrel. Metal wheels/tracks, glass, the amber lamp, muzzle flash,
smoke, and dust retain their material colors. Red keeps the olive cargo cylinder;
blue paints it blue, matching the original team masters. Run
`node tools/build-tank-firing-teams.cjs` to export the runtime atlases and
team previews. Both exporters are included in `make sprites`.

Final rest matches the ready cell exactly. Gameplay replaces preview holds with
the shared theater clock: ignition at 0ms, rock at 30ms, and final rest at 1050ms.
The track anchor at (155.75,255.5) aligns with the static portrait's center and
footing; both sides mirror toward the opponent. Reduced motion retains the
ordinary static portrait. Live games and logged replays share this sequence and
its synchronized sound, impact, and close timing. Earlier v1–v5 studies remain
locally for comparison; the committed v3 atlases are retained as earlier artwork.

### Amazon Corporate

`army-tank-firing-v1/amazon-corporate-{red,blue}.png` uses the same cell
geometry, track anchor, and playback clock as the standard tank. Eight
ImageGen drawings cover ready, ignition, recoil, and settling dust. The
export holds the last dust drawing for two cells and copies the ready drawing
for the final rest. Both team palettes use the same geometry. The Amazon
Corporate feature applies this art to tanks controlled by the current player
in live games, including playback. Reduced motion uses the ready drawing.

The source sheet, generation prompt, atlas exporter, and review GIFs are
under `artwork/units/illustrated/combat-theater/amazon-corporate-firing-v1/`.

## Illustrated supply crate

The supply crate was generated and revised with built-in imagegen on
October 12, 2026. Its construction uses ordinary planks and wooden braces,
with small nail heads as the only metal.
Its local master and exact prompt are in `artwork/supplies/illustrated/`.
`node tools/build-building-sprites.cjs` (also included in `make sprites`)
exports the depots, fortress, shared wreckage, and freight. The
`exportBuilding` function also supports manual exports for the city and factory.
Set `ruined: true` for wreckage to preserve its aspect ratio at the shared
foundation width.

## Illustrated order icons

`orders-anime-v1/` contains eight transparent 128px order icons, displayed at
1.875rem. The original SVG comparison source is preserved locally in `artwork/commands/`.
Ambush depicts a concealed field gun and is shared by infantry, tanks, and field guns.
Built-in imagegen produced the high-detail 1980s military anime illustrations;
local masters and exact prompts are in `artwork/commands/anime-v1/`.
Run `node tools/build-order-icons.cjs` to export those local masters again.

The sabotage icon depicts bundled red demolition charges and an olive-green
detonator with a brass plunger. Built-in imagegen produced its transparent
1980s military anime illustration on October 23, 2026. Its local master and exact
prompt are `artwork/commands/anime-v1/sabotage.png` and `sabotage-prompt.md`.
The infantry sabotage order uses this asset in the order menu and guide.

## Illustrated death marker

`death-skull-illustrated-v1.png` is a transparent 256px cell containing a detailed
1980s anime-style skull and crossbones. Exhaustion theaters pulse it over each
formation figure before the formation vanishes. Map casualties reuse the six `combat-impact-side-anime-v2` explosion frames, with the sprite
vanishing beneath the blast. Built-in imagegen produced the local skull
master and prompt in `artwork/effects/illustrated/`. Run
`node tools/build-effect-sprites.cjs` (also included in `make sprites`) to export it.

## Illustrated attack direction marker

`attack-marker-illustrated-v1.png` is a transparent crimson striking arrow with
dark ink edges, painted bevels, and a compact ivory impact glint. It appears at
the facing edge of ambushing units, slightly beyond their cell, and rotates to
each cardinal direction. Selection brightens the artwork; the existing pulse
and reduced-motion behavior apply. Built-in imagegen produced the approved
master and prompt in `artwork/effects/illustrated/attack-marker/`.
`node tools/build-effect-sprites.cjs` trims transparent padding and exports it
with a maximum dimension of 128px, preserving its aspect ratio.

## Combat theater backdrops

`field-gun-portraits-anime-v1/` contains transparent 1600 x 640 neutral, red,
and blue field-gun portraits with long barrels and full-length grounded split
trails. Each portrait shows a chief directing from the rear, one loader carrying
a round between the trails, a gunner, and an assistant gunner. The combat theater
and right-panel inspector share these static portraits;
the map retains its compact animated atlas sprites. `View.UnitSprite` owns portrait
selection, proportions, and facing. Field-gun formations use wider staggered
placements while retaining the existing health counts and casualty timing.
Built-in imagegen produced the neutral master and color-only team edits. Local
masters and prompts are in `artwork/units/illustrated/combat-theater/field-gun/`.
The active masters are `neutral-v4-loader-inside.png`, `red-v2-crew.png`, and
`blue-v2-crew.png`; team edits preserve the loader's placement between the trails.
Run `node tools/build-field-gun-portraits.cjs`, also included in `make sprites`,
to regenerate the exports without changing their aspect ratio.

The initial rigid-part neutral firing animation study is rebuilt with
`node tools/build-field-gun-firing.cjs`. It uses the approved neutral portrait's
original pixels, sliding the exposed barrel along its bore axis into the fixed
sleeve and returning slowly. Crew, wheel, trails, shield, sleeve, and lower recoil
cylinder remain fixed. It reuses the tank's illustrated flash and side smoke.
Ten transparent 2080 x 800 frames, a four-column sheet, timing/rig metadata, and
a looping matte GIF are exported locally to
`artwork/units/illustrated/combat-theater/field-gun-firing-rigged-v1/neutral/`.
This study does not yet replace the static gameplay portraits.

The subsequent fully drawn neutral attack uses eight separately generated
complete images: ready, firing signal, brace, muzzle flash, maximum recoil,
return, recovery, and settle. The chief signals and ducks, the loader braces with
the shell, and both gunners react around the recoiling barrel/breech assembly.
Built-in imagegen generated these drawings; exact prompts and sources live in
`artwork/units/illustrated/combat-theater/field-gun-firing-drawn-v2/neutral/`.
Run `node tools/build-field-gun-firing-drawn.cjs` to register each complete drawing
against its main wheel and export eight transparent 2048 x 736 frames, a
four-column sheet, timing metadata, and normal/slow looping matte GIFs there.
Registration scales and translates whole images; it does not animate cutout
parts. The same exporter retains an ignored neutral reference atlas under the
runtime asset directory. Color-only red and blue edits of a two-column,
four-row neutral sheet are stored beside the neutral sources as `{red,blue}/source.png`,
with their exact built-in imagegen prompts in `team-prompts.json`.
`node tools/build-field-gun-firing-teams.cjs` packs these edits into the committed
`field-gun-firing-drawn-v2/{red,blue}.png` runtime atlases at 4096 x 736, each with
eight 1024 x 368 cells. Both exporters are included in `make sprites`.
Crew uniforms, helmets, and painted gun metal match the static team portraits;
skin, leather, brass, rubber, flash, smoke, and dust retain their material colors.
Each side uses its own team artwork, mirrored toward its opponent.
The renderer aligns its wheel to the static portrait's wheel,
retains the ready/final drawings while the theater holds, and plays the middle
signal-through-recovery sequence once in 840ms. Its muzzle flash starts at 320ms.
Static team portraits remain in nonfiring scenes and under reduced motion.

`combat-backdrops-anime-v1/` contains opaque 1536 x 1024 painted 1980s
anime backdrops. Forest, hills, mountains, and plains each have green, snow, and desert
variants. Snow plains use `tundra-plains.png`. Forest clearings are enclosed by
nearby trees; hill firing ledges sit among local ground contours. All provide
open footing for staggered unit formations. Mountain scenes place the firing
ledge among steep rocky peaks, with matching snow and desert variants.

`road.png` is an additional opaque 1536 x 1024 backdrop shared by all road shapes
on grass and desert maps. It looks across an empty sunbaked Los Angeles/Phoenix-style
freeway, with worn lane markings, nearby concrete barriers, and minimal distant
scenery. Built-in imagegen created it on October 23, 2026, using the plains and
desert-hills backdrops as style references. Its local master and exact generation
prompt are `artwork/combat/backdrops/anime-v1/road.png` and `road-prompt.txt`.
`snowy-road.png` preserves that composition for snow maps, adding settled snow
on the concrete barriers and shoulders, packed snow and slush across the lanes,
and cool winter shading. Built-in imagegen created this seasonal edit using
`road.png` as the target and `snowy-hills.png` as a snow-palette reference.
The local master and exact edit prompt are in the same source directory as
`snowy-road.png` and `snowy-road-prompt.txt`.

`depot.png` is an opaque 1536 x 1024 industrial loading yard shared by supply
and fuel depot tiles on grass and desert maps. Warehouses, wooden crates, drums,
and storage tanks line the rear against open sky, with no distant terrain,
leaving open concrete for unit formations.
Built-in imagegen created it on October 23, 2026. Its local master and exact
generation prompt are `artwork/combat/backdrops/anime-v1/depot.png` and
`depot-prompt.txt`. The final built-in imagegen edit removed the background hills
and vegetation; its exact prompt is `depot-no-terrain-prompt.txt`, alongside the
master. The combat theater also uses it for empty indirect-fire
impacts on depot tiles, including scenes with transparent trench overlays.

`snowy-depot.png` preserves that industrial composition for snow maps, adding
settled snow on roofs, crates, tanks, and ledges, with packed snow and icy patches
across the open yard. The buildings meet the sky directly, with no distant
terrain or vegetation. Built-in imagegen made this seasonal edit from `depot.png`
using `snowy-road.png` as a winter palette reference. Its local master and exact
edit prompt are `artwork/combat/backdrops/anime-v1/snowy-depot.png` and
`snowy-depot-prompt.txt`.

`refinery.png` shows the refinery's left flare tower, silver process columns
and yellow pipes across an open concrete yard on grass and desert maps.
`snowy-refinery.png` keeps the same layout under snow. Units and empty
indirect-fire impacts on refinery tiles use these scenes. The separate
building strike and sabotage scenes show the building over its terrain.
Built-in imagegen used the depot yard and neutral refinery sprite for the
first painting, then widened the view to keep the flame visible in the theater.
The local prompts are `refinery-prompt.txt`, `refinery-reframe-prompt.txt`,
and `snowy-refinery-prompt.txt` alongside the masters.

`city.png` shows contemporary shops, apartments and a pedestrian lane
on grass and desert maps. `snowy-city.png` adds snow on the sidewalk
and glass balconies. Both 1536 x 1024 paintings put the asphalt road
in the bottom third of the frame and share the same formation settings.
Built-in imagegen adapted the earlier cobblestone street, reframed the
buildings, then made the winter version. The local prompts are
`city-modern-prompt.txt`, `city-modern-framing-prompt.txt` and
`snowy-city-modern-prompt.txt` alongside the masters.

`ruined-city.png` and `snowy-ruined-city.png` show the same street after
the city reaches zero HP. Both retain the original road height and formation
settings. ImageGen used `city.png` for the ruins and the ruins for the snow
variant. The matching `-prompt.txt` files sit alongside the local masters.

`Game.View.CombatTheater` selects scenery using each participant's occupied building
or terrain and the map theme. Local masters and generation/edit prompts are under
`artwork/combat/backdrops/anime-v1/`. Export them with
`node tools/build-combat-backdrops.cjs`, also included in `make sprites`.

## Combat theater side impact

`combat-impact-side-anime-v2/` contains six transparent 512px frames.
Projectile approach and contact each last 10ms; the impact flash takes 30ms
and the pressure blast 30ms. The two clearing frames take just 20ms together.
The full sequence takes 100ms. Casualty sprites remain intact through the
approach, fading beneath the impact from 20ms to 50ms. Strikes mirror
toward each combatant from the opponent's side. Reduced motion uses the
steady peak-impact frame.

Built-in imagegen produced the added approach frame and exact edit prompt in
`artwork/combat/explosion/side-anime-v2/`; the five following frames come from
`artwork/combat/explosion/side-anime-v1/sheet.png`, omitting its last shockwave.
Run `node tools/build-combat-explosion.cjs`, also included in `make sprites`,
to export the runtime frames. Earlier variants remain in
`combat-impact-side-anime-v1/` and `combat-explosion-anime-v1/`.

## Mountain terrain

`terrain-mountains-illustrated-v1.png`, `terrain-mountains-snow-illustrated-v1.png`,
and `terrain-mountains-desert-illustrated-v1.png` are transparent 1254px square
overlays for green, snow and desert themes. Built-in imagegen created the approved
green master and biome variants. Local masters and prompts are in
`artwork/terrain/illustrated/mountains-v1/`; `tools/build-terrain-sprites.cjs`
exports them alongside the other terrain.

## Illustrated targeting sight

`target-sight-illustrated-v1.png` is a transparent 256px square cell with an
open-center ivory, amber, and crimson gunsight in the detailed 1980s illustrated
anime style. It previews the hovered or focused indirect-fire square and marks
saved targets above board artwork. Built-in imagegen produced the approved
master in `artwork/effects/illustrated/target-sight/target-sight-v1.png`.
`node tools/build-effect-sprites.cjs` exports it with 12px transparent margins.

## Entrenched infantry

`combat-trench-overlay-anime-v2/red.png` (1942 x 809) and `blue.png`
(1944 x 809) are transparent combat-theater overlays: four muscular infantry
with the same angular faces, ink outlines, uniforms, and team palettes as the
existing infantry sprites, aiming right from a short timber-reinforced trench.
Sandbags, soil, wood, skin, and rifles retain their natural colors. Built-in
imagegen produced the revised drawing and team recolors; local masters and
prompts are in `artwork/combat/trench-overlay-anime-v2/`. The generated alpha
channels are preserved without further image processing.

`combat-trench-overlay-anime-v2/empty.png` (1945 x 809) removes all infantry
and weapons from the same trench, retaining its transparent background, framing,
sandbags, earth and timber. Built-in imagegen edited the red overlay; the local
master and edit prompt are `artwork/combat/trench-overlay-anime-v2/empty.png`
and `empty-prompt.txt`. Entrenched targets of indirect fire use this shared
empty sprite for both teams, implying the soldiers are sheltering underground.
Confirmed exchanges and observed targets of concealed guns use the same selection.

`CombatFormation` selects the team by player number and places two copies side
by side over the usual combat backdrop. Each defaults to 35% of panel width.
Backdrop review’s **entrenched infantry** preview adjusts and saves both trench
height and size per backdrop. Gameplay and replay use the same placements and
team sprites. `tools/build-combat-backdrops.cjs` exports both overlays.

`infantry-entrenched-v1/red.png` and `blue.png` contain the approved dug-in
infantry in transparent 256px cells. They replace the normal idle atlas cell
while entrenched on the board and in inspector portraits.
`tools/build-entrenched-sprites.cjs` (included in `make sprites`) trims and fits
the local `infantry-dug-in-{red,blue}-v4.png` masters without recoloring them.

## Mixed infantry combat formation

`combat-infantry-v1/` contains transparent red and blue machine-gun team, prone,
kneeling, standing, and two-person bazooka-team PNGs. `Game.View.CombatInfantry`
and `CombatFormation` use one two-man gun team, three prone riflemen, two kneeling riflemen, and one
standing rifleman at full health. The team is one four-HP casualty group; each
rifleman represents two HP. These poses share the theater's existing hit,
exhaustion, facing, and backdrop-calibration behavior in games and replays.
Infantry firing at tanks use four bazooka pairs at full health (four HP per pair),
including recorded return fire. The standing shooter and kneeling loader remain
together through casualties; this formation replaces the static trench soldiers
for anti-tank exchanges.

`bazooka-firing-v1/{red,blue}.png` supplies eight complete drawn poses for those
pairs: ready, brace, launch, backblast, smoke, clearing, wisps, and ready again.
Each atlas has four columns and two rows of 640×512 cells. The whole drawings
are registered on their boots; no body parts are articulated during export.
The firing sequence lasts 800ms per pair, staggered by 90ms, and holds the exact
ready drawing afterward. The last smoky pose uses that same ready drawing under
a separate smoke layer, keeping the launcher geometry fixed as the wisps clear.
Theater impacts wait for the last firing pair and
100ms of travel; reduced motion keeps the ready drawing. `tools/build-bazooka-firing.cjs` exports
the built-in imagegen masters and writes full-size and small animated previews
under `output/imagegen/bazooka-firing-v1/`. Source drawings and generation prompts
are retained locally under `artwork/units/illustrated/combat-theater/bazooka-firing-v1/`.

`node tools/build-combat-infantry.cjs` exports the existing built-in-imagegen
masters in `artwork/units/illustrated/firing-positions-neutral-v1/` (selected
`heavy-machine-gun-team-side-v1-{red,blue}.png`,
`prone-rifleman-{red,blue}.png`, `kneeling-rifleman-{red,blue}.png`, and
`bazooka-team-standing-{red,blue}.png`) plus
the first frame of `artwork/units/illustrated/idle/previous/infantry-{red,blue}.png`
for standing, using the current orange-red and sky-blue artwork rather than the
older darker infantry artwork. Standing frames retain their native 627px square
resolution and transparent margins, without resizing or trimming. The gameplay
SVG frames and scales the figure around its footing. Other poses are trimmed
and resized to 512px wide without recoloring. The bazooka
masters received a built-in imagegen color edit so their pouches, belts, webbing,
backpacks, and canteen covers match the red or blue uniforms, like the other
infantry. Source prompts remain with those local masters, including
`bazooka-equipment-color-prompts.json` for this correction.

The eight `combat-infantry-v1/{standing,kneeling,prone,machine-gun-team}-{red,blue}-firing.png`
variants add the approved generated muzzle flash to those exact team sprites.
The exporter copies the original figure pixels and adds transparent right padding
for the flash (96px for riflemen, 128px for the gun team). SVG rendering retains
the idle image scale, framing, and footing; padding never shrinks the figure.
The formation reserves flash space at the scene edge even on ready frames.
The original built-in-imagegen flash and prompts remain under
`artwork/units/illustrated/firing-flashes-neutral-v1/`.
`CombatInfantry` alternates ready/firing frames for a 1920ms burst, with 40ms flashes,
independent figure phases, 160-200ms rifle cadences, and a 90ms machine-gun cadence.
Only recorded firing participants animate, including return fire and zero damage.
The presentation clock controls pauses and replays; impacts start 100ms after the
burst's midpoint, while infantry keep firing. The theater stays open until firing
and impacts finish, then applies its ordinary automatic-close delay. Reduced motion
keeps the ready drawing. Trenches retain their existing artwork. `AppShell` preloads
both teams' ready/firing images.
