//! Editable scenario data. Resources are initialized by the ordinary game rules.
use crate::{
    graphql::Context,
    map::{Coordinate, Map, MapError, MapTheme, Terrain, TerrainValue},
    map_id::MapId,
    map_thumbnail,
    player_number::PlayerNumber,
    scenario::{BuildingKind, Direction, Scenario, UnitKind},
};
use juniper::{FieldResult, GraphQLEnum, graphql_object};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize, GraphQLEnum)]
pub enum MapReleaseStatus {
    #[default]
    Draft,
    Released,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MapDefinition {
    /// Selection copy; older definitions without metadata remain loadable.
    #[serde(default)]
    pub description: String,
    #[serde(default, rename = "releaseStatus")]
    pub release_status: MapReleaseStatus,
    #[serde(default, rename = "matchMaking")]
    pub match_making: bool,
    pub width: u16,
    pub height: u16,
    pub theme: MapTheme,
    pub features: Vec<TerrainPlacement>,
    // Keep the on-disk map key for compatibility with existing releases.
    #[serde(rename = "depots")]
    pub buildings: Vec<BuildingPlacement>,
    pub units: Vec<UnitPlacement>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct TerrainPlacement {
    pub position: Coordinate,
    pub terrain: Terrain,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct BuildingPlacement {
    pub position: Coordinate,
    pub kind: BuildingKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub owner: Option<PlayerNumber>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct UnitPlacement {
    pub id: u16,
    pub position: Coordinate,
    #[serde(rename = "playerNumber")]
    pub player_number: PlayerNumber,
    pub kind: UnitKind,
    /// Starting facing. For trucks this sets sprite orientation only, and
    /// older maps can omit it to use the team's default.
    pub direction: Option<Direction>,
}

pub struct NamedMap {
    pub map_type: MapId,
    pub definition: MapDefinition,
}

#[graphql_object(context = Context)]
impl NamedMap {
    fn map_type(&self) -> MapId {
        self.map_type.clone()
    }
    fn definition(&self) -> &MapDefinition {
        &self.definition
    }
    fn thumbnail_url(&self) -> FieldResult<String> {
        Ok(map_thumbnail::url(&self.definition)?)
    }
}

#[graphql_object(context = Context)]
impl MapDefinition {
    fn match_making(&self) -> bool {
        self.match_making
    }

    fn release_status(&self) -> MapReleaseStatus {
        self.release_status
    }
    fn description(&self) -> &str {
        &self.description
    }
    fn width(&self) -> i32 {
        i32::from(self.width)
    }
    fn height(&self) -> i32 {
        i32::from(self.height)
    }
    fn theme(&self) -> MapTheme {
        self.theme
    }
    fn features(&self) -> &[TerrainPlacement] {
        &self.features
    }
    fn buildings(&self) -> &[BuildingPlacement] {
        &self.buildings
    }
    fn units(&self) -> &[UnitPlacement] {
        &self.units
    }
}

#[graphql_object(context = Context)]
impl TerrainPlacement {
    fn position(&self) -> Coordinate {
        self.position
    }
    fn terrain(&self) -> TerrainValue {
        self.terrain.into()
    }
}
#[graphql_object(context = Context)]
impl BuildingPlacement {
    fn position(&self) -> Coordinate {
        self.position
    }
    fn kind(&self) -> BuildingKind {
        self.kind
    }
    fn owner(&self) -> Option<PlayerNumber> {
        self.owner
    }
}
#[graphql_object(context = Context)]
impl UnitPlacement {
    fn id(&self) -> i32 {
        i32::from(self.id)
    }
    fn position(&self) -> Coordinate {
        self.position
    }
    fn player_number(&self) -> PlayerNumber {
        self.player_number
    }
    fn kind(&self) -> UnitKind {
        self.kind
    }
    fn direction(&self) -> Option<Direction> {
        self.direction
    }
}

impl MapDefinition {
    pub fn parse(json: &str) -> Result<Self, MapError> {
        serde_json::from_str(json).map_err(|error| MapError::InvalidDefinition(error.to_string()))
    }

    pub fn terrain_map(&self) -> Result<Map, MapError> {
        let invalid = |message: &str| MapError::InvalidDefinition(message.into());
        if self.width > 64 || self.height > 64 {
            return Err(invalid("maps must be at most 64 × 64 tiles"));
        }
        let mut features = BTreeMap::new();
        for feature in &self.features {
            if features.insert(feature.position, feature.terrain).is_some() {
                return Err(invalid("duplicate terrain position"));
            }
        }
        let map =
            Map::new(self.width, self.height, Terrain::Plain, features)?.with_theme(self.theme);
        let mut building_positions = BTreeSet::new();
        for building in &self.buildings {
            match (building.kind.requires_owner(), building.owner) {
                (true, None) => {
                    return Err(invalid(
                        "cities, factories, and refineries require an owner",
                    ));
                }
                (false, Some(_)) => {
                    return Err(invalid(
                        "only cities, factories, and refineries can have an owner",
                    ));
                }
                _ => {}
            }
            if !map.contains(building.position) {
                return Err(MapError::PositionOutOfBounds(building.position));
            }
            if !building_positions.insert(building.position) {
                return Err(invalid("two buildings cannot share a tile"));
            }
        }
        if self.units.len() > 256 {
            return Err(invalid("maps must have at most 256 units"));
        }
        let mut ids = BTreeSet::new();
        let mut positions = BTreeSet::new();
        for unit in &self.units {
            if unit.id == 0 || !ids.insert(unit.id) {
                return Err(invalid("unit ids must be unique and greater than zero"));
            }
            if !map.contains(unit.position) {
                return Err(MapError::PositionOutOfBounds(unit.position));
            }
            if !positions.insert(unit.position) {
                return Err(invalid("two units cannot share a tile"));
            }
            if map.tile_at(unit.position) == Some(Terrain::Mountains)
                && unit.kind != UnitKind::Infantry
            {
                return Err(invalid("only infantry can start on mountains"));
            }
            if map.tile_at(unit.position) == Some(Terrain::Water) {
                return Err(invalid("units cannot start on water"));
            }
            match (unit.kind, unit.direction) {
                (UnitKind::Truck, _) | (_, Some(_)) => {}
                (_, None) => return Err(invalid("combat units require a facing")),
            }
        }
        Ok(map)
    }

    pub fn scenario(&self) -> Result<Scenario, MapError> {
        Scenario::from_definition(self)
    }

    pub fn playable_scenario(&self) -> Result<Scenario, MapError> {
        let scenario = self.scenario()?;
        let both_sides_can_fight = PlayerNumber::ALL
            .into_iter()
            .all(|player| scenario.can_field_combat_units(player));
        if !both_sides_can_fight {
            return Err(MapError::InvalidDefinition(
                "each player needs a combat unit or both a city and a factory that can deploy infantry".into(),
            ));
        }
        Ok(scenario)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map::RoadShape,
        scenario::SpriteFacing,
        test_support::{COMBINED_ARMS_MAP, FixtureValue, TestResult},
    };

    #[test]
    fn owned_building_placements_require_and_preserve_their_owner() -> TestResult<()> {
        for kind in [
            BuildingKind::City,
            BuildingKind::Factory,
            BuildingKind::Refinery,
        ] {
            let mut definition = definition()?;
            definition.buildings.first_mut().fixture()?.kind = kind;
            assert!(definition.scenario().is_err());

            definition.buildings.first_mut().fixture()?.owner = Some(PlayerNumber::Player2);
            let saved = serde_json::to_string(&definition)?;
            let scenario = MapDefinition::parse(&saved)
                .fixture()?
                .scenario()
                .fixture()?;
            let building = scenario.buildings.first().fixture()?;
            assert_eq!(building.kind, kind);
            assert_eq!(building.owner, Some(PlayerNumber::Player2));
            if kind == BuildingKind::Refinery {
                assert_eq!(building.hit_points().maximum, 2);
                assert_eq!(building.stock.current, 256);
                assert_eq!(building.stock.maximum, 4096);
            } else {
                assert_eq!(building.hit_points().maximum, 3);
                assert_eq!(building.stock.maximum, 0);
            }

            definition.buildings.first_mut().fixture()?.kind = BuildingKind::Fortress;
            assert!(definition.scenario().is_err());
        }
        Ok(())
    }

    #[test]
    fn fortresses_round_trip_with_eight_hp_and_no_resource_stock() -> TestResult<()> {
        let json = serde_json::json!({
            "width": 3, "height": 2, "theme": "GreenForest", "features": [],
            "depots": [{"position": {"x": 1, "y": 0}, "kind": "Fortress"}],
            "units": [
                {"id": 1, "position": {"x": 1, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                {"id": 2, "position": {"x": 2, "y": 1}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
            ]
        });
        let definition = MapDefinition::parse(&json.to_string()).fixture()?;
        let saved = serde_json::to_string(&definition)?;
        let mut scenario = MapDefinition::parse(&saved)
            .fixture()?
            .scenario()
            .fixture()?;
        let fortress = scenario.buildings.first().fixture()?;
        assert_eq!(fortress.kind, BuildingKind::Fortress);
        assert_eq!(fortress.hit_points().current, 8);
        assert_eq!(fortress.hit_points().maximum, 8);
        assert_eq!(fortress.stock.current, 0);
        assert_eq!(fortress.stock.maximum, 0);
        assert!(fortress.kind.resource_kind().is_none());
        let infantry = scenario.units.first_mut().fixture()?;
        infantry.set_supplies_for_test(100);
        let upkeep = infantry.supplies().upkeep_per_turn();
        scenario.finish_turn_resources(1);
        assert_eq!(
            scenario.units.first().fixture()?.supplies().current(),
            100 - upkeep
        );
        // Building positions share the existing occupancy validation.
        let mut overlapping = definition;
        overlapping.buildings.push(BuildingPlacement {
            position: Coordinate::new(1, 0),
            kind: BuildingKind::Supply,
            owner: None,
        });
        assert!(overlapping.scenario().is_err());
        Ok(())
    }

    #[test]
    fn explicit_road_variants_survive_map_json_and_scenario_loading() -> TestResult<()> {
        for shape in RoadShape::ALL {
            let road = Terrain::Road(shape);
            let json = serde_json::json!({
                "width": 3, "height": 2, "theme": "GreenForest",
                "features": [{ "position": { "x": 1, "y": 0 }, "terrain": road }],
                "depots": [],
                "units": [
                    { "id": 1, "position": { "x": 0, "y": 0 }, "playerNumber": "Player1", "kind": "Tank", "direction": "East" },
                    { "id": 2, "position": { "x": 2, "y": 1 }, "playerNumber": "Player2", "kind": "Infantry", "direction": "West" }
                ]
            });
            let definition = MapDefinition::parse(&json.to_string()).fixture()?;
            let saved = serde_json::to_string(&definition)?;
            let reloaded = MapDefinition::parse(&saved).fixture()?;
            let scenario = reloaded.scenario().fixture()?;
            assert_eq!(scenario.map.tile_at(Coordinate::new(1, 0)), Some(road));
        }
        Ok(())
    }

    #[test]
    fn starting_trucks_use_authored_facing_for_their_sprites() -> TestResult<()> {
        let definition = MapDefinition::parse(
            r#"{
                "width": 4, "height": 1, "theme": "GreenForest",
                "features": [], "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Truck", "direction": "West"},
                    {"id": 2, "position": {"x": 1, "y": 0}, "playerNumber": "Player2", "kind": "Truck", "direction": "East"},
                    {"id": 3, "position": {"x": 2, "y": 0}, "playerNumber": "Player1", "kind": "Truck", "direction": null},
                    {"id": 4, "position": {"x": 3, "y": 0}, "playerNumber": "Player2", "kind": "Truck"}
                ]
            }"#,
        )
        .fixture()?;
        let scenario = definition.scenario().fixture()?;
        let sprite_facings: Vec<_> = scenario
            .units
            .iter()
            .map(|unit| unit.sprite_facing())
            .collect();
        assert_eq!(
            sprite_facings,
            [
                SpriteFacing::Left,
                SpriteFacing::Right,
                SpriteFacing::Right,
                SpriteFacing::Left,
            ]
        );
        assert!(scenario.units.iter().all(|unit| unit.direction().is_none()));
        Ok(())
    }

    fn definition() -> TestResult<MapDefinition> {
        MapDefinition::parse(COMBINED_ARMS_MAP).fixture()
    }

    #[test]
    fn starting_terrain_blocks_water_but_accepts_beaches_for_every_unit() -> TestResult<()> {
        let original = MapDefinition::parse(
            r#"{
                "width": 3, "height": 1, "theme": "GreenForest",
                "features": [{"position": {"x": 0, "y": 0}, "terrain": "Water"}],
                "depots": [],
                "units": [
                    {"id": 1, "position": {"x": 0, "y": 0}, "playerNumber": "Player1", "kind": "Infantry", "direction": "East"},
                    {"id": 2, "position": {"x": 2, "y": 0}, "playerNumber": "Player2", "kind": "Infantry", "direction": "West"}
                ]
            }"#,
        ).fixture()?;
        for kind in [
            UnitKind::Infantry,
            UnitKind::Tank,
            UnitKind::Truck,
            UnitKind::FieldGun,
        ] {
            let mut draft = original.clone();
            let unit = draft.units.first_mut().fixture()?;
            unit.kind = kind;
            unit.direction = if kind == UnitKind::Truck {
                None
            } else {
                Some(Direction::East)
            };
            assert_eq!(
                draft.terrain_map().err(),
                Some(MapError::InvalidDefinition(
                    "units cannot start on water".into()
                ))
            );
            draft.features.clear();
            draft.features.push(TerrainPlacement {
                position: Coordinate::new(0, 0),
                terrain: Terrain::Beach,
            });
            draft.scenario().fixture()?;
        }
        Ok(())
    }

    #[test]
    fn validates_occupancy_bounds_ids_player_numbers_and_facing() -> TestResult<()> {
        let original = definition()?;
        original.scenario().fixture()?;
        let mut draft = original.clone();
        draft.units.push(draft.units.first().fixture()?.clone());
        assert!(draft.scenario().is_err());
        let mut draft = original.clone();
        draft.width = 0;
        assert!(draft.scenario().is_err());
        let mut draft = original.clone();
        draft.units.first_mut().fixture()?.direction = None;
        assert!(draft.scenario().is_err());
        let mut draft = original.clone();
        for unit in &mut draft.units {
            if unit.player_number == PlayerNumber::Player2 {
                unit.kind = UnitKind::Truck;
            }
        }
        assert!(draft.playable_scenario().is_err());
        let mut draft = original.clone();
        draft.buildings.first_mut().fixture()?.position = Coordinate::new(64, 64);
        assert!(draft.scenario().is_err());
        let mut draft = original;
        let unit = draft.units.first_mut().fixture()?;
        unit.kind = UnitKind::Tank;
        draft.features.push(TerrainPlacement {
            position: unit.position,
            terrain: Terrain::Mountains,
        });
        assert!(draft.scenario().is_err());
        Ok(())
    }
}
