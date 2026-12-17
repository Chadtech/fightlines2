use super::ForecastPurpose;
use crate::{
    ai::distance,
    map::{Coordinate, Terrain},
    movement,
    player_number::PlayerNumber,
    scenario::{BuildingKind, Entrenchment, ResourceKind, Scenario, Unit, UnitKind},
    supplies, visibility,
};
use std::{
    collections::{BTreeMap, BTreeSet},
    sync::OnceLock,
};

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
    "friendly_low_supply_with_reachable_refill",
    "friendly_low_supply_without_reachable_refill",
    "friendly_last_chance_refill",
    "friendly_exhausting_without_reachable_refill",
    "friendly_min_reachable_refill_supply_margin",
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

#[derive(Clone, Copy)]
pub(super) enum Territory {
    MapHalf,
    NearestFactory,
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
    fn enemy_half(&self, position: Coordinate, territory: Territory) -> bool {
        if let Territory::NearestFactory = territory {
            // League II uses the public starting sites, even when the
            // current condition of a factory is concealed by fog.
            let nearest_factory = |side| {
                self.board
                    .buildings
                    .iter()
                    .filter(|b| b.kind == BuildingKind::Factory && b.owner == Some(side))
                    .map(|b| distance(position, b.position))
                    .min()
            };
            if let (Some(home), Some(away)) = (
                nearest_factory(self.player),
                nearest_factory(self.player.opponent()),
            ) {
                return away < home;
            }
        }
        match self.player {
            PlayerNumber::Player1 => position.x() > self.center.x(),
            PlayerNumber::Player2 => position.x() < self.center.x(),
        }
    }

    fn positioning(&self, own: &[&Unit], territory: Territory) -> Positioning {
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
            result.enemy_half += flag(self.enemy_half(position, territory));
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

#[derive(Default)]
struct Resupply {
    reachable: f64,
    unreachable: f64,
    last_chance: f64,
    exhausting: f64,
    min_margin: Option<f64>,
}

struct ReachableRefill {
    margin: f64,
    last_chance: bool,
}

fn neighbors(position: Coordinate) -> impl Iterator<Item = Coordinate> {
    [(0, -1), (-1, 0), (1, 0), (0, 1)]
        .into_iter()
        .filter_map(move |(dx, dy)| {
            let x = u16::try_from(position.x() + dx).ok()?;
            let y = u16::try_from(position.y() + dy).ok()?;
            Some(Coordinate::new(x, y))
        })
}

impl Resupply {
    fn observe(
        board: &Scenario,
        player: PlayerNumber,
        visible: &BTreeSet<Coordinate>,
        own: &[&Unit],
    ) -> Self {
        let mut low = own
            .iter()
            .copied()
            .filter(|unit| {
                let supplies = unit.supplies();
                unit.kind() != UnitKind::Truck && supplies.current() * 2 < supplies.maximum()
            })
            .peekable();
        let mut result = Self::default();
        if low.peek().is_none() {
            return result;
        }

        let mut refill_stock = BTreeMap::new();
        let mut add_stock = |source, stock| {
            for position in neighbors(source).chain([source]) {
                *refill_stock.entry(position).or_default() += stock;
            }
        };
        for depot in &board.buildings {
            if visible.contains(&depot.position)
                && depot.kind.resource_kind() == Some(ResourceKind::Supply)
                && depot.stock.current > 0
                && !depot.is_destroyed()
            {
                add_stock(depot.position, depot.stock.current);
            }
        }
        for crate_ in &board.supply_crates {
            if visible.contains(&crate_.position)
                && crate_.stock.kind == ResourceKind::Supply
                && crate_.stock.current > 0
            {
                add_stock(crate_.position, crate_.stock.current);
            }
        }
        for truck in own.iter().filter(|unit| unit.kind() == UnitKind::Truck) {
            let stock = truck
                .supply_cargo
                .iter()
                .filter(|cargo| cargo.kind == ResourceKind::Supply)
                .map(|cargo| cargo.current)
                .sum();
            if stock > 0
                && let Some(position) = truck.board_position()
            {
                add_stock(position, stock);
            }
        }
        let occupied = board
            .units
            .iter()
            .filter(|unit| {
                unit.is_alive()
                    && (unit.player_number() == player
                        || visibility::unit_observable(&board.map, visible, unit))
            })
            .filter_map(Unit::board_position)
            .collect();
        for unit in low {
            if let Some(refill) = reachable_refill(board, unit, &refill_stock, &occupied) {
                result.reachable += 1.0;
                result.last_chance += flag(refill.last_chance);
                result.min_margin = Some(
                    result
                        .min_margin
                        .map_or(refill.margin, |min| min.min(refill.margin)),
                );
            } else {
                result.unreachable += 1.0;
                let supplies = unit.supplies();
                let city_supply = board.physical_position(unit).map_or(0, |position| {
                    supplies::city_supply_at(&board.buildings, player, position)
                });
                result.exhausting +=
                    flag(supplies.current() + city_supply <= supplies.upkeep_per_turn());
            }
        }
        result
    }
}

#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
struct RefillStep {
    provisions: i32,
    movement: i32,
    fuel: i32,
    position: Coordinate,
}

/// Estimate one-turn reach with the other units in place and uncontested stock.
/// Search only affordable steps so cost is bounded by a single movement budget.
fn reachable_refill(
    board: &Scenario,
    unit: &Unit,
    refill_stock: &BTreeMap<Coordinate, i32>,
    occupied: &BTreeSet<Coordinate>,
) -> Option<ReachableRefill> {
    static RULES: OnceLock<Vec<movement::MovementRule>> = OnceLock::new();
    let rule = RULES
        .get_or_init(movement::rules)
        .iter()
        .find(|rule| rule.kind == unit.kind())?;
    let origin = board.physical_position(unit)?;
    let movement_budget = if unit.board_position().is_some() {
        rule.budget
    } else {
        0
    };
    let min_step = rule
        .terrain_costs
        .iter()
        .filter(|entry| entry.cost > 0)
        .map(|entry| entry.cost)
        .min();
    let max_distance = min_step.map_or(0, |step| movement_budget / step);
    if !refill_stock
        .keys()
        .any(|position| distance(origin, *position) <= max_distance)
    {
        return None;
    }

    let supplies = unit.supplies();
    let upkeep = supplies.upkeep_per_turn();
    let city_supply = |tile| supplies::city_supply_at(&board.buildings, unit.player_number(), tile);
    // The city slows depletion if we wait, but cannot fund this turn's walk.
    let walking_budget = (supplies.current() - upkeep).max(0);
    let after_waiting = (supplies.current() + city_supply(origin) - upkeep).max(0);
    let survives_waiting = unit.survives_upkeep_without_replenishment();
    let fuel_budget = unit.fuel().map_or(0, |fuel| fuel.current);
    let passengers = board.passenger_count(unit.unit_id());
    let start = RefillStep {
        provisions: 0,
        movement: 0,
        fuel: 0,
        position: origin,
    };
    let mut pending = BTreeSet::from([start]);
    let mut best_margin = None;
    while let Some(step) = pending.pop_first() {
        if let Some(stock) = refill_stock
            .get(&step.position)
            .map(|stock| stock + city_supply(step.position))
            && supplies.current() - step.provisions + stock > upkeep
        {
            // Provisions lead the queue, so the first refill has the greatest margin.
            let margin = *best_margin
                .get_or_insert_with(|| ratio(walking_budget - step.provisions, supplies.maximum()));
            // Holding at a refill already in range takes supplies before upkeep.
            let can_wait = step.movement == 0
                || (survives_waiting
                    && step.provisions <= (after_waiting - upkeep).max(0)
                    && after_waiting - step.provisions + stock > upkeep);
            if can_wait {
                return Some(ReachableRefill {
                    margin,
                    last_chance: false,
                });
            }
        }
        if step.movement >= movement_budget {
            continue;
        }
        for next in neighbors(step.position) {
            if occupied.contains(&next) {
                continue;
            }
            let entry = board.map.tile_at(next).and_then(|terrain| {
                rule.terrain_costs
                    .iter()
                    .find(|entry| entry.terrain == terrain && entry.cost > 0)
            });
            let Some(entry) = entry else {
                continue;
            };
            let path = [step.position, next];
            let next_step = RefillStep {
                provisions: step.provisions + supplies.movement_cost(&board.map, &path),
                movement: step.movement + entry.cost,
                fuel: step.fuel + unit.fuel_movement_cost(&board.map, &path, passengers),
                position: next,
            };
            if next_step.movement <= movement_budget
                && next_step.provisions <= walking_budget
                && next_step.fuel <= fuel_budget
            {
                pending.insert(next_step);
            }
        }
    }
    best_margin.map(|margin| ReachableRefill {
        margin,
        last_chance: true,
    })
}

/// Encode a forecast in the feature order used to fit the model.
/// Enemy health, fuel and supplies are private.
pub(super) fn values(
    board: &Scenario,
    player: PlayerNumber,
    visible: &BTreeSet<Coordinate>,
    recent_contacts: usize,
    turn: i32,
    purpose: ForecastPurpose,
    territory: Territory,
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
    let positions = situation.positioning(&own, territory);
    let resupply = match purpose {
        ForecastPurpose::Orders => Resupply::default(),
        ForecastPurpose::Resupply => Resupply::observe(board, player, visible, &own),
    };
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
        resupply.reachable,
        resupply.unreachable,
        resupply.last_chance,
        resupply.exhausting,
        resupply.min_margin.unwrap_or(0.0),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map_definition::MapDefinition,
        scenario::Building,
        supplies::{CargoStock, GroundSupplyCrate},
        test_support::{FixtureValue, TestResult},
    };

    #[test]
    fn league_territory_uses_public_factory_sites_on_vertical_maps() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 9, "height": 13, "theme": "GreenForest", "features": [],
                "depots": [
                    {"kind": "Factory", "position": {"x": 4, "y": 0}, "owner": "Player1"},
                    {"kind": "Factory", "position": {"x": 4, "y": 12}, "owner": "Player2"}
                ],
                "units": [
                    {"id": 1, "position": {"x": 1, "y": 10}, "playerNumber": "Player1",
                        "kind": "Infantry", "direction": "South"},
                    {"id": 2, "position": {"x": 7, "y": 1}, "playerNumber": "Player2",
                        "kind": "Infantry", "direction": "North"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let index = NAMES
            .iter()
            .position(|&name| name == "friendly_combat_in_enemy_half")
            .fixture()?;
        let count = |board: &Scenario, player, territory| {
            values(
                board,
                player,
                &BTreeSet::new(),
                0,
                1,
                ForecastPurpose::Orders,
                territory,
            )
            .get(index)
            .copied()
            .fixture()
        };
        for player in PlayerNumber::ALL {
            assert_eq!(count(&board, player, Territory::MapHalf)?, 0.0);
            assert_eq!(count(&board, player, Territory::NearestFactory)?, 1.0);
        }
        board.buildings.last_mut().fixture()?.damage = 3;
        let player = PlayerNumber::Player1;
        assert_eq!(count(&board, player, Territory::NearestFactory)?, 1.0);
        board.buildings.pop().fixture()?;
        assert_eq!(count(&board, player, Territory::NearestFactory)?, 0.0);
        Ok(())
    }

    #[test]
    fn refill_features_detect_the_last_affordable_turn() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 7, "height": 3, "theme": "GreenForest",
                "features": [
                    {"position": {"x": 2, "y": 1}, "terrain": "Forest"},
                    {"position": {"x": 3, "y": 1}, "terrain": "Forest"}
                ],
                "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 1, "y": 1}, "playerNumber": "Player1",
                        "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 2, "y": 1}, "playerNumber": "Player2",
                        "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let player = PlayerNumber::Player1;
        let source = Coordinate::new(4, 1);
        board.supply_crates.push(GroundSupplyCrate {
            position: source,
            stock: CargoStock::new(ResourceKind::Supply, 43),
        });
        let source_seen = BTreeSet::from([source]);
        let source_hidden = BTreeSet::new();
        let extract = |board: &Scenario, visible, turn| {
            values(
                board,
                player,
                visible,
                0,
                turn,
                ForecastPurpose::Resupply,
                Territory::MapHalf,
            )
        };
        let infantry = board.units.first_mut().fixture()?;
        infantry.set_supplies_for_test(39);
        let maximum = infantry.supplies().maximum();
        let values_with_refill = extract(&board, &source_seen, 1);
        let (base, refill) = values_with_refill.split_last_chunk::<5>().fixture()?;
        // Two forest steps cost 34 provisions plus 4 upkeep. The enemy on
        // the first forest step is hidden and cannot affect the estimate.
        assert_eq!(*refill, [1.0, 0.0, 1.0, 0.0, ratio(1, maximum)]);
        let ordinary = values(
            &board,
            player,
            &source_seen,
            0,
            1,
            ForecastPurpose::Orders,
            Territory::MapHalf,
        );
        let (ordinary_base, ordinary_refill) = ordinary.split_last_chunk::<5>().fixture()?;
        assert_eq!(ordinary_base, base);
        assert_eq!(*ordinary_refill, [0.0; 5]);

        let values_without_refill = extract(&board, &source_hidden, 1);
        let (_, refill) = values_without_refill.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [0.0, 1.0, 0.0, 0.0, 0.0]);

        let infantry = board.units.first_mut().fixture()?;
        infantry.set_supplies_for_test(35);
        let waited = extract(&board, &source_seen, 2);
        let (_, refill) = waited.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [0.0, 1.0, 0.0, 0.0, 0.0]);

        let infantry = board.units.first_mut().fixture()?;
        infantry.set_supplies_for_test(infantry.supplies().upkeep_per_turn());
        let exhausting = extract(&board, &source_seen, 2);
        let (_, refill) = exhausting.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [0.0, 1.0, 0.0, 1.0, 0.0]);

        // A city on the unit's own square delays exhaustion without
        // replacing a reachable crate or depot.
        board.buildings.push(Building::new(
            BuildingKind::City,
            Coordinate::new(0, 1),
            Some(player),
        ));
        assert_eq!(extract(&board, &source_seen, 2), exhausting);
        board.buildings.first_mut().fixture()?.position = Coordinate::new(1, 1);
        let resting = extract(&board, &source_seen, 2);
        let (_, refill) = resting.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [0.0, 1.0, 0.0, 0.0, 0.0]);
        board.units.first_mut().fixture()?.set_supplies_for_test(3);
        let depleted = extract(&board, &source_seen, 2);
        let (_, refill) = depleted.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [0.0, 1.0, 0.0, 1.0, 0.0]);

        // The city cannot fund today's walk. Waiting costs 3, so 41
        // is enough to keep the 38-supply route open next turn.
        for (current, expected) in [
            (37, [0.0, 1.0, 0.0, 0.0, 0.0]),
            (40, [1.0, 0.0, 1.0, 0.0, ratio(2, maximum)]),
            (41, [1.0, 0.0, 0.0, 0.0, ratio(3, maximum)]),
        ] {
            board
                .units
                .first_mut()
                .fixture()?
                .set_supplies_for_test(current);
            let forecast = extract(&board, &source_seen, 2);
            let (_, refill) = forecast.split_last_chunk::<5>().fixture()?;
            assert_eq!(*refill, expected, "{current} supplies");
        }
        board.buildings.clear();

        let adjacent = Coordinate::new(0, 1);
        *board.supply_crates.first_mut().fixture()? = GroundSupplyCrate {
            position: adjacent,
            stock: CargoStock::new(ResourceKind::Supply, 3),
        };
        board.units.first_mut().fixture()?.set_supplies_for_test(5);
        let holding = extract(&board, &BTreeSet::from([adjacent]), 2);
        let (_, refill) = holding.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [1.0, 0.0, 0.0, 0.0, ratio(1, maximum)]);
        Ok(())
    }

    #[test]
    fn fueled_tank_needs_refill_on_its_final_exhaustion_turn() -> TestResult {
        let mut board = MapDefinition::parse(
            r#"{
                "width": 5, "height": 1, "theme": "GreenForest",
                "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1",
                        "kind": "Tank", "direction": "East"},
                    {"id": 2, "position": {"x": 4, "y": 0}, "playerNumber": "Player2",
                        "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let tank = board.units.first_mut().fixture()?;
        tank.set_supplies_for_test(0);
        let stock = tank.supplies().upkeep_per_turn() + 1;
        let source = Coordinate::new(2, 0);
        board.supply_crates.push(GroundSupplyCrate {
            position: source,
            stock: CargoStock::new(ResourceKind::Supply, stock),
        });
        let visible = BTreeSet::from([source]);
        let extract = |board: &Scenario, turn| {
            values(
                board,
                PlayerNumber::Player1,
                &visible,
                0,
                turn,
                ForecastPurpose::Resupply,
                Territory::MapHalf,
            )
        };

        board.finish_turn_resources(1);
        let early = extract(&board, 2);
        let (_, refill) = early.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [1.0, 0.0, 0.0, 0.0, 0.0]);

        board.finish_turn_resources(2);
        let final_chance = extract(&board, 3);
        let (_, refill) = final_chance.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [1.0, 0.0, 1.0, 0.0, 0.0]);

        let mut holding = board.clone();
        holding.finish_turn_resources(3);
        assert!(
            !holding
                .units
                .iter()
                .any(|unit| unit.kind() == UnitKind::Tank)
        );

        let tank = board.units.first_mut().fixture()?;
        let path = [tank.board_position().fixture()?, Coordinate::new(1, 0)];
        tank.follow_terrain_path(&board.map, &path, 0);
        let in_range = extract(&board, 3);
        let (_, refill) = in_range.split_last_chunk::<5>().fixture()?;
        assert_eq!(*refill, [1.0, 0.0, 0.0, 0.0, 0.0]);
        board.finish_turn_resources(3);
        assert_eq!(board.units.first().fixture()?.supplies().current(), 1);
        Ok(())
    }
}
