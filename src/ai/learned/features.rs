use crate::{
    ai::distance,
    map::{Coordinate, Terrain},
    player_number::PlayerNumber,
    scenario::{Entrenchment, ResourceKind, Scenario, Unit, UnitKind},
    visibility,
};
use std::collections::BTreeSet;

pub(super) const NAMES: &[&str] = &[
    "turn",
    "map_area",
    "visible_fraction",
    "recent_enemy_contacts",
    "friendly_infantry_health",
    "friendly_tank_health",
    "friendly_gun_health",
    "friendly_truck_health",
    "friendly_infantry",
    "friendly_tanks",
    "friendly_guns",
    "friendly_trucks",
    "visible_enemy_infantry",
    "visible_enemy_tanks",
    "visible_enemy_guns",
    "visible_enemy_trucks",
    "friendly_combat_supply",
    "friendly_vehicle_fuel",
    "friendly_combat_ready",
    "friendly_low_supply",
    "friendly_low_fuel",
    "friendly_loaded_freight",
    "friendly_passengers",
    "friendly_combat_in_cover",
    "friendly_combat_on_elevation",
    "friendly_entrenched",
    "friendly_combat_together",
    "friendly_combat_near_contact",
    "mean_combat_distance_to_contact",
    "mean_combat_distance_to_supply",
    "mean_vehicle_distance_to_fuel",
    "mean_combat_distance_to_center",
    "friendly_combat_in_enemy_half",
    "friendly_combat_near_gun",
    "friendly_combat_near_truck",
    "visible_supply_depots_with_stock",
    "visible_fuel_depots_with_stock",
    "visible_ground_freight",
];

pub(super) const COUNT: usize = NAMES.len();

#[derive(Default)]
struct Force {
    units: [f64; 4],
    health: [f64; 4],
}

impl Force {
    fn observe(&mut self, unit: &Unit, friendly: bool) {
        let index = match unit.kind() {
            UnitKind::Infantry => 0,
            UnitKind::Tank => 1,
            UnitKind::FieldGun => 2,
            UnitKind::Truck => 3,
        };
        self.units[index] += 1.0;
        if friendly {
            let hp = unit.hit_points();
            self.health[index] += ratio(hp.current(), hp.maximum());
        }
    }
}

#[derive(Default)]
struct Logistics {
    combat_supply: f64,
    vehicle_fuel: f64,
    combat_ready: f64,
    low_supply: f64,
    low_fuel: f64,
    freight: f64,
    passengers: f64,
}

impl Logistics {
    fn observe(&mut self, unit: &Unit) {
        if let Some(fuel) = unit.fuel() {
            self.vehicle_fuel += ratio(fuel.current, fuel.maximum);
            self.low_fuel += flag(fuel.current < fuel.movement_per_tile * 3);
        }
        if unit.kind() != UnitKind::Truck {
            let supplies = unit.supplies();
            let low = supplies.current() < supplies.upkeep_per_turn() * 3;
            self.combat_supply += ratio(supplies.current(), supplies.maximum());
            self.low_supply += flag(low);
            self.combat_ready += flag(
                !low && unit
                    .fuel()
                    .is_none_or(|fuel| fuel.current >= fuel.movement_per_tile),
            );
        }
        self.freight += unit.supply_cargo.len() as f64;
        self.passengers += flag(unit.carrier_id().is_some());
    }
}

#[derive(Default)]
struct Positioning {
    anchored: i32,
    cover: f64,
    elevation: f64,
    entrenched: f64,
    together: f64,
    near_contact: f64,
    contact_distance: i32,
    supply_distance: i32,
    center_distance: i32,
    enemy_half: f64,
    near_gun: f64,
    near_truck: f64,
    vehicles: i32,
    fuel_distance: i32,
}

struct Situation<'a> {
    board: &'a Scenario,
    player: PlayerNumber,
    center: Coordinate,
    enemy_positions: Vec<Coordinate>,
    supply: Vec<Coordinate>,
    fuel: Vec<Coordinate>,
    visible_supply: f64,
    visible_fuel: f64,
}

impl Situation<'_> {
    fn positioning(&self, own: &[&Unit]) -> Positioning {
        let mut result = Positioning::default();
        for unit in own {
            let Some(position) = unit.board_position() else {
                continue;
            };
            if unit.fuel().is_some() {
                result.vehicles += 1;
                result.fuel_distance += nearest(position, &self.fuel);
            }
            if unit.kind() == UnitKind::Truck {
                continue;
            }
            result.anchored += 1;
            let terrain = self.board.map.tile_at(position);
            result.cover += flag(matches!(terrain, Some(Terrain::Forest | Terrain::Hills)));
            result.elevation += flag(matches!(terrain, Some(Terrain::Hills | Terrain::Mountains)));
            result.entrenched += flag(unit.entrenchment() == Entrenchment::Entrenched);
            let contact = nearest(position, &self.enemy_positions);
            result.near_contact += flag(contact <= 3);
            result.contact_distance += contact;
            result.supply_distance += nearest(position, &self.supply);
            result.center_distance += distance(position, self.center);
            result.enemy_half += flag(match self.player {
                PlayerNumber::Player1 => position.x() > self.center.x(),
                PlayerNumber::Player2 => position.x() < self.center.x(),
            });
            for ally in own.iter().filter(|ally| ally.unit_id() != unit.unit_id()) {
                if let Some(tile) = ally.board_position() {
                    let separation = distance(position, tile);
                    result.together += flag(ally.kind() != UnitKind::Truck && separation <= 3);
                    result.near_gun += flag(ally.kind() == UnitKind::FieldGun && separation <= 5);
                    result.near_truck += flag(ally.kind() == UnitKind::Truck && separation <= 3);
                }
            }
        }
        result
    }

    fn observe_buildings(&mut self, visible: &BTreeSet<Coordinate>) {
        for depot in &self.board.buildings {
            let seen = visible.contains(&depot.position);
            // Known geography stays useful in fog, but the stock and damage
            // of an unseen depot must never affect the model's input.
            if seen && (depot.is_destroyed() || depot.stock.current == 0) {
                continue;
            }
            match depot.kind.resource_kind() {
                Some(ResourceKind::Supply) => {
                    self.supply.push(depot.position);
                    self.visible_supply += flag(seen);
                }
                Some(ResourceKind::Fuel) => {
                    self.fuel.push(depot.position);
                    self.visible_fuel += flag(seen);
                }
                None => {}
            }
        }
    }
}

fn flag(active: bool) -> f64 {
    f64::from(u8::from(active))
}

fn ratio(value: i32, size: i32) -> f64 {
    f64::from(value) / f64::from(size.max(1))
}

fn nearest(from: Coordinate, destinations: &[Coordinate]) -> i32 {
    const NO_CONTACT_DISTANCE: i32 = 40;
    destinations
        .iter()
        .map(|to| distance(from, *to))
        .min()
        .unwrap_or(NO_CONTACT_DISTANCE)
}

/// Encode a forecast in the feature order used to fit the model.
/// Enemy health, fuel and supplies are private.
pub(super) fn values(
    board: &Scenario,
    player: PlayerNumber,
    visible: &BTreeSet<Coordinate>,
    recent_contacts: usize,
    turn: i32,
) -> [f64; COUNT] {
    let mut friendly = Force::default();
    let mut enemy = Force::default();
    let mut logistics = Logistics::default();
    let mut own = Vec::new();
    let mut situation = Situation {
        board,
        player,
        center: Coordinate::new(
            (board.map.width() / 2) as u16,
            (board.map.height() / 2) as u16,
        ),
        enemy_positions: Vec::new(),
        supply: Vec::new(),
        fuel: Vec::new(),
        visible_supply: 0.0,
        visible_fuel: 0.0,
    };
    for unit in &board.units {
        if unit.player_number() == player && unit.is_alive() {
            friendly.observe(unit, true);
            logistics.observe(unit);
            own.push(unit);
        } else if unit.player_number() != player
            && visibility::unit_observable(&board.map, visible, unit)
        {
            enemy.observe(unit, false);
            if unit.kind() != UnitKind::Truck
                && let Some(position) = unit.board_position()
            {
                situation.enemy_positions.push(position);
            }
        }
    }
    situation.observe_buildings(visible);
    let positions = situation.positioning(&own);
    let [infantry_hp, tank_hp, gun_hp, truck_hp] = friendly.health;
    let [infantry, tanks, guns, trucks] = friendly.units;
    let [enemy_infantry, enemy_tanks, enemy_guns, enemy_trucks] = enemy.units;
    let area = board.map.width() * board.map.height();
    let freight = board
        .supply_crates
        .iter()
        .filter(|crate_| visible.contains(&crate_.position))
        .count();
    [
        f64::from(turn) / 40.0,
        f64::from(area) / 1_000.0,
        visible.len() as f64 / f64::from(area.max(1)),
        recent_contacts as f64,
        infantry_hp,
        tank_hp,
        gun_hp,
        truck_hp,
        infantry,
        tanks,
        guns,
        trucks,
        enemy_infantry,
        enemy_tanks,
        enemy_guns,
        enemy_trucks,
        logistics.combat_supply,
        logistics.vehicle_fuel,
        logistics.combat_ready,
        logistics.low_supply,
        logistics.low_fuel,
        logistics.freight,
        logistics.passengers,
        positions.cover,
        positions.elevation,
        positions.entrenched,
        positions.together / f64::from(positions.anchored.max(1)),
        positions.near_contact,
        ratio(positions.contact_distance, positions.anchored),
        ratio(positions.supply_distance, positions.anchored),
        ratio(positions.fuel_distance, positions.vehicles),
        ratio(positions.center_distance, positions.anchored),
        positions.enemy_half,
        positions.near_gun / f64::from(positions.anchored.max(1)),
        positions.near_truck / f64::from(positions.anchored.max(1)),
        situation.visible_supply,
        situation.visible_fuel,
        freight as f64,
    ]
}
