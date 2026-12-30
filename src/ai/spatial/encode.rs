use super::{ACTION, Example, GLOBAL};
use crate::{
    ai::{distance, memory::Contact},
    combat,
    game_log::Submission,
    map::{Coordinate, Terrain},
    player_number::PlayerNumber,
    scenario::{BuildingKind, Direction, ResourceKind, Scenario, UnitKind},
    turns::CoordinateInput,
    visibility,
};
use std::collections::{BTreeMap, BTreeSet};

type Action = [u8; ACTION];
const ON: u8 = u8::MAX;
fn scaled(n: i32, d: i32) -> u8 {
    (255.0 * n as f32 / d.max(1) as f32).round() as u8
}
fn square(c: &CoordinateInput) -> Coordinate {
    Coordinate::new(c.x as u16, c.y as u16)
}
fn offset(p: Coordinate, dx: i32, dy: i32) -> Option<Coordinate> {
    Some(Coordinate::new(
        u16::try_from(p.x() + dx).ok()?,
        u16::try_from(p.y() + dy).ok()?,
    ))
}
fn kind(k: UnitKind) -> usize {
    match k {
        UnitKind::Infantry => 0,
        UnitKind::Tank => 1,
        UnitKind::FieldGun => 2,
        UnitKind::Truck => 3,
    }
}

struct View<'a> {
    board: &'a Scenario,
    side: PlayerNumber,
    visible: BTreeSet<Coordinate>,
    contacts: &'a [Contact],
}

impl View<'_> {
    // Channels are shared by all squares, with an all-zero off-board border.
    fn channels(&self, p: Coordinate) -> [u8; 48] {
        let mut c = [0; 48];
        let Some(t) = self.board.map.tile_at(p) else {
            return c;
        };
        c[match t {
            Terrain::Plain => 0,
            Terrain::Road(_) => 1,
            Terrain::Hills => 2,
            Terrain::Forest => 3,
            Terrain::Water => 4,
            Terrain::Mountains => 5,
            Terrain::Beach => 6,
        }] = ON;
        c[7] = u8::from(self.visible.contains(&p)) * ON;
        for u in &self.board.units {
            let Some(pos) = u.board_position() else {
                continue;
            };
            let own = u.player_number() == self.side;
            let d = distance(p, pos);
            let index = usize::from(!own);
            if d == 0 {
                c[8 + 4 * index + kind(u.kind())] = ON;
                // Projected enemy records can retain hidden resource values.
                if own {
                    c[16] = scaled(u.hit_points().current(), 16);
                    c[17] = scaled(u.supplies().current(), u.supplies().maximum());
                    if let Some(f) = u.fuel() {
                        c[18] = scaled(f.current, f.maximum);
                    }
                    c[19] = scaled(self.board.passenger_count(u.unit_id()) as i32, 4);
                    c[20] = scaled(u.supply_cargo.len() as i32, 4);
                }
            }
            let rules = combat::rules(u.kind());
            // Potential direct lines and artillery disks, without assuming
            // enemy ammunition or a particular order.
            if d > 0 && d <= rules.range && (pos.x() == p.x() || pos.y() == p.y()) {
                c[21 + index] = ON;
            }
            if combat::within_indirect_range(pos, p, rules.indirect_range) {
                c[23 + index] = ON;
            }
            if u.kind().is_combat() {
                c[25 + index] = c[25 + index].max(scaled(20 - d, 20));
            }
        }
        for contact in self.contacts {
            let d = distance(p, contact.position);
            if d == 0 {
                c[27] = ON;
            }
            c[28] = c[28].max(scaled(16 - d, 16));
        }
        for b in &self.board.buildings {
            let owner = usize::from(b.owner != Some(self.side));
            let d = distance(p, b.position);
            if b.kind == BuildingKind::Factory && !b.is_destroyed() {
                c[29 + owner] = c[29 + owner].max(scaled(48 - d, 48));
            }
            if d != 0 {
                continue;
            }
            c[match b.kind {
                BuildingKind::Factory => 31 + owner,
                BuildingKind::Refinery => 33 + owner,
                BuildingKind::City => 35 + owner,
                BuildingKind::Supply => 37,
                BuildingKind::Fuel => 38,
                BuildingKind::Fortress => 39,
            }] = ON;
            if b.stock_visible {
                c[40] = scaled(b.stock.current, b.stock.maximum);
                c[41] = ON;
            }
            c[42] = scaled(b.hit_points().current, b.hit_points().maximum);
        }
        for u in &self.board.factory_units {
            if u.factory == p && u.belongs_to(&self.board.buildings, self.side) {
                if u.turns_left == 0 {
                    c[43 + kind(u.kind)] = ON;
                } else {
                    c[47] = ON;
                }
            }
        }
        for cargo in &self.board.supply_crates {
            if cargo.position == p {
                c[if cargo.stock.kind == ResourceKind::Fuel {
                    38
                } else {
                    37
                }] = ON;
            }
        }
        c
    }

    fn context(&self, turn: i32) -> [u8; GLOBAL] {
        let mut out = [0; GLOBAL];
        out[0] = scaled(turn, 100);
        out[1] = scaled(self.board.purse(self.side).dollars(), 32768);
        out[2] = scaled(
            self.board.cash_income(self.side).map_or(0, |v| v.dollars()),
            4096,
        );
        out[3] = scaled(self.contacts.len() as i32, 12);
        for u in &self.board.units {
            let i = 4 + 4 * usize::from(u.player_number() != self.side) + kind(u.kind());
            out[i] = out[i].saturating_add(24);
        }
        for u in &self.board.factory_units {
            if u.belongs_to(&self.board.buildings, self.side) {
                let i = 12 + usize::from(u.turns_left > 0);
                out[i] = out[i].saturating_add(24);
            }
        }
        out[14] = scaled(
            self.board
                .buildings
                .iter()
                .filter(|b| {
                    b.owner == Some(self.side)
                        && b.kind == BuildingKind::Refinery
                        && b.stock_visible
                })
                .map(|b| b.stock.current)
                .sum(),
            8192,
        );
        out[15] = scaled(
            self.visible.len() as i32,
            self.board.map.width() * self.board.map.height(),
        );
        out
    }
}

fn face(
    events: &mut Vec<(Coordinate, Action)>,
    p: Coordinate,
    dir: Option<Direction>,
    a: &mut Action,
) {
    let Some(d) = dir else {
        return;
    };
    let (i, dx, dy) = match d {
        Direction::North => (0, 0, -1),
        Direction::East => (1, 1, 0),
        Direction::South => (2, 0, 1),
        Direction::West => (3, -1, 0),
    };
    a[4 + i] = ON;
    if let Some(target) = offset(p, dx, dy) {
        let mut aim = *a;
        aim[8] = ON;
        events.push((target, aim));
    }
}

fn freight(a: &mut Action, load: Option<i32>, fuel: Option<i32>, pickup: Option<ResourceKind>) {
    a[9] = scaled(load.unwrap_or_default(), 4);
    a[10] = scaled(fuel.unwrap_or_default(), 2048);
    if let Some(k) = pickup {
        a[if k == ResourceKind::Fuel { 11 } else { 12 }] = ON;
    }
}

fn actions(board: &Scenario, plan: &Submission) -> Vec<(Coordinate, Action)> {
    let mut events = Vec::new();
    for order in &plan.orders {
        let Some(u) = board.units.iter().find(|u| u.id() == order.unit_id) else {
            continue;
        };
        let path: Vec<_> = order.path.iter().map(square).collect();
        let (Some(&from), Some(&end)) = (path.first(), path.last()) else {
            continue;
        };
        let mut a = [0; ACTION];
        a[kind(u.kind())] = ON;
        freight(
            &mut a,
            order.load_crates,
            order.refinery_fuel,
            order.pickup_ground_freight,
        );
        a[13] = scaled(path.len() as i32 - 1, 12);
        a[14] = scaled(end.x() - from.x() + 12, 24);
        a[15] = scaled(end.y() - from.y() + 12, 24);
        a[16] = scaled(u.hit_points().current(), 16);
        a[17] = scaled(u.supplies().current(), u.supplies().maximum());
        if let Some(f) = u.fuel() {
            let used = u.fuel_movement_cost(&board.map, &path, board.passenger_count(u.unit_id()));
            a[18] = scaled(f.current - used, f.maximum);
            a[19] = scaled(used, f.maximum);
        }
        for (i, flag) in [
            order.attack_move,
            order.ambush,
            order.stand_ground,
            order.dig_in,
            order.sabotage,
        ]
        .iter()
        .enumerate()
        {
            a[20 + i] = u8::from(*flag == Some(true)) * ON;
        }
        if let Some(target) = &order.indirect_fire {
            a[25] = ON;
            let mut shell = a;
            shell[26] = ON;
            events.push((square(target), shell));
        }
        if let Some(cargo) = &order.factory_cargo {
            a[27] = scaled(cargo.crates, 4);
            a[28] = scaled(cargo.passengers.len() as i32, 4);
        }
        for cargo in order.unloads.iter().flatten() {
            if let Ok(p) = cargo.destination_coordinate() {
                let mut unload = a;
                unload[29] = ON;
                events.push((p, unload));
            }
        }
        for cargo in order.crate_unloads.iter().flatten() {
            let mut unload = a;
            unload[30] = ON;
            events.push((square(&cargo.destination), unload));
        }
        a[43] = scaled(board.passenger_count(u.unit_id()) as i32, 4);
        a[44] = scaled(u.supply_cargo.len() as i32, 4);
        if from != end {
            let mut origin = a;
            origin[31] = ON;
            events.push((from, origin));
            if path.len() > 2 {
                let mut middle = a;
                middle[45] = ON;
                events.push((path[path.len() / 2], middle));
            }
        } else {
            a[32] = ON;
        }
        face(&mut events, end, order.direction, &mut a);
        a[33] = ON;
        events.push((end, a));
    }
    let factory = &plan.factory_orders;
    for p in &factory.purchases {
        let mut a = [0; ACTION];
        a[34] = ON;
        a[p.product.unit_kind().map_or(35, kind)] = ON;
        a[36] = scaled(p.product.cost(), 8192);
        events.push((square(&p.factory), a));
    }
    for deployment in &factory.deployments {
        let mut a = [0; ACTION];
        a[37] = ON;
        if let Some(u) = board
            .factory_units
            .iter()
            .find(|u| u.id.to_string() == deployment.unit_id)
        {
            a[kind(u.kind)] = ON;
        }
        if let Some(load) = &deployment.preload {
            a[27] = scaled(load.crates, 4);
            a[28] = scaled(load.passengers.len() as i32, 4);
            a[38] = scaled(load.drums.iter().sum(), 2048);
        }
        freight(
            &mut a,
            deployment.load_crates,
            deployment.refinery_fuel,
            deployment.pickup_ground_freight,
        );
        a[39] = u8::from(deployment.exit_crate == Some(crate::factory::ExitCrate::Load)) * ON;
        let start = square(&deployment.destination);
        let end = deployment
            .path
            .as_ref()
            .and_then(|path| path.last())
            .map_or(start, square);
        if start != end {
            let mut exit = a;
            exit[40] = ON;
            events.push((start, exit));
        }
        face(&mut events, end, deployment.attack_direction, &mut a);
        events.push((end, a));
    }
    for freight in factory.crate_deployments.iter().flatten() {
        let mut a = [0; ACTION];
        a[41] = ON;
        events.push((square(&freight.destination), a));
    }
    // Explicit empty plans work without padding or model-visible indices.
    if events.is_empty() {
        let mut a = [0; ACTION];
        a[42] = ON;
        events.push((Coordinate::new(0, 0), a));
    }
    events
}

pub(in crate::ai) fn encode(
    board: &Scenario,
    player: PlayerNumber,
    turn: i32,
    contacts: &[Contact],
    plans: &[Submission],
) -> Example {
    let view = View {
        board,
        side: player,
        visible: visibility::visible_tiles(board, player),
        contacts,
    };
    let mut out = Example {
        operations: Vec::new(),
        context: view.context(turn),
        patches: Vec::new(),
        events: Vec::new(),
        counts: Vec::new(),
    };
    let mut cache = BTreeMap::new();
    let mut cells = BTreeMap::new();
    for plan in plans {
        let events = actions(board, plan);
        out.counts.push(events.len());
        for (center, a) in events {
            let index = cache.entry(center).or_insert_with(|| {
                let index = out.patches.len();
                let mut patch = [0; super::PATCH];
                for (index, slot) in patch.chunks_exact_mut(48).enumerate() {
                    let dx = (index % 3) as i32 - 1;
                    let dy = (index / 3) as i32 - 1;
                    if let Some(p) = offset(center, dx, dy) {
                        slot.copy_from_slice(cells.entry(p).or_insert_with(|| view.channels(p)));
                    }
                }
                out.patches.push(patch);
                index
            });
            out.events.push((*index, a));
        }
    }
    out
}
