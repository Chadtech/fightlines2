use crate::{
    combat,
    factory::{self, FactoryCrateStock, FactoryUnit},
    map::{Coordinate, Map, MapError, Terrain},
    map_definition::MapDefinition,
    money::{Income, Purse},
    movement,
    player_number::PlayerNumber,
    supplies::{self, CargoStock, GroundSupplyCrate, ResourceStock, SupplyRules},
    unit_loss::{self, UnitLoss},
};
use juniper::{GraphQLEnum, GraphQLObject, GraphQLUnion, graphql_object};
use serde::{Deserialize, Serialize};
use std::{collections::BTreeSet, fmt};

#[cfg(test)]
use crate::test_support::COMBINED_ARMS_MAP;

const CITY_INCOME_DOLLARS: i32 = 512;
const STARTING_CASH_INCOME_TURNS: i32 = 2;
const STARTING_REFINERY_FUEL: i32 = 256;
pub(crate) const FUEL_PER_REFINERY_PER_TURN: i32 = 64;

#[derive(
    Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, GraphQLEnum, Serialize, Deserialize,
)]
pub enum UnitKind {
    Infantry,
    Tank,
    FieldGun,
    Truck,
}

impl UnitKind {
    pub(crate) fn can_sabotage(self) -> bool {
        match self {
            Self::Infantry | Self::Tank => true,
            Self::FieldGun | Self::Truck => false,
        }
    }

    pub(crate) fn is_combat(self) -> bool {
        match self {
            Self::Infantry | Self::Tank | Self::FieldGun => true,
            Self::Truck => false,
        }
    }

    pub(crate) fn uses_fuel(self) -> bool {
        Fuel::for_kind(self).is_some()
    }

    fn cargo_capacity(self) -> i32 {
        match self {
            Self::Truck => 2,
            Self::Infantry | Self::Tank | Self::FieldGun => 0,
        }
    }
}

/// Public type reference, independent of any unit's private resource levels.
#[derive(Clone, Debug, GraphQLObject)]
pub struct UnitStats {
    movement: movement::MovementRule,
    supplies: Supplies,
    fuel: Option<Fuel>,
    combat: combat::CombatRules,
    maximum_hit_points: i32,
    cargo_capacity: i32,
}

fn unit_stats() -> Vec<UnitStats> {
    movement::rules()
        .into_iter()
        .map(|movement| {
            let kind = movement.kind;
            UnitStats {
                movement,
                supplies: Supplies::for_kind(kind),
                fuel: Fuel::for_kind(kind),
                combat: combat::rules(kind),
                maximum_hit_points: HitPoints::full().maximum(),
                cargo_capacity: kind.cargo_capacity(),
            }
        })
        .collect()
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum Direction {
    North,
    East,
    South,
    West,
}

/// Horizontal artwork orientation, retained across north/south movement.
#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum SpriteFacing {
    Left,
    Right,
}

impl SpriteFacing {
    fn starting(player_number: PlayerNumber) -> Self {
        match player_number {
            PlayerNumber::Player1 => Self::Right,
            PlayerNumber::Player2 => Self::Left,
        }
    }

    fn turned(self, direction: Direction) -> Self {
        match direction {
            Direction::West => Self::Left,
            Direction::East => Self::Right,
            Direction::North | Direction::South => self,
        }
    }
}

impl Direction {
    pub fn between(from: Coordinate, to: Coordinate) -> Option<Self> {
        match (to.x() - from.x(), to.y() - from.y()) {
            (0, -1) => Some(Self::North),
            (1, 0) => Some(Self::East),
            (0, 1) => Some(Self::South),
            (-1, 0) => Some(Self::West),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct UnitId(u16);

#[derive(Clone, Copy)]
pub(crate) struct FactoryIdSeat {
    pub(crate) index: usize,
    pub(crate) count: usize,
}

impl UnitId {
    pub fn parse(value: &str) -> Option<Self> {
        value.parse::<u16>().ok().filter(|id| *id > 0).map(Self)
    }
}

impl fmt::Display for UnitId {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.fmt(formatter)
    }
}

/// Authoritative health; combat applies damage and healing remains future work.
#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLObject, Serialize, Deserialize)]
pub struct HitPoints {
    current: i32,
    maximum: i32,
}

impl HitPoints {
    pub fn current(&self) -> i32 {
        self.current
    }

    pub fn maximum(&self) -> i32 {
        self.maximum
    }

    fn full() -> Self {
        Self {
            current: 16,
            maximum: 16,
        }
    }
}

/// Vehicle fuel consumption per traversed tile, independent of movement points.
#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLObject, Serialize, Deserialize)]
pub struct Fuel {
    pub(crate) current: i32,
    pub(crate) maximum: i32,
    pub(crate) movement_per_tile: i32,
    pub(crate) movement_per_cargo_slot: i32,
}

impl Fuel {
    pub(crate) fn for_kind(kind: UnitKind) -> Option<Self> {
        match kind {
            UnitKind::Tank => Some(Self {
                current: 512,
                maximum: 512,
                movement_per_tile: 21,
                movement_per_cargo_slot: 0,
            }),
            UnitKind::Truck => Some(Self {
                current: 256,
                maximum: 256,
                movement_per_tile: 8,
                movement_per_cargo_slot: 2,
            }),
            UnitKind::Infantry | UnitKind::FieldGun => None,
        }
    }
}

/// Unit provisions, separate from fuel and finite supply-crate cargo.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Supplies {
    current: i32,
    maximum: i32,
    upkeep_per_turn: i32,
    movement_per_tile: i32,
    rough_terrain_surcharge: i32,
}

#[graphql_object]
impl Supplies {
    pub fn current(&self) -> i32 {
        self.current
    }
    pub fn maximum(&self) -> i32 {
        self.maximum
    }
    pub fn upkeep_per_turn(&self) -> i32 {
        self.upkeep_per_turn
    }
    pub fn rough_terrain_surcharge(&self) -> i32 {
        self.rough_terrain_surcharge
    }
    pub fn movement_per_tile(&self) -> i32 {
        self.movement_per_tile
    }
}

impl Supplies {
    pub(crate) fn for_kind(kind: UnitKind) -> Self {
        let movement_per_tile = match kind {
            UnitKind::Infantry => 13,
            UnitKind::FieldGun => 24,
            UnitKind::Tank => 0,
            UnitKind::Truck => 0,
        };
        let maximum = match kind {
            UnitKind::Tank => 128,
            UnitKind::Truck => 96,
            UnitKind::Infantry => 192,
            UnitKind::FieldGun => 512,
        };
        Self {
            current: maximum,
            maximum,
            upkeep_per_turn: 4,
            movement_per_tile,
            rough_terrain_surcharge: if kind == UnitKind::Infantry { 4 } else { 0 },
        }
    }

    pub fn movement_cost(&self, map: &Map, path: &[Coordinate]) -> i32 {
        path.iter()
            .skip(1)
            .map(|position| {
                let surcharge = match map.tile_at(*position) {
                    Some(Terrain::Hills | Terrain::Forest | Terrain::Mountains) => {
                        self.rough_terrain_surcharge
                    }
                    _ => 0,
                };
                self.movement_per_tile + surcharge
            })
            .sum()
    }

    pub fn can_afford_movement(&self, map: &Map, path: &[Coordinate]) -> bool {
        self.movement_cost(map, path) <= (self.current - self.upkeep_per_turn).max(0)
    }
}

/// A unit either occupies a board square or rides in a carrier.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum Location {
    OnMap(Coordinate),
    Aboard(UnitId),
}

#[derive(Clone, Copy, GraphQLObject)]
pub struct OnMap {
    position: Coordinate,
}

#[derive(Clone, Copy)]
pub struct Aboard {
    carrier_id: UnitId,
}

#[graphql_object]
impl Aboard {
    fn carrier_id(&self) -> String {
        self.carrier_id.to_string()
    }
}

#[derive(Clone, Copy, GraphQLUnion)]
pub enum UnitLocation {
    OnMap(OnMap),
    Aboard(Aboard),
}

/// Resource details are disclosed together only for the observing player's units.
#[derive(Clone, Debug, PartialEq, Eq, GraphQLObject)]
pub struct UnitResources {
    hit_points: HitPoints,
    supplies: Supplies,
    fuel: Option<Fuel>,
    supply_cargo: Vec<CargoStock>,
    exhaustion_turns_remaining: Option<i32>,
}

/// Two full turns remain after the first zero-supply settlement.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
enum Exhaustion {
    #[default]
    Supplied,
    Exhausted {
        turns_remaining: u8,
    },
}

impl Exhaustion {
    fn is_supplied(&self) -> bool {
        match self {
            Self::Supplied => true,
            Self::Exhausted { .. } => false,
        }
    }

    fn turns_remaining(self) -> Option<i32> {
        match self {
            Self::Supplied => None,
            Self::Exhausted { turns_remaining } => Some(i32::from(turns_remaining)),
        }
    }

    fn after_upkeep(self, supplies_before_upkeep: Supplies) -> Self {
        if supplies_before_upkeep.current > supplies_before_upkeep.upkeep_per_turn {
            return Self::Supplied;
        }
        let turns_remaining = match self {
            Self::Supplied => 2,
            Self::Exhausted { turns_remaining } => turns_remaining.saturating_sub(1),
        };
        Self::Exhausted { turns_remaining }
    }

    fn is_expired(self) -> bool {
        self.turns_remaining() == Some(0)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum Entrenchment {
    Exposed,
    Entrenched,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Unit {
    /// Response-only replay inspection; never changes saved authoritative state.
    #[serde(skip)]
    pub(crate) combat_state: Option<combat::CombatState>,
    /// Presentation metadata for playback and the last resolved turn on snapshot copies.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) combat_facing: Option<combat::CombatFacing>,
    entrenchment: Entrenchment,
    id: UnitId,
    player_number: PlayerNumber,
    kind: UnitKind,
    location: Location,
    direction: Option<Direction>,
    sprite_facing: SpriteFacing,
    hit_points: HitPoints,
    fuel: Option<Fuel>,
    supplies: Supplies,
    #[serde(default, skip_serializing_if = "Exhaustion::is_supplied")]
    exhaustion: Exhaustion,
    resources_visible: bool,
    // Keep the field name used in recorded games.
    #[serde(rename = "firing_position_revealed")]
    position_revealed: bool,
    pub(crate) supply_cargo: Vec<CargoStock>,
}

struct MovementCost {
    fuel: i32,
    supplies: i32,
}

#[graphql_object]
impl Unit {
    pub fn combat_state(&self) -> Option<combat::CombatState> {
        self.combat_state
    }

    pub fn combat_facing(&self) -> Option<combat::CombatFacing> {
        self.combat_facing
    }
    pub fn entrenchment(&self) -> Entrenchment {
        self.entrenchment
    }

    pub fn id(&self) -> String {
        self.id.to_string()
    }

    pub fn player_number(&self) -> PlayerNumber {
        self.player_number
    }

    pub fn kind(&self) -> UnitKind {
        self.kind
    }

    #[graphql(ignore)]
    pub fn hit_points(&self) -> HitPoints {
        self.hit_points
    }

    #[graphql(ignore)]
    pub fn supplies(&self) -> Supplies {
        self.supplies
    }

    #[graphql(ignore)]
    pub fn fuel(&self) -> Option<Fuel> {
        self.fuel
    }

    pub fn resources(&self) -> Option<UnitResources> {
        self.resources_visible.then_some(UnitResources {
            hit_points: self.hit_points(),
            supplies: self.supplies(),
            fuel: self.fuel(),
            supply_cargo: self.supply_cargo.clone(),
            exhaustion_turns_remaining: self.exhaustion.turns_remaining(),
        })
    }

    pub fn direction(&self) -> Option<Direction> {
        self.direction
    }

    pub fn sprite_facing(&self) -> SpriteFacing {
        self.sprite_facing
    }

    pub fn destroyed(&self) -> bool {
        !self.is_alive()
    }

    pub fn combat_rules(&self) -> combat::CombatRules {
        combat::rules(self.kind)
    }

    pub fn cargo_capacity(&self) -> i32 {
        self.kind.cargo_capacity()
    }

    pub fn location(&self) -> UnitLocation {
        match self.location {
            Location::OnMap(position) => UnitLocation::OnMap(OnMap { position }),
            Location::Aboard(carrier_id) => UnitLocation::Aboard(Aboard { carrier_id }),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
/// Resource identity for ground freight, truck cargo, and replenishment.
pub enum ResourceKind {
    Supply,
    Fuel,
}

/// All buildings share damage, fog memory, and sabotage rules.
#[derive(Clone, Copy, Debug, PartialEq, Eq, GraphQLEnum, Serialize, Deserialize)]
pub enum BuildingKind {
    Supply,
    Fuel,
    Fortress,
    City,
    Factory,
    Refinery,
}

impl BuildingKind {
    pub(crate) fn requires_owner(self) -> bool {
        match self {
            Self::City | Self::Factory | Self::Refinery => true,
            Self::Supply | Self::Fuel | Self::Fortress => false,
        }
    }

    /// Only neutral depots allow either side to load and draw from their stock.
    pub fn resource_kind(self) -> Option<ResourceKind> {
        match self {
            Self::Supply => Some(ResourceKind::Supply),
            Self::Fuel => Some(ResourceKind::Fuel),
            Self::Fortress | Self::City | Self::Factory | Self::Refinery => None,
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Building {
    pub(crate) kind: BuildingKind,
    pub(crate) position: Coordinate,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub(crate) owner: Option<PlayerNumber>,
    pub(crate) stock: ResourceStock,
    /// Fog projection gate: known building positions remain visible, but unseen stock is withheld.
    pub(crate) stock_visible: bool,
    /// Structural damage in HP, independent of unit combat damage. Old archives start intact.
    #[serde(default)]
    pub(crate) damage: i32,
}

#[derive(Clone, Copy, Debug, GraphQLObject, PartialEq, Eq, Serialize, Deserialize)]
pub struct BuildingHp {
    pub current: i32,
    pub maximum: i32,
}

impl Building {
    pub fn new(kind: BuildingKind, position: Coordinate, owner: Option<PlayerNumber>) -> Self {
        let stock = match kind.resource_kind() {
            Some(resource) => ResourceStock::depot(resource),
            None if kind == BuildingKind::Refinery => ResourceStock {
                current: STARTING_REFINERY_FUEL,
                maximum: supplies::rules().fuel_depot_capacity,
            },
            None => ResourceStock {
                current: 0,
                maximum: 0,
            },
        };
        Self {
            kind,
            position,
            owner,
            stock,
            stock_visible: true,
            damage: 0,
        }
    }

    pub fn hit_points(&self) -> BuildingHp {
        let maximum = match self.kind {
            BuildingKind::Fuel => 1,
            BuildingKind::Refinery => 2,
            BuildingKind::Supply | BuildingKind::City | BuildingKind::Factory => 3,
            BuildingKind::Fortress => 8,
        };
        BuildingHp {
            current: (maximum - self.damage).max(0),
            maximum,
        }
    }

    pub fn is_destroyed(&self) -> bool {
        self.hit_points().current == 0
    }

    pub(crate) fn is_friendly_city(&self, player: PlayerNumber) -> bool {
        self.kind == BuildingKind::City && self.owner == Some(player) && !self.is_destroyed()
    }

    pub fn take_structural_hit(&mut self) {
        let maximum = self.hit_points().maximum;
        self.damage = (self.damage + 1).min(maximum);
        if self.is_destroyed() {
            self.stock.current = 0;
        }
    }

    pub fn sabotage(&mut self) {
        self.damage = self.hit_points().maximum;
        self.stock.current = 0;
    }
}

/// Supplies actually charged during resource settlement, before casualty cleanup.
#[derive(Clone, Debug)]
pub struct SupplyConsumption {
    pub player_number: PlayerNumber,
    pub amount: i32,
}

pub struct ResourceSettlement {
    pub losses: Vec<UnitLoss>,
    pub units: Vec<Unit>,
    pub upkeep: Vec<SupplyConsumption>,
}

/// Current board state, including hit points, fuel and supplies. Combat remains future work.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Scenario {
    pub(crate) map: Map,
    // Preserve the archived board format.
    #[serde(rename = "depots")]
    pub(crate) buildings: Vec<Building>,
    pub(crate) supply_crates: Vec<GroundSupplyCrate>,
    pub(crate) units: Vec<Unit>,
    /// Indexed by map side. Older archives start with empty purses.
    #[serde(default)]
    purses: [Purse; 2],
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) factory_units: Vec<FactoryUnit>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub(crate) factory_crates: Vec<FactoryCrateStock>,
    /// Authored IDs stay reserved even after their units are lost.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    starting_unit_ids: BTreeSet<UnitId>,
    /// One cursor per seat. The vector length fixes the stride for the game.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    last_factory_unit_ids: Vec<Option<UnitId>>,
    /// Boards saved with a shared cursor reserve all IDs at or above it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[serde(rename = "last_factory_unit_id")]
    last_shared_factory_unit_id: Option<UnitId>,
}

impl Unit {
    pub(crate) fn starting(
        id: UnitId,
        player_number: PlayerNumber,
        kind: UnitKind,
        position: Coordinate,
        direction: Option<Direction>,
    ) -> Self {
        let facing = SpriteFacing::starting(player_number);
        Self {
            combat_state: None,
            combat_facing: None,
            entrenchment: Entrenchment::Exposed,
            id,
            player_number,
            sprite_facing: direction.map_or(facing, |direction| facing.turned(direction)),
            kind,
            resources_visible: true,
            position_revealed: false,
            supply_cargo: Vec::new(),
            hit_points: HitPoints::full(),
            fuel: Fuel::for_kind(kind),
            supplies: Supplies::for_kind(kind),
            exhaustion: Exhaustion::Supplied,
            location: Location::OnMap(position),
            direction: if kind == UnitKind::Truck {
                None
            } else {
                direction
            },
        }
    }

    pub(crate) fn with_starting_fuel(mut self, amount: i32) -> Self {
        if let Some(fuel) = &mut self.fuel {
            fuel.current = amount.clamp(0, fuel.maximum);
        }
        self
    }

    pub(crate) fn position_revealed(&self) -> bool {
        self.position_revealed
    }

    /// Reveal the unit and its occupied tile immediately.
    pub(crate) fn reveal_position(&mut self) {
        self.position_revealed = true;
    }

    /// Carry a fresh, still-active reveal into the following turn.
    pub(crate) fn finish_position_reveal(&mut self, renewed: bool) {
        self.position_revealed &= renewed;
    }

    #[cfg(test)]
    pub(crate) fn set_fuel_for_test(&mut self, current: i32) {
        if let Some(fuel) = &mut self.fuel {
            fuel.current = current;
        }
    }

    #[cfg(test)]
    pub(crate) fn set_supplies_for_test(&mut self, current: i32) {
        self.supplies.current = current;
    }

    #[cfg(test)]
    pub(crate) fn set_exhaustion_for_test(&mut self, turns_remaining: u8) {
        self.exhaustion = Exhaustion::Exhausted { turns_remaining };
    }

    pub(crate) fn exhaustion_expired(&self) -> bool {
        self.exhaustion.is_expired()
    }

    pub(crate) fn survives_upkeep_without_replenishment(&self) -> bool {
        !self.exhaustion.after_upkeep(self.supplies).is_expired()
    }

    /// Conservative simulation assumption for an observed enemy whose gauges are
    /// private. Preserve public position, kind, facing and entrenchment only.
    pub(crate) fn assume_full_resources(&mut self) {
        self.hit_points = HitPoints::full();
        self.supplies = Supplies::for_kind(self.kind);
        self.exhaustion = Exhaustion::Supplied;
        self.fuel = Fuel::for_kind(self.kind);
        self.supply_cargo.clear();
    }

    /// Conceal private gauges on response copies, preserving authoritative resources.
    pub(crate) fn conceal_resources(&mut self) {
        self.resources_visible = false;
        self.combat_state = None;
    }

    pub fn carrier_id(&self) -> Option<UnitId> {
        match self.location {
            Location::OnMap(_) => None,
            Location::Aboard(carrier) => Some(carrier),
        }
    }

    pub fn board_position(&self) -> Option<Coordinate> {
        match self.location {
            Location::OnMap(position) => Some(position),
            Location::Aboard(_) => None,
        }
    }

    /// Resolve physical location without assigning passengers board occupancy.
    /// Missing carriers and carriers that are themselves aboard have no position.
    pub(crate) fn physical_position(&self, units: &[Unit]) -> Option<Coordinate> {
        match self.location {
            Location::OnMap(position) => Some(position),
            Location::Aboard(carrier) => units
                .iter()
                .find(|truck| truck.id == carrier)
                .and_then(Unit::board_position),
        }
    }

    pub fn dig_in(&mut self) {
        if self.kind == UnitKind::Infantry && self.is_alive() && self.board_position().is_some() {
            self.entrenchment = Entrenchment::Entrenched;
        }
    }

    pub fn board(&mut self, carrier: UnitId) {
        self.entrenchment = Entrenchment::Exposed;
        self.position_revealed = false;
        self.location = Location::Aboard(carrier);
    }

    pub fn unit_id(&self) -> UnitId {
        self.id
    }

    pub fn restore_sprite_facing(&mut self, facing: SpriteFacing) {
        self.sprite_facing = facing;
    }

    pub fn is_alive(&self) -> bool {
        self.hit_points.current() > 0
    }

    pub fn take_damage(&mut self, damage: i32) {
        self.hit_points.current = (self.hit_points.current - damage).max(0);
    }

    pub(crate) fn receive_fuel(&mut self, amount: i32) {
        if let Some(fuel) = &mut self.fuel {
            fuel.current = (fuel.current + amount).min(fuel.maximum);
        }
    }

    pub(crate) fn receive_supplies(&mut self, amount: i32) {
        self.supplies.current = (self.supplies.current + amount).min(self.supplies.maximum);
    }

    pub fn spend_supplies(&mut self, cost: i32) {
        self.supplies.current = (self.supplies.current - cost).max(0);
    }

    pub fn rotate(&mut self, direction: Direction) {
        if self.direction.is_some() {
            self.direction = Some(direction);
            self.sprite_facing = self.sprite_facing.turned(direction);
        }
    }

    /// Passengers are stored separately from their carrier; freight lives on the unit.
    pub fn fuel_movement_per_tile(&self, passenger_count: usize) -> i32 {
        self.fuel.map_or(0, |fuel| {
            fuel.movement_per_tile
                + (passenger_count + self.supply_cargo.len()) as i32 * fuel.movement_per_cargo_slot
        })
    }

    pub fn fuel_movement_cost(
        &self,
        map: &Map,
        path: &[Coordinate],
        passenger_count: usize,
    ) -> i32 {
        let ordinary_cost = self.fuel_movement_per_tile(passenger_count);
        let road_cost =
            movement::road_fuel_cost(self.kind, passenger_count + self.supply_cargo.len());
        path.iter()
            .skip(1)
            .map(|position| match map.tile_at(*position) {
                Some(terrain) if terrain.is_road() => road_cost,
                _ => ordinary_cost,
            })
            .sum()
    }

    pub fn follow_terrain_path(&mut self, map: &Map, path: &[Coordinate], passenger_count: usize) {
        let cost = MovementCost {
            fuel: self.fuel_movement_cost(map, path, passenger_count),
            supplies: self.supplies.movement_cost(map, path),
        };
        self.follow_path_with_costs(path, cost);
    }

    #[cfg(test)]
    pub fn follow_path(&mut self, path: &[Coordinate], passenger_count: usize) {
        let tiles = path.len().saturating_sub(1) as i32;
        self.follow_path_with_costs(
            path,
            MovementCost {
                fuel: tiles * self.fuel_movement_per_tile(passenger_count),
                supplies: tiles * self.supplies.movement_per_tile,
            },
        );
    }

    fn follow_path_with_costs(&mut self, path: &[Coordinate], cost: MovementCost) {
        for step in path.windows(2) {
            if let Some(direction) = Direction::between(step[0], step[1]) {
                if self.direction.is_some() {
                    self.direction = Some(direction);
                }
                self.sprite_facing = self.sprite_facing.turned(direction);
            }
        }
        if let Some(fuel) = &mut self.fuel {
            fuel.current -= cost.fuel;
        }
        self.supplies.current -= cost.supplies;
        if path.len() > 1
            && let Some(position) = path.last()
        {
            self.move_to(*position);
        }
    }

    /// End interrupted allied passage on its preceding free square. Keep combat
    /// losses, refund only discarded travel, and recover the retained route's facing.
    pub fn retract_movement(
        &mut self,
        retained_path: &[Coordinate],
        map: &Map,
        discarded_path: &[Coordinate],
        initial: &Unit,
        passenger_count: usize,
    ) {
        self.supplies.current += self.supplies.movement_cost(map, discarded_path);
        let refund = initial.fuel_movement_cost(map, discarded_path, passenger_count);
        if let Some(fuel) = &mut self.fuel {
            fuel.current += refund;
        }
        self.direction = initial.direction;
        self.sprite_facing = initial.sprite_facing;
        for step in retained_path.windows(2) {
            if let Some(direction) = Direction::between(step[0], step[1]) {
                self.rotate(direction);
            }
        }
        if let Some(position) = retained_path.last() {
            self.move_to(*position);
        }
    }

    pub fn move_to(&mut self, position: Coordinate) {
        if self.board_position() != Some(position) {
            self.entrenchment = Entrenchment::Exposed;
            self.position_revealed = false;
        }
        self.location = Location::OnMap(position);
    }
}

impl Scenario {
    pub(crate) fn can_field_combat_units(&self, player: PlayerNumber) -> bool {
        // Embarked troops still count toward victory.
        let has_combat_units = self.units.iter().any(|unit| {
            unit.player_number() == player && unit.is_alive() && unit.kind().is_combat()
        });
        has_combat_units || factory::can_supply_combat_units(self, player)
    }

    pub fn passenger_count(&self, carrier: UnitId) -> usize {
        self.units
            .iter()
            .filter(|unit| unit.carrier_id() == Some(carrier))
            .count()
    }

    pub(crate) fn from_definition(definition: &MapDefinition) -> Result<Self, MapError> {
        let map = definition.terrain_map()?;
        let units = definition
            .units
            .iter()
            .map(|starting| {
                Unit::starting(
                    UnitId(starting.id),
                    starting.player_number,
                    starting.kind,
                    starting.position,
                    starting.direction,
                )
            })
            .collect();
        let buildings: Vec<_> = definition
            .buildings
            .iter()
            .map(|starting| Building::new(starting.kind, starting.position, starting.owner))
            .collect();
        let mut scenario = Self {
            map,
            units,
            buildings,
            supply_crates: Vec::new(),
            purses: [Purse::default(); 2],
            factory_units: Vec::new(),
            factory_crates: Vec::new(),
            starting_unit_ids: definition
                .units
                .iter()
                .map(|unit| UnitId(unit.id))
                .collect(),
            last_factory_unit_ids: Vec::new(),
            last_shared_factory_unit_id: None,
        };
        for _ in 0..STARTING_CASH_INCOME_TURNS {
            scenario.collect_cash_income();
        }
        Ok(scenario)
    }

    pub(crate) fn purse(&self, player: PlayerNumber) -> Purse {
        self.purses[player.index()]
    }

    pub(crate) fn debit_purse(
        &mut self,
        player: PlayerNumber,
        dollars: i32,
    ) -> Result<(), &'static str> {
        self.purses[player.index()].debit(dollars)
    }

    pub(crate) fn allocate_factory_unit_id(
        &mut self,
        seat: FactoryIdSeat,
    ) -> Result<UnitId, &'static str> {
        let id = self
            .available_factory_unit_ids(seat)?
            .next()
            .ok_or("no more unit ids are available.")?;
        self.last_factory_unit_ids.resize(seat.count, None);
        let cursor = self
            .last_factory_unit_ids
            .get_mut(seat.index)
            .ok_or("invalid factory id seat.")?;
        *cursor = Some(id);
        Ok(id)
    }

    pub(crate) fn available_factory_unit_ids(
        &self,
        seat: FactoryIdSeat,
    ) -> Result<impl Iterator<Item = UnitId>, &'static str> {
        let stride = u16::try_from(seat.count).map_err(|_| "too many seats for factory ids.")?;
        let offset = u16::try_from(seat.index).map_err(|_| "invalid factory id seat.")?;
        if offset >= stride {
            return Err("invalid factory id seat.");
        }
        if !self.last_factory_unit_ids.is_empty() && self.last_factory_unit_ids.len() != seat.count
        {
            return Err("the number of factory id seats has changed.");
        }

        // Each seat descends through a disjoint sequence of IDs.
        let first = match self
            .last_factory_unit_ids
            .get(seat.index)
            .copied()
            .flatten()
        {
            Some(last) => last.0.checked_sub(stride),
            None => Some(u16::MAX - offset),
        };
        Ok(
            std::iter::successors(first, move |candidate| candidate.checked_sub(stride))
                .take_while(|candidate| *candidate > 0)
                .map(UnitId)
                .filter(|id| {
                    self.last_shared_factory_unit_id
                        .is_none_or(|last| *id < last)
                        && !self.starting_unit_ids.contains(id)
                        && !self.units.iter().any(|unit| unit.unit_id() == *id)
                }),
        )
    }

    // Only on a private planning copy. Do not project the opponent's cursor.
    pub(crate) fn restore_own_issuance(&mut self, original: &Self, player: PlayerNumber) {
        let seat = factory::factory_id_seat(player);
        self.last_factory_unit_ids = vec![None; seat.count];
        if let Some(cursor) = self.last_factory_unit_ids.get_mut(seat.index) {
            *cursor = original
                .last_factory_unit_ids
                .get(seat.index)
                .copied()
                .flatten();
        }
        self.starting_unit_ids
            .extend(self.units.iter().map(Unit::unit_id));
    }

    pub(crate) fn conceal_opponent_purse(&mut self, player: PlayerNumber) {
        self.purses[player.opponent().index()] = Purse::default();
    }

    pub(crate) fn conceal_opponent_factory_inventory(&mut self, player: PlayerNumber) {
        self.factory_units
            .retain(|unit| unit.belongs_to(&self.buildings, player));
        self.factory_crates
            .retain(|stock| stock.belongs_to(&self.buildings, player));
        // Keep ID issuance history on the authoritative board.
        self.starting_unit_ids.clear();
        self.last_factory_unit_ids.clear();
        self.last_shared_factory_unit_id = None;
    }

    /// Only maps without cities omit cash income. Losing the last city reports zero.
    pub(crate) fn cash_income(&self, player: PlayerNumber) -> Option<Income> {
        let mut cities = self
            .buildings
            .iter()
            .filter(|building| building.kind == BuildingKind::City)
            .peekable();
        cities.peek()?;
        let survivors = cities
            .filter(|city| city.owner == Some(player) && !city.is_destroyed())
            .count() as i32;
        Some(Income::from_dollars(
            CITY_INCOME_DOLLARS.saturating_mul(survivors),
        ))
    }

    pub(crate) fn collect_cash_income(&mut self) -> [Option<i32>; 2] {
        PlayerNumber::ALL.map(|player| {
            let income = self.cash_income(player)?;
            Some(self.purses[player.index()].credit(income).dollars())
        })
    }

    pub(crate) fn produce_refinery_fuel(&mut self) {
        for building in &mut self.buildings {
            if building.kind == BuildingKind::Refinery && !building.is_destroyed() {
                let stock = &mut building.stock;
                stock.current = (stock.current + FUEL_PER_REFINERY_PER_TURN).min(stock.maximum);
            }
        }
    }

    /// A truck has two berths shared by passengers and supply crates.
    pub fn loading_pair(&self, mover: &Unit, target: &Unit) -> Option<(UnitId, UnitId)> {
        if mover.player_number != target.player_number
            || mover.carrier_id().is_some()
            || target.carrier_id().is_some()
        {
            return None;
        }
        let (truck, passenger) = match (mover.kind, target.kind) {
            (UnitKind::Truck, UnitKind::Infantry | UnitKind::FieldGun) => (mover, target),
            (UnitKind::Infantry | UnitKind::FieldGun, UnitKind::Truck) => (target, mover),
            _ => return None,
        };
        if self
            .units
            .iter()
            .filter(|unit| unit.carrier_id() == Some(truck.id))
            .count()
            + truck.supply_cargo.len()
            >= truck.cargo_capacity() as usize
        {
            None
        } else {
            Some((truck.id, passenger.id))
        }
    }

    pub fn physical_position(&self, unit: &Unit) -> Option<Coordinate> {
        unit.physical_position(&self.units)
    }

    /// Replenish, charge upkeep, advance exhaustion, and remove losses and their cargo.
    /// Return the last resource snapshot for death presentation and actual upkeep spending.
    pub(crate) fn finish_turn_resources(&mut self, turn_number: i32) -> ResourceSettlement {
        let full_city_units = supplies::replenish(self, turn_number);
        let mut upkeep = PlayerNumber::ALL.map(|player_number| SupplyConsumption {
            player_number,
            amount: 0,
        });
        for unit in &mut self.units {
            let consumption = &mut upkeep[unit.player_number().index()];
            let cost = unit.supplies.upkeep_per_turn;
            let city_contribution = if full_city_units.contains(&unit.id) {
                supplies::CITY_SUPPLY_BONUS
            } else {
                0
            };
            consumption.amount += unit.supplies.current.min(cost);
            unit.exhaustion = unit.exhaustion.after_upkeep(unit.supplies);
            unit.spend_supplies(cost - city_contribution);
        }
        let losses = unit_loss::exhaustion(&self.units);
        let lost: Vec<_> = self
            .units
            .iter()
            .filter(|unit| unit.exhaustion_expired() || !unit.is_alive())
            .map(Unit::unit_id)
            .collect();
        for unit in &mut self.units {
            if unit
                .carrier_id()
                .is_some_and(|carrier| lost.contains(&carrier))
            {
                unit.supplies.current = 0;
                unit.hit_points.current = 0;
            }
            if unit.exhaustion_expired() {
                unit.hit_points.current = 0;
            }
        }
        let resource_snapshot = self.units.clone();
        self.units.retain(Unit::is_alive);
        ResourceSettlement {
            losses,
            units: resource_snapshot,
            upkeep: upkeep.into(),
        }
    }

    #[cfg(test)]
    pub fn armored_combat_fixture() -> Result<Self, MapError> {
        MapDefinition::parse(include_str!("../tests/fixtures/maps/armored-combat.json"))?.scenario()
    }

    #[cfg(test)]
    pub fn combined_arms_fixture() -> Result<Self, MapError> {
        MapDefinition::parse(COMBINED_ARMS_MAP)?.scenario()
    }
}

#[cfg(test)]
mod tests {
    use std::collections::BTreeMap;

    use super::*;
    use crate::map::MapTheme;
    use crate::{
        map::RoadShape,
        test_support::{FixtureValue, TestResult},
        unit_order::UnitOrderKind,
    };

    #[test]
    fn factory_ids_descend_past_lost_starting_units_and_survive_serialization() -> TestResult<()> {
        let seat = FactoryIdSeat { index: 0, count: 1 };
        let mut definition = MapDefinition::parse(COMBINED_ARMS_MAP).fixture()?;
        definition.units.first_mut().fixture()?.id = u16::MAX;
        definition.units.get_mut(1).fixture()?.id = u16::MAX - 2;
        let mut scenario = definition.scenario().fixture()?;
        scenario
            .units
            .retain(|unit| unit.unit_id() != UnitId(u16::MAX));

        assert_eq!(
            scenario.allocate_factory_unit_id(seat),
            Ok(UnitId(u16::MAX - 1))
        );
        let saved = serde_json::to_vec(&scenario)?;
        let mut restored: Scenario = serde_json::from_slice(&saved)?;
        restored
            .units
            .retain(|unit| unit.unit_id() != UnitId(u16::MAX - 2));
        assert_eq!(
            restored.allocate_factory_unit_id(seat),
            Ok(UnitId(u16::MAX - 3))
        );
        Ok(())
    }

    #[test]
    fn factory_ids_follow_independent_sequences_for_three_seats() -> TestResult<()> {
        let mut definition = MapDefinition::parse(COMBINED_ARMS_MAP).fixture()?;
        definition.units.first_mut().fixture()?.id = u16::MAX - 3;
        let mut scenario = definition.scenario().fixture()?;
        let allocate = |scenario: &mut Scenario, index| {
            scenario.allocate_factory_unit_id(FactoryIdSeat { index, count: 3 })
        };

        assert_eq!(allocate(&mut scenario, 0), Ok(UnitId(u16::MAX)));
        assert_eq!(allocate(&mut scenario, 2), Ok(UnitId(u16::MAX - 2)));
        assert_eq!(allocate(&mut scenario, 2), Ok(UnitId(u16::MAX - 5)));
        assert_eq!(allocate(&mut scenario, 1), Ok(UnitId(u16::MAX - 1)));
        assert_eq!(allocate(&mut scenario, 0), Ok(UnitId(u16::MAX - 6)));
        assert_eq!(allocate(&mut scenario, 1), Ok(UnitId(u16::MAX - 4)));
        assert_eq!(
            scenario.allocate_factory_unit_id(FactoryIdSeat { index: 0, count: 4 }),
            Err("the number of factory id seats has changed.")
        );
        Ok(())
    }

    #[test]
    fn refinery_storage_caps_independently_and_round_trips() -> TestResult<()> {
        let mut board = Scenario::combined_arms_fixture().fixture()?;
        let refinery = |x| {
            Building::new(
                BuildingKind::Refinery,
                Coordinate::new(x, 0),
                Some(PlayerNumber::Player1),
            )
        };
        board.buildings = vec![refinery(0), refinery(1)];
        let first = board.buildings.first_mut().fixture()?;
        assert_eq!(first.stock.current, 256);
        first.stock.current = first.stock.maximum - 1;
        board.produce_refinery_fuel();
        assert_eq!(board.buildings.get(1).fixture()?.stock.current, 320);
        board.produce_refinery_fuel();
        let first = board.buildings.first().fixture()?;
        assert_eq!(first.stock.current, first.stock.maximum);
        assert_eq!(board.buildings.get(1).fixture()?.stock.current, 384);

        let mut saved = serde_json::to_value(&board)?;
        assert!(saved.get("fuel_reserves").is_none());
        let restored: Scenario = serde_json::from_value(saved.clone())?;
        assert_eq!(restored, board);

        // Old recordings have no per-building amounts to show.
        saved["fuel_reserves"] = serde_json::json!([512, 0]);
        for building in saved["depots"].as_array_mut().fixture()? {
            building["stock"] = serde_json::json!({"current": 0, "maximum": 0});
        }
        let legacy: Scenario = serde_json::from_value(saved)?;
        assert!(
            legacy
                .buildings
                .iter()
                .all(|building| building.stock().is_none())
        );
        Ok(())
    }

    #[test]
    fn factory_ids_skip_the_range_issued_by_an_older_shared_cursor() -> TestResult<()> {
        let scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut saved = serde_json::to_value(&scenario)?;
        saved
            .as_object_mut()
            .fixture()?
            .insert("last_factory_unit_id".into(), (u16::MAX - 3).into());
        let mut restored: Scenario = serde_json::from_value(saved)?;
        assert_eq!(
            restored.allocate_factory_unit_id(FactoryIdSeat { index: 0, count: 3 }),
            Ok(UnitId(u16::MAX - 6))
        );
        assert_eq!(
            restored.allocate_factory_unit_id(FactoryIdSeat { index: 2, count: 3 }),
            Ok(UnitId(u16::MAX - 5))
        );
        Ok(())
    }

    #[test]
    fn factory_id_exhaustion_never_issues_zero_or_wraps() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.last_factory_unit_ids = vec![Some(UnitId(2))];
        assert!(scenario.starting_unit_ids.contains(&UnitId(1)));
        assert_eq!(
            scenario.allocate_factory_unit_id(FactoryIdSeat { index: 0, count: 1 }),
            Err("no more unit ids are available.")
        );
        assert_eq!(scenario.last_factory_unit_ids, [Some(UnitId(2))]);
        assert_eq!(UnitId::parse("65536"), None);
        Ok(())
    }

    #[test]
    fn road_fuel_counts_cargo_and_refunds_only_discarded_terrain() -> TestResult<()> {
        let fixture = MapDefinition::parse(r#"{
            "width": 4, "height": 2, "theme": "GreenForest", "features": [], "depots": [],
            "units": [
                {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Tank", "direction": "East"},
                {"id": 2, "position": {"x": 0, "y": 1}, "playerNumber": "Player1", "kind": "Truck"},
                {"id": 3, "position": {"x": 3, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        }"#).fixture()?.scenario().fixture()?;
        let path = [
            Coordinate::new(0, 0),
            Coordinate::new(1, 0),
            Coordinate::new(2, 0),
        ];
        for shape in RoadShape::ALL {
            let road = Terrain::Road(shape);
            let map =
                Map::new(4, 2, Terrain::Plain, BTreeMap::from([(path[1], road)])).fixture()?;
            for kind in [UnitKind::Tank, UnitKind::Truck] {
                for passengers in 0..=2 {
                    for freight in 0..=(2 - passengers) {
                        let mut unit = fixture
                            .units
                            .iter()
                            .find(|unit| unit.kind() == kind)
                            .fixture()?
                            .clone();
                        unit.move_to(path[0]);
                        unit.supply_cargo =
                            vec![CargoStock::new(ResourceKind::Supply, 256); freight];
                        let slots = (passengers + freight) as i32;
                        let (ordinary, road_cost) = match kind {
                            UnitKind::Tank => (21, 15),
                            UnitKind::Truck => (8 + 2 * slots, 4 + slots),
                            _ => return Err("invalid road fixture kind".into()),
                        };
                        let initial = unit.clone();
                        let fuel = initial.fuel().fixture()?.current;
                        assert_eq!(unit.fuel_movement_cost(&map, &path[..1], passengers), 0);
                        assert_eq!(
                            unit.fuel_movement_cost(&map, &path, passengers),
                            ordinary + road_cost
                        );
                        unit.follow_terrain_path(&map, &path, passengers);
                        assert_eq!(unit.fuel().fixture()?.current, fuel - ordinary - road_cost);
                        unit.take_damage(3);
                        unit.retract_movement(&path[..2], &map, &path[1..], &initial, passengers);
                        assert_eq!(unit.fuel().fixture()?.current, fuel - road_cost);
                        assert_eq!(unit.hit_points().current(), 13);
                    }
                }
            }
        }
        Ok(())
    }

    #[test]
    fn entrenchment_survives_holds_and_rotation_but_not_movement_or_boarding() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let mut infantry = scenario.units.first().fixture()?.clone();
        let origin = infantry.board_position().fixture()?;
        infantry.dig_in();
        infantry.rotate(Direction::West);
        infantry.follow_terrain_path(&scenario.map, &[origin], 0);
        assert_eq!(infantry.entrenchment(), Entrenchment::Entrenched);
        infantry.follow_terrain_path(&scenario.map, &[origin, Coordinate::new(3, 3)], 0);
        assert_eq!(infantry.entrenchment(), Entrenchment::Exposed);
        infantry.dig_in();
        let truck = scenario
            .units
            .iter()
            .find(|unit| unit.kind() == UnitKind::Truck)
            .fixture()?
            .unit_id();
        infantry.board(truck);
        assert_eq!(infantry.entrenchment(), Entrenchment::Exposed);
        infantry.dig_in();
        assert_eq!(infantry.entrenchment(), Entrenchment::Exposed);
        let tank = scenario
            .units
            .iter_mut()
            .find(|unit| unit.kind() == UnitKind::Tank)
            .fixture()?;
        tank.dig_in();
        assert_eq!(tank.entrenchment(), Entrenchment::Exposed);
        Ok(())
    }

    #[test]
    fn walking_terrain_supply_costs_reserve_upkeep_and_charge_entered_tiles() -> TestResult<()> {
        for (kind, sketch, expected) in [
            (UnitKind::Infantry, "...", 26),
            (UnitKind::Infantry, ".::", 26),
            (UnitKind::Infantry, ".%%", 34),
            (UnitKind::Infantry, ".##", 34),
            (UnitKind::Infantry, ".^^", 34),
            (UnitKind::Infantry, ".%#", 34),
            (UnitKind::FieldGun, "...", 48),
            (UnitKind::FieldGun, ".%%", 48),
            (UnitKind::FieldGun, ".##", 48),
        ] {
            let map = Map::from_ascii(sketch).fixture()?;
            let path = [
                Coordinate::new(0, 0),
                Coordinate::new(1, 0),
                Coordinate::new(2, 0),
            ];
            let mut scenario = Scenario::combined_arms_fixture().fixture()?;
            let unit = scenario
                .units
                .iter_mut()
                .find(|unit| unit.kind() == kind)
                .fixture()?;
            unit.move_to(path[0]);
            unit.set_supplies_for_test(expected + 3);
            assert!(!unit.supplies().can_afford_movement(&map, &path));
            unit.set_supplies_for_test(expected + 4);
            assert!(unit.supplies().can_afford_movement(&map, &path));
            unit.set_supplies_for_test(128);
            let initial = unit.clone();
            unit.follow_terrain_path(&map, &path, 0);
            assert_eq!(unit.supplies().current(), 128 - expected);
            assert_eq!(unit.board_position(), Some(path[2]));
            unit.spend_supplies(12);
            unit.retract_movement(&path[..2], &map, &path[1..], &initial, 0);
            assert_eq!(unit.supplies().current(), 116 - expected / 2);
            assert_eq!(unit.board_position(), Some(path[1]));
        }
        Ok(())
    }

    #[test]
    fn map_themes_are_independent_of_base_terrain() -> TestResult<()> {
        for map_type in crate::map_id::options().map_err(|error| error.to_string())? {
            let scenario = map_type.scenario().fixture()?;
            let original_visibility =
                crate::visibility::visible_tiles(&scenario, PlayerNumber::Player1);
            for theme in [MapTheme::GreenForest, MapTheme::Desert, MapTheme::Snow] {
                let mut themed = scenario.clone();
                themed.map = themed.map.with_theme(theme);
                assert_eq!(
                    crate::visibility::visible_tiles(&themed, PlayerNumber::Player1),
                    original_visibility
                );
            }
        }

        Ok(())
    }

    #[test]
    fn passengers_derive_physical_position_without_board_occupancy() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        let truck_id = UnitId::parse("4").fixture()?;
        let passenger_id = UnitId::parse("1").fixture()?;
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == passenger_id)
            .fixture()?
            .board(truck_id);
        let destination = Coordinate::new(1, 7);
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?
            .move_to(destination);
        let passenger = scenario
            .units
            .iter()
            .find(|unit| unit.unit_id() == passenger_id)
            .fixture()?;
        assert_eq!(passenger.location, Location::Aboard(truck_id));
        assert_eq!(passenger.board_position(), None);
        assert_eq!(scenario.physical_position(passenger), Some(destination));

        let mut missing_carrier = passenger.clone();
        missing_carrier.board(UnitId::parse("999").fixture()?);
        assert_eq!(scenario.physical_position(&missing_carrier), None);
        scenario
            .units
            .iter_mut()
            .find(|unit| unit.unit_id() == truck_id)
            .fixture()?
            .board(passenger_id);
        assert_eq!(scenario.physical_position(&missing_carrier), None);
        assert_eq!(
            scenario.physical_position(
                scenario
                    .units
                    .iter()
                    .find(|unit| unit.unit_id() == passenger_id)
                    .fixture()?
            ),
            None
        );

        Ok(())
    }

    #[test]
    fn exhausted_units_get_two_full_turns_and_dead_carriers_leave_no_orphaned_cargo()
    -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        let truck_id = UnitId::parse("4").fixture()?;
        for unit in &mut scenario.units {
            match unit.id().as_str() {
                "1" => unit.board(truck_id),
                "2" | "4" | "12" => unit.supplies.current = 1,
                _ => {}
            }
        }
        for turn in 1..=2 {
            let snapshot = scenario.finish_turn_resources(turn);
            assert!(snapshot.losses.is_empty());
            for id in ["2", "4", "12"] {
                let unit = scenario
                    .units
                    .iter()
                    .find(|unit| unit.id() == id)
                    .fixture()?;
                assert_eq!(unit.exhaustion.turns_remaining(), Some(3 - turn));
                assert_eq!(unit.hit_points(), HitPoints::full());
                assert!(!unit.destroyed());
            }
        }
        let snapshot = scenario.finish_turn_resources(3);
        for id in ["1", "2", "4", "12"] {
            assert!(!scenario.units.iter().any(|unit| unit.id() == id));
            let dead = snapshot
                .units
                .iter()
                .find(|unit| unit.id() == id)
                .fixture()?;
            assert_eq!(dead.supplies.current, 0);
            assert_eq!(dead.hit_points.current, 0);
        }
        assert_eq!(scenario.units.len(), 12);
        assert!(
            scenario
                .units
                .iter()
                .all(|unit| unit.supplies.current == unit.supplies.maximum - 12)
        );
        assert!(
            scenario
                .units
                .iter()
                .all(|unit| unit.hit_points == HitPoints::full())
        );

        Ok(())
    }

    #[test]
    fn exhausted_passengers_die_without_destroying_their_carrier() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario.buildings.clear();
        let passenger = &mut scenario.units[0];
        passenger.board(UnitId::parse("4").fixture()?);
        passenger.supplies.current = 1;
        for turn in 1..=3 {
            scenario.finish_turn_resources(turn);
        }
        assert!(!scenario.units.iter().any(|unit| unit.id() == "1"));
        assert!(scenario.units.iter().any(|unit| unit.id() == "4"));
        assert_eq!(scenario.units.len(), 15);

        Ok(())
    }

    #[test]
    fn city_rest_requires_ownership_survival_and_the_same_square() -> TestResult<()> {
        let mut scenario = exhaustion_fixture()?;
        for unit in &mut scenario.units {
            unit.set_supplies_for_test(20);
        }
        let red = Some(PlayerNumber::Player1);
        let blue = Some(PlayerNumber::Player2);
        let mut damaged = Building::new(BuildingKind::City, Coordinate::new(0, 0), red);
        damaged.take_structural_hit();
        let enemy = Building::new(BuildingKind::City, Coordinate::new(3, 0), red);
        let mut ruins = Building::new(BuildingKind::City, Coordinate::new(4, 0), blue);
        ruins.sabotage();
        scenario.buildings = vec![damaged, enemy, ruins];

        scenario.finish_turn_resources(1);
        let supplies: Vec<_> = scenario
            .units
            .iter()
            .map(|unit| unit.supplies().current())
            .collect();
        // Friendly city, adjacent tile, enemy city, friendly ruins.
        assert_eq!(supplies, [17, 16, 16, 16]);
        Ok(())
    }

    #[test]
    fn city_supply_precedes_upkeep_and_cannot_sustain_an_exhausted_unit() -> TestResult<()> {
        let mut scenario = exhaustion_fixture()?;
        scenario.units.truncate(1);
        let unit = scenario.units.first_mut().fixture()?;
        scenario.buildings.push(Building::new(
            BuildingKind::City,
            unit.board_position().fixture()?,
            Some(unit.player_number()),
        ));
        let maximum = unit.supplies().maximum();
        scenario.finish_turn_resources(1);
        let unit = scenario.units.first_mut().fixture()?;
        assert_eq!(unit.supplies().current(), maximum - 3);
        unit.set_supplies_for_test(4);
        scenario.finish_turn_resources(2);
        let unit = scenario.units.first_mut().fixture()?;
        assert_eq!(unit.supplies().current(), 1);
        assert_eq!(unit.exhaustion, Exhaustion::Supplied);
        unit.set_supplies_for_test(3);
        for turn in 3..=4 {
            scenario.finish_turn_resources(turn);
            let unit = scenario.units.first().fixture()?;
            assert_eq!(unit.supplies().current(), 0);
            assert_eq!(unit.exhaustion.turns_remaining(), Some(5 - turn));
        }
        let expired = scenario.finish_turn_resources(5);
        assert_eq!(expired.losses.len(), 1);
        assert!(scenario.units.is_empty());
        Ok(())
    }

    #[test]
    fn city_supply_saves_finite_stock_and_combines_with_cargo_for_passengers() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        scenario
            .units
            .retain(|unit| unit.id() == "1" || unit.id() == "4");
        let truck = scenario.units.last_mut().fixture()?;
        let position = truck.board_position().fixture()?;
        let truck_id = truck.unit_id();
        truck.set_supplies_for_test(truck.supplies().maximum() - 1);
        truck.set_fuel_for_test(10);
        truck
            .supply_cargo
            .push(CargoStock::new(ResourceKind::Supply, 4));
        let passenger = scenario.units.first_mut().fixture()?;
        passenger.board(truck_id);
        passenger.set_supplies_for_test(0);
        passenger.set_exhaustion_for_test(1);
        scenario.buildings = vec![Building::new(
            BuildingKind::City,
            position,
            Some(passenger.player_number()),
        )];
        let settlement = scenario.finish_turn_resources(1);
        assert!(settlement.losses.is_empty());
        let passenger = scenario.units.first().fixture()?;
        assert_eq!(passenger.exhaustion, Exhaustion::Supplied);
        assert_eq!(passenger.supplies().current(), 1);
        let truck = scenario.units.last().fixture()?;
        assert_eq!(truck.supplies().current(), truck.supplies().maximum() - 4);
        assert_eq!(truck.fuel().fixture()?.current, 10);
        assert!(truck.supply_cargo.is_empty());
        scenario.finish_turn_resources(2);
        let truck = scenario.units.last().fixture()?;
        assert_eq!(truck.supplies().current(), truck.supplies().maximum() - 7);
        Ok(())
    }

    #[test]
    fn final_turn_replenishment_rescues_exhaustion_but_upkeep_only_deliveries_do_not()
    -> TestResult<()> {
        let mut scenario = exhaustion_fixture()?;
        scenario.units.truncate(1);
        let unit = scenario.units.first_mut().fixture()?;
        unit.set_supplies_for_test(4);
        let position = unit.board_position().fixture()?;
        scenario.finish_turn_resources(1);
        assert_eq!(
            scenario
                .units
                .first()
                .fixture()?
                .exhaustion
                .turns_remaining(),
            Some(2)
        );

        scenario.supply_crates.push(GroundSupplyCrate {
            position,
            stock: CargoStock::new(ResourceKind::Supply, 4),
        });
        scenario.finish_turn_resources(2);
        assert_eq!(
            scenario
                .units
                .first()
                .fixture()?
                .exhaustion
                .turns_remaining(),
            Some(1)
        );
        scenario.supply_crates.push(GroundSupplyCrate {
            position,
            stock: CargoStock::new(ResourceKind::Supply, 5),
        });
        let rescued = scenario.finish_turn_resources(3);
        assert!(rescued.losses.is_empty());
        let unit = scenario.units.first().fixture()?;
        assert_eq!(unit.supplies().current(), 1);
        assert_eq!(unit.exhaustion, Exhaustion::Supplied);
        assert_eq!(unit.hit_points(), HitPoints::full());
        scenario.finish_turn_resources(4);
        assert_eq!(
            scenario
                .units
                .first()
                .fixture()?
                .exhaustion
                .turns_remaining(),
            Some(2)
        );
        Ok(())
    }

    #[test]
    fn exhaustion_survives_serialization_and_is_private_resource_data() -> TestResult<()> {
        let mut scenario = exhaustion_fixture()?;
        for unit in &mut scenario.units {
            unit.set_supplies_for_test(0);
        }
        scenario.finish_turn_resources(1);
        let mut restored: Scenario = serde_json::from_slice(&serde_json::to_vec(&scenario)?)?;
        assert_eq!(restored, scenario);
        for unit in &mut restored.units {
            assert_eq!(
                unit.resources().fixture()?.exhaustion_turns_remaining,
                Some(2)
            );
            assert!(!unit.destroyed());
            if unit.kind() != UnitKind::Truck {
                let state = combat::combat_state(unit, UnitOrderKind::AttackMove, false);
                assert_eq!(state.weapon, combat::WeaponReadiness::InsufficientSupplies);
            }
            let mut concealed = unit.clone();
            concealed.conceal_resources();
            assert!(concealed.resources().is_none());
            concealed.assume_full_resources();
            assert_eq!(concealed.exhaustion, Exhaustion::Supplied);

            let mut legacy = serde_json::to_value(&unit)?;
            legacy.as_object_mut().fixture()?.remove("exhaustion");
            let legacy: Unit = serde_json::from_value(legacy)?;
            assert_eq!(legacy.exhaustion, Exhaustion::Supplied);
        }
        restored.finish_turn_resources(2);
        assert!(
            restored
                .units
                .iter()
                .all(|unit| unit.exhaustion.turns_remaining() == Some(1))
        );
        let expired = restored.finish_turn_resources(3);
        assert_eq!(expired.losses.len(), scenario.units.len());
        assert!(restored.units.is_empty());
        Ok(())
    }

    fn exhaustion_fixture() -> TestResult<Scenario> {
        MapDefinition::parse(r#"{
            "width":5,"height":1,"theme":"GreenForest","features":[],"depots":[],
            "units":[
                {"id":1,"position":{"x":0,"y":0},"playerNumber":"Player1","kind":"Infantry","direction":"East"},
                {"id":2,"position":{"x":1,"y":0},"playerNumber":"Player1","kind":"Tank","direction":"East"},
                {"id":3,"position":{"x":3,"y":0},"playerNumber":"Player2","kind":"FieldGun","direction":"West"},
                {"id":4,"position":{"x":4,"y":0},"playerNumber":"Player2","kind":"Truck","direction":null}
            ]
        }"#).fixture()?.scenario().fixture()
    }

    #[test]
    fn public_type_stats_do_not_reveal_current_resources() -> TestResult<()> {
        let mut scenario = exhaustion_fixture()?;
        for unit in &mut scenario.units {
            unit.set_supplies_for_test(1);
            unit.set_fuel_for_test(2);
            unit.conceal_resources();
        }
        let schema = juniper::RootNode::new(
            scenario,
            juniper::EmptyMutation::<()>::new(),
            juniper::EmptySubscription::<()>::new(),
        );
        let (value, errors) = juniper::execute_sync(
            "{ unitStats { movement { kind budget } supplies { maximum current upkeepPerTurn movementPerTile roughTerrainSurcharge } fuel { maximum current movementPerTile movementPerCargoSlot } combat { range shotCost indirectShotCost readinessCost indirectRange } maximumHitPoints cargoCapacity } units { resources { supplies { current } } } }",
            None,
            &schema,
            &juniper::Variables::new(),
            &(),
        )?;
        assert!(errors.is_empty(), "{errors:?}");
        let result = serde_json::to_value(value)?;
        for unit in result["units"].as_array().fixture()? {
            assert!(unit["resources"].is_null());
        }
        let stats = result["unitStats"].as_array().fixture()?;
        assert_eq!(stats.len(), 4);
        for entry in stats {
            let kind = match entry["movement"]["kind"].as_str().fixture()? {
                "INFANTRY" => UnitKind::Infantry,
                "TANK" => UnitKind::Tank,
                "FIELD_GUN" => UnitKind::FieldGun,
                "TRUCK" => UnitKind::Truck,
                _ => return Err("unknown unit stats kind".into()),
            };
            let supplies = Supplies::for_kind(kind);
            assert_eq!(entry["supplies"]["maximum"], supplies.maximum());
            assert_eq!(entry["supplies"]["current"], supplies.maximum());
            assert_eq!(
                entry["supplies"]["movementPerTile"],
                supplies.movement_per_tile()
            );
            assert_eq!(entry["combat"]["shotCost"], combat::rules(kind).shot_cost);
            assert_eq!(
                entry["combat"]["indirectShotCost"],
                combat::rules(kind).indirect_shot_cost
            );
            assert_eq!(entry["maximumHitPoints"], HitPoints::full().maximum());
            assert_eq!(entry["cargoCapacity"], kind.cargo_capacity());
            match Fuel::for_kind(kind) {
                Some(fuel) => {
                    assert_eq!(entry["fuel"]["current"], fuel.maximum);
                    assert_eq!(entry["fuel"]["movementPerTile"], fuel.movement_per_tile);
                }
                None => assert!(entry["fuel"].is_null()),
            }
        }
        Ok(())
    }

    #[test]
    fn units_start_with_full_health_and_resources() -> TestResult<()> {
        let mut scenario = Scenario::combined_arms_fixture().fixture()?;
        for unit in &scenario.units {
            assert_eq!(
                unit.hit_points(),
                HitPoints {
                    current: 16,
                    maximum: 16
                }
            );
            let (maximum, movement_per_tile) = match unit.kind {
                UnitKind::Infantry => (192, 13),
                UnitKind::FieldGun => (512, 24),
                UnitKind::Tank => (128, 0),
                UnitKind::Truck => (96, 0),
            };
            assert_eq!(unit.supplies.current, maximum);
            assert_eq!(unit.supplies.maximum, maximum);
            assert_eq!(unit.supplies.movement_per_tile, movement_per_tile);
            assert_eq!(unit.supplies.upkeep_per_turn, 4);
            match unit.kind {
                UnitKind::Tank | UnitKind::Truck => {
                    let capacity = if unit.kind == UnitKind::Tank {
                        512
                    } else {
                        256
                    };
                    assert_eq!(
                        unit.fuel(),
                        Some(Fuel {
                            current: capacity,
                            maximum: capacity,
                            movement_per_tile: if unit.kind == UnitKind::Tank { 21 } else { 8 },
                            movement_per_cargo_slot: if unit.kind == UnitKind::Truck {
                                2
                            } else {
                                0
                            },
                        })
                    );
                }
                UnitKind::Infantry | UnitKind::FieldGun => assert_eq!(unit.fuel(), None),
            }
        }
        scenario.units[0].follow_path(&[Coordinate::new(3, 7), Coordinate::new(3, 6)], 0);
        scenario.finish_turn_resources(1);
        assert!(
            scenario
                .units
                .iter()
                .all(|unit| unit.hit_points() == HitPoints::full())
        );

        Ok(())
    }

    #[test]
    fn following_paths_turns_units_and_keeps_facing_on_hold() -> TestResult<()> {
        let mut unit = Scenario::combined_arms_fixture().fixture()?.units.remove(0);
        for (from, to, expected) in [
            ((3, 7), (3, 6), Direction::North),
            ((3, 6), (4, 6), Direction::East),
            ((4, 6), (4, 7), Direction::South),
            ((4, 7), (3, 7), Direction::West),
        ] {
            unit.follow_path(
                &[Coordinate::new(from.0, from.1), Coordinate::new(to.0, to.1)],
                0,
            );
            assert_eq!(unit.direction(), Some(expected));
            assert_eq!(
                unit.board_position().fixture()?,
                Coordinate::new(to.0, to.1)
            );
        }
        unit.follow_path(&[unit.board_position().fixture()?], 0);
        assert_eq!(unit.direction(), Some(Direction::West));
        unit.follow_path(
            &[
                Coordinate::new(3, 7),
                Coordinate::new(4, 7),
                Coordinate::new(5, 7),
                Coordinate::new(5, 8),
            ],
            0,
        );
        assert_eq!(unit.direction(), Some(Direction::South));

        Ok(())
    }

    #[test]
    fn sprite_facing_retains_last_horizontal_direction_across_vertical_moves() -> TestResult<()> {
        for kind in [UnitKind::Infantry, UnitKind::Tank, UnitKind::FieldGun] {
            for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
                let mut unit = Scenario::combined_arms_fixture()
                    .fixture()?
                    .units
                    .into_iter()
                    .find(|unit| unit.kind == kind && unit.player_number == player_number)
                    .fixture()?;
                unit.follow_path(
                    &[
                        Coordinate::new(4, 8),
                        Coordinate::new(3, 8),
                        Coordinate::new(3, 7),
                    ],
                    0,
                );
                assert_eq!(unit.direction(), Some(Direction::North));
                assert_eq!(unit.sprite_facing(), SpriteFacing::Left);
                unit.follow_path(&[Coordinate::new(3, 7), Coordinate::new(3, 8)], 0);
                assert_eq!(unit.sprite_facing(), SpriteFacing::Left);
                unit.rotate(Direction::South);
                assert_eq!(unit.sprite_facing(), SpriteFacing::Left);
                unit.rotate(Direction::East);
                unit.follow_path(&[Coordinate::new(3, 8), Coordinate::new(3, 7)], 0);
                assert_eq!(unit.direction(), Some(Direction::North));
                assert_eq!(unit.sprite_facing(), SpriteFacing::Right);
                unit.follow_path(&[Coordinate::new(3, 7)], 0);
                assert_eq!(unit.sprite_facing(), SpriteFacing::Right);
            }
        }

        Ok(())
    }

    #[test]
    fn trucks_have_no_direction_after_moves_or_holds() -> TestResult<()> {
        let mut unit = Scenario::combined_arms_fixture()
            .fixture()?
            .units
            .into_iter()
            .find(|unit| unit.kind == UnitKind::Truck)
            .fixture()?;
        assert_eq!(unit.direction(), None);
        unit.follow_path(
            &[
                unit.board_position().fixture()?,
                Coordinate::new(3, 7),
                Coordinate::new(3, 8),
            ],
            0,
        );
        assert_eq!(unit.board_position().fixture()?, Coordinate::new(3, 8));
        assert_eq!(unit.direction(), None);
        unit.follow_path(&[unit.board_position().fixture()?], 0);
        assert_eq!(unit.direction(), None);

        Ok(())
    }

    #[test]
    fn trucks_face_horizontal_travel_without_combat_direction() -> TestResult<()> {
        for player_number in [PlayerNumber::Player1, PlayerNumber::Player2] {
            let mut unit = Scenario::combined_arms_fixture()
                .fixture()?
                .units
                .into_iter()
                .find(|unit| unit.kind == UnitKind::Truck && unit.player_number == player_number)
                .fixture()?;
            for (from, to, facing) in [
                ((4, 8), (3, 8), SpriteFacing::Left),
                ((3, 8), (3, 7), SpriteFacing::Left),
                ((3, 7), (3, 8), SpriteFacing::Left),
                ((3, 8), (4, 8), SpriteFacing::Right),
                ((4, 8), (4, 7), SpriteFacing::Right),
            ] {
                unit.follow_path(
                    &[Coordinate::new(from.0, from.1), Coordinate::new(to.0, to.1)],
                    0,
                );
                assert_eq!(unit.direction(), None);
                assert_eq!(unit.sprite_facing(), facing);
            }
            unit.follow_path(&[Coordinate::new(4, 7)], 0);
            unit.rotate(Direction::West);
            assert_eq!(unit.direction(), None);
            assert_eq!(unit.sprite_facing(), SpriteFacing::Right);
        }

        Ok(())
    }
}

#[graphql_object]
impl Scenario {
    fn map(&self) -> &Map {
        &self.map
    }
    fn buildings(&self) -> &[Building] {
        &self.buildings
    }
    fn units(&self) -> &[Unit] {
        &self.units
    }
    fn supply_crates(&self) -> &[GroundSupplyCrate] {
        &self.supply_crates
    }
    fn supply_rules(&self) -> SupplyRules {
        supplies::rules()
    }

    /// Dollars paid each turn for each surviving city.
    fn income_per_city(&self) -> i32 {
        CITY_INCOME_DOLLARS
    }

    fn unit_stats(&self) -> Vec<UnitStats> {
        unit_stats()
    }
}

#[graphql_object]
impl Building {
    fn hp(&self) -> BuildingHp {
        self.hit_points()
    }
    fn kind(&self) -> BuildingKind {
        self.kind
    }
    fn position(&self) -> Coordinate {
        self.position
    }
    fn owner(&self) -> Option<PlayerNumber> {
        self.owner
    }
    fn stock(&self) -> Option<&ResourceStock> {
        // Legacy recordings predate local refinery storage and have a zero maximum.
        let stored = match self.kind {
            BuildingKind::Refinery => !self.is_destroyed() && self.stock.maximum > 0,
            _ => self.kind.resource_kind().is_some(),
        };
        (stored && self.stock_visible).then_some(&self.stock)
    }
}
