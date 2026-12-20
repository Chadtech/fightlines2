- Trucks should be extremely vulnerable and always take severe damage
- field-gun crews remain exposed regardless of firing readiness; infantry have a ×3 damage multiplier against them
- field guns should obliterate most things, including tanks, except infantry dug into trenches, which they should do very little damage to
- tanks should devastate field guns at direct contact unless the tank is in the firing area of a ready gun that can still fire
- infantry should take little damage when dug in; tank hits deal 75% of their otherwise capped damage
- Units that are not battle ready should pretty much always lose at a great cost. Unready tanks should take big losses to ready infantry
- Ready tanks should have a decisive advantage over infantry in frontal combat. Infantry should barely damage ready tanks except when ambushing their flank or rear.
- Unready units do not establish a front, flank, or rear defense
- Units with less health than their opponent should be less powerful. This should not scale linearly: half the opponent's health gives one-quarter firepower. Equally wounded units retain full firepower against each other.
- Flanking. A unit that is attacking or being attacked head on should do better than a unit being attacked adjacent or behind the direction it is facing.
- Being in hills and forests should give a slight defensive advantage
- If two units end up in direct combat, and one is attacking and the other is ambushing, the ambushing unit should have a slight bonus.
- Mutual frontal attack moves should stop an advance and give both sides time to maneuver or bring up indirect fire.

## Implemented damage model

Damage is deterministic and calculated in Rust for ambushes, attack moves, and indirect fire:

`raw = base power × min(1, attacker HP / target HP)² × matchup × readiness × defender facing × attacker aim × cover × ambush advantage × frontal exchange`

For tanks, cap `raw` at the target's maximum HP, then apply entrenchment (×0.75
against entrenched infantry). For other weapons, apply entrenchment before the
cap. Apply fortress protection (×0.25 when present), then round once and enforce
the minimum hit. Applying tank trench protection after the cap prevents excess
weapon power from erasing the reduction.

The health ratio uses both units' current HP before the volley. A 5 HP attacker
against a 5 HP target has the same weapon power as a 16 HP attacker against a
16 HP target. Against a 10 HP target, that 5 HP attacker has one-quarter power.
Healthier attackers gain no bonus beyond full weapon power, so a 5 HP attacker
can finish a 2 HP target without the old maximum-health penalty.

Round only once at the end; living armed shooters deal at least 1 HP, with damage
capped at the target's maximum HP (currently 16). Damage may exceed remaining HP;
health stops at zero. Trucks cannot shoot. These are initial balance values,
chosen to express the expectations above rather than a fixed outcome table.

| Factor | Value |
| --- | --- |
| Base power | infantry 4, tank 8, field gun 12 |
| Matchup | against trucks ×3.5; infantry against infantry ×1.75, field guns ×3, unready tanks ×2, ready tanks ×0.25; tanks against infantry ×2.5 or field guns ×2; field guns against other combat units ×1.5; otherwise ×1 |
| Exposed defender | ×2 incoming damage for unready units and all field guns |
| Ready defender facing (direct fire only) | infantry/tanks: front ×1; flank ×1.5; rear ×2; unready units and field guns always ×1 |
| Attacker aim | direct fire: front ×1; flank ×0.85; rear ×0.7; indirect fire always ×1 |
| Hills or forest cover | ×0.85 incoming damage |
| Friendly city cover | ×0.75 incoming damage on the surviving city's square, multiplied by terrain cover before the cap |
| Ambush firing on an attack mover | ×1.125 |
| Infantry ambushing a ready tank's flank or rear | ×5 instead of the ordinary ambush factor; applies to all forms of tank readiness |
| Mutual frontal attack move | ×0.5 to both shots when both attack movers fire at each other through both front arcs |
| Entrenched infantry | incoming infantry damage ×0.15; incoming field-gun damage ×0.06 (direct and indirect); tank damage ×0.75 after the damage cap |

Battle readiness means an ambush or stand-ground order, or an attack-move order with enough
supplies to fire while preserving upkeep. An attack mover that already fired
retains its defensive readiness for the turn. Ordinary holds, moves, and rotations
are unready. Stand ground costs the same readiness supplies as ambush but never fires.
Readiness does not grant automatic return fire or change targeting.
Field-gun readiness prepares the weapon to fire but gives its exposed crew no
defensive protection. Guns always take the ×2 exposed-defender multiplier,
regardless of order or approach direction. Their firing direction, coverage,
and tank interception still apply normally.
Cardinal facing uses 90-degree front and rear sectors, including diagonal
boundaries. Other bearings are flank hits. At a right-angle turn, an attack
mover faces diagonally for the last third of the incoming step and the
first third of the outgoing step.
A staircase of at least three alternating perpendicular steps uses a diagonal
heading throughout. For a northeast advance, shots from north and east count
as frontal and apply ×1.25 incoming damage. Shots from south and west are
flanking shots and apply ×1.75. Diagonal headings scale facing and aim with
the angle to the opponent, from straight ahead to directly behind.
Defensive facing applies only to battle-ready
infantry and tanks. An unready tank takes the same damage from every approach direction;
its stored sprite/facing direction does not create combat flanks. Units without
facing also use neutral facing factors.
Indirect fire ignores both participants' facing, always using ×1 for defender
facing and attacker aim. It never receives a flank bonus. Readiness, relative
health, matchup, terrain, friendly city cover, entrenchment, and fortress
protection still apply. All shells in a volley use the city's condition
before impact. Each shell still removes 1 HP from the city itself.
Cover does not override forest concealment. Ambushes use shared visibility or
firing reveals and can fire through intervening terrain within their firing area.
The infantry flank/rear ambush factor replaces the ordinary attack-mover ambush
factor. Unready tanks do not receive the special factor. An exchange with an
ambusher uses the applicable ambush and facing factors at full strength.

An attack mover fires through its current front. When opponents claim the
same square simultaneously, the attack mover can fire at the other claimant
from any approach angle, regardless of who wins the square. After stopping,
it can fire again on each later frontal collision. It uses its chosen final
facing at the destination or its current heading if stopped short. Each new
exchange uses the remaining HP and supplies from the previous one. Readiness
is charged once per turn. Each shot requires enough supplies to cover both
the shot and upkeep. Ambushes retain their one-shot limit.

## Example outcomes

Each row describes one hit. Units have 16 HP, stand on open ground, and face one
another unless the row says otherwise. The attacker aims directly at the target.
A ready defender has an ambush order; an unready defender is holding or moving
normally. Infantry and tank examples use attack-move shots. Field-gun examples
use ambush shots. Readiness does not grant return fire by itself.

| Attacker | Defender and situation | Damage | Defender HP left |
| --- | --- | ---: | ---: |
| Infantry | Unready truck | 16 | 0 |
| Infantry | Unready truck on a hill | 16 | 0 |
| Infantry | Unready tank | 16 | 0 |
| Infantry | Ready tank | 1 | 15 |
| Infantry | Ready tank hit from the flank | 2 | 14 |
| Infantry | Ready tank hit from behind | 2 | 14 |
| Infantry | Unready tank on a hill | 14 | 2 |
| Infantry | Ready tank on a hill | 1 | 15 |
| Infantry | Unready infantry | 14 | 2 |
| Infantry | Unready infantry on a hill | 12 | 4 |
| Infantry | Ready infantry | 7 | 9 |
| Infantry | Ready infantry on a hill | 6 | 10 |
| Infantry | Ready infantry in a friendly city | 5 | 11 |
| Infantry | Ready field gun | 16 | 0 |
| Infantry | Ready field gun on a hill | 16 | 0 |
| Tank | Unready infantry | 16 | 0 |
| Tank | Ready infantry on open ground | 16 | 0 |
| Tank | Ready infantry on a hill | 16 | 0 |
| Tank | Ready infantry in a friendly city | 15 | 1 |
| Tank | Ready entrenched infantry on open ground | 12 | 4 |
| Tank | Unready entrenched infantry | 12 | 4 |
| Tank | Unready tank | 16 | 0 |
| Tank | Ready tank | 8 | 8 |
| Tank | Ready tank hit from the flank | 12 | 4 |
| Tank | Ready tank hit from behind | 16 | 0 |
| Tank | Ready tank on a hill | 7 | 9 |
| Tank | Ready tank in a friendly city | 6 | 10 |
| Tank | Ready field gun approached outside its firing area | 16 | 0 |
| Field gun | Ready tank on open ground | 16 | 0 |
| Field gun | Ready tank on a hill | 15 | 1 |
| Field gun | Ready infantry on open ground, without trenches | 16 | 0 |
| Field gun | Ready infantry in a friendly city | 14 | 2 |
| Ambushing tank | Attack-moving tank, head-on | 9 | 7 |
| Ambushing infantry | Attack-moving tank, head-on | 1 | 15 |
| Ambushing infantry | Ready tank hit from the flank | 8 | 8 |
| Ambushing infantry | Ready tank hit from behind | 10 | 6 |

Hills and forests use the same damage reduction. An ordinary ambush and the
forward check on an uncontested arrival both require an enemy visible to
the attacking side. The forward check acts like a final step for combat.
An attack move in place makes this check before the first step of its
movement phase, including on the turn a unit deploys or dismounts. An
enemy still on attack move can fire back through its current front. A movement
collision can engage a concealed enemy.
Infantry without entrenchment remain exposed to heavy weapons even when ambushing. Ready tanks resist infantry fire particularly
strongly; infantry readiness does not make them effective against prepared armor.
Infantry flank and rear ambushes are the exception: at full health on open ground,
`round(4 × 0.25 × 1.5 × 5) = 8` and `round(4 × 0.25 × 2 × 5) = 10`.
An ambush hit ends the target's movement for the turn. Ambushers covering
another unit fire before the attack mover shoots at that unit. Resolve these
hits together, then use the survivors' remaining HP for the attack. A mover
attacking the ambusher itself exchanges fire in the same volley, including
when its next step leads onto the ambusher's square.
The 16-damage infantry hit against an unready tank applies from every direction.

Attackers with less current HP than their target lose power quadratically.
The defenders in this table all start at 16 HP:

| Attacker and remaining HP | Defender | Damage | Defender HP left |
| --- | --- | ---: | ---: |
| Infantry, 12/16 HP | Unready tank | 9 | 7 |
| Infantry, 8/16 HP | Unready tank | 4 | 12 |
| Infantry, 4/16 HP | Unready tank | 1 | 15 |
| Infantry, 8/16 HP | Unready truck | 7 | 9 |
| Infantry, 8/16 HP | Ready field gun | 6 | 10 |
| Tank, 12/16 HP | Ready tank | 5 | 11 |
| Tank, 8/16 HP | Ready tank | 2 | 14 |
| Tank, 4/16 HP | Ready tank | 1 | 15 |
| Field gun, 8/16 HP | Ready tank | 5 | 11 |

These values are calculated from the factors above, rather than hardcoded
matchup outcomes. Rounding and the minimum 1 HP hit make very small attacks less
smooth. Some complete head-on exchanges on open ground:

- Two full-health tanks ambushing one another each deal 8 damage; both finish at 8 HP.
- Two half-health tanks ambushing one another each deal 8 damage; both are destroyed.
- Two 5 HP tanks ambushing one another each deal 8 damage; both are destroyed.
- A full-health infantry unit and tank ambushing one another deal 1 and 16 damage respectively; the infantry is destroyed and the tank finishes at 15 HP.
- At direct contact, full-health attack-moving infantry deal 1 damage to an ambushing tank. The tank fires for 16 in the same volley, destroying the infantry and finishing at 15 HP, even if the infantry are on a hill.
- A half-health ready field gun and a full-health tank that charges it at direct contact exchange 5 and 16 damage in the same volley. The tank finishes at 11 HP and the gun is destroyed.

Reciprocal shots in the same volley use pre-volley strength.

## Tank and field-gun exchanges

A field gun can stop an attack-moving tank before it reaches contact.
At direct contact, the tank and an eligible ambushing gun share a volley.
On open ground, a full-health tank and a full-health gun can destroy each other
this way.

An ambushing field gun also fires first against an opposing tank ambush when the
tank is observable inside the gun's coverage. Range, cross coverage, visibility,
supply costs, and the once-per-turn shot limit apply.

Every shot in one volley uses health and facing from before that volley. Later
volleys use the surviving units' updated health. Encounter health presentation
continues to accumulate damage across pairs without changing simultaneous fire.

## Entrenchment

Only infantry already on the map can dig in. This exclusive stationary action
costs 4 supplies plus ordinary upkeep, requires that stock before submitting,
and never fires or grants readiness. Protection completes after all combat,
including indirect fire; diggers remain exposed throughout the digging turn.
Holding, ambush, stand ground, and rotation preserve entrenchment with no extra
maintenance. Firing still needs an ordinary ambush order and its supply costs.
Actual movement and boarding clear it; a move blocked before leaving preserves
it. No terrain or abandoned trench persists. Dismounting consumes movement, so
infantry cannot dig in during their unloading turn. Roads, depots, fortresses,
and building wreckage also prevent digging; adjacent squares remain eligible.

Full-health, head-on attacks against ready entrenched infantry on open ground
inflict 1 HP from infantry, 1 HP from a field gun (direct or indirect), and 12 HP
from a tank. Against holding entrenched infantry, infantry deal 2 HP and field
guns deal 2 HP; a full-health tank still deals 12 HP. Tanks retain their ×2.5
infantry matchup, with trench protection reducing the capped hit by 25% before
rounding. Full-health entrenched infantry therefore survive one tank hit with
at least 4 HP. Health, facing, cover, readiness, and the existing minimum 1 HP
hit still apply. Entrenchment changes incoming damage without adding return
fire, range, visibility, or offensive power.
