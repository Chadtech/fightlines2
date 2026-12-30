//! Edits are anchored at the original observation. A truck edit can include
//! passenger orders that must stay with the truck.
use super::Search;
use crate::{
    ai::{
        artillery_spotters, coordinate_input, distance, hold,
        memory::Contact,
        neighbors,
        search::{can_sabotage, direct_target, end},
    },
    combat,
    game_log::Submission,
    map::Coordinate,
    scenario::{Direction, Scenario, Unit, UnitKind},
    turns::{UnitOrderInput, UnloadOrderInput, legal_unload},
};
use rand::{rngs::StdRng, seq::SliceRandom};
use std::collections::BTreeSet;

const UNIT_LIMIT: usize = 4;

#[derive(Clone, Copy, Eq, Ord, PartialEq, PartialOrd)]
pub(super) enum Category {
    AttackInPlace,
    AmbushContact,
    Ambush,
    Bombard,
    UnloadPassengers,
}

pub(super) struct Edit {
    pub(super) category: Category,
    pub(super) primary: UnitOrderInput,
    passengers: Vec<UnitOrderInput>,
    pub(super) prior: f32,
}

impl Edit {
    fn new(category: Category, primary: UnitOrderInput) -> Self {
        Self {
            category,
            primary,
            passengers: Vec::new(),
            prior: 0.,
        }
    }

    fn unload(
        route: &UnitOrderInput,
        exits: Vec<UnloadOrderInput>,
        passengers: &[UnitOrderInput],
    ) -> Self {
        let mut edit = Self::new(Category::UnloadPassengers, route.clone());
        edit.primary.unloads = Some(exits);
        edit.passengers = passengers.to_vec();
        edit
    }

    pub(super) fn apply(&self, parent: &Submission) -> Result<Submission, &'static str> {
        let mut result = parent.clone();
        for order in std::iter::once(&self.primary).chain(&self.passengers) {
            let slot = result
                .orders
                .iter_mut()
                .find(|o| o.unit_id == order.unit_id)
                .ok_or("tactical edit missing original order")?;
            slot.clone_from(order);
        }
        Ok(result)
    }
}

struct Position<'a> {
    board: &'a Scenario,
    enemies: Vec<Coordinate>,
    targets: BTreeSet<Coordinate>,
}

#[derive(Clone, Copy, Eq, Ord, PartialEq, PartialOrd)]
enum Role {
    Frontline,
    Artillery,
    Transport,
}

#[derive(Clone, Copy, Eq, Ord, PartialEq, PartialOrd)]
enum Priority {
    FirstOfRole,
    Additional,
    Idle,
}

struct Candidate<'a> {
    unit: &'a Unit,
    origin: Coordinate,
    active_role: Option<Role>,
    edits: Vec<Edit>,
}

impl Position<'_> {
    // Frontier-3 gives loaded trucks and potential saboteurs priority
    // even when they have no unload or combat edit for the scorer.
    fn candidate<'a>(
        &self,
        teacher: &Submission,
        unit: &'a Unit,
        origin: Coordinate,
    ) -> Result<Candidate<'a>, &'static str> {
        let (active_role, edits) = match unit.kind() {
            UnitKind::Truck => {
                let route = teacher
                    .orders
                    .iter()
                    .find(|o| o.unit_id == unit.id())
                    .ok_or("missing truck plan")?;
                let passengers: Vec<_> = self
                    .board
                    .units
                    .iter()
                    .filter(|u| u.carrier_id() == Some(unit.unit_id()))
                    .collect();
                if passengers.is_empty() {
                    (None, Vec::new())
                } else {
                    let edits = self.unloads(unit, origin, route, &passengers)?;
                    (Some(Role::Transport), edits)
                }
            }
            UnitKind::Infantry | UnitKind::Tank | UnitKind::FieldGun => {
                let edits = self.contact(unit, origin);
                let active = !edits.is_empty() || can_sabotage(self.board, unit, origin);
                let role = if unit.kind() == UnitKind::FieldGun {
                    Role::Artillery
                } else {
                    Role::Frontline
                };
                (active.then_some(role), edits)
            }
        };
        Ok(Candidate {
            unit,
            origin,
            active_role,
            edits,
        })
    }

    fn contact(&self, unit: &Unit, origin: Coordinate) -> Vec<Edit> {
        let mut result = Vec::new();
        let rules = combat::rules(unit.kind());
        for &target in &self.enemies {
            if let UnitKind::Tank | UnitKind::Infantry = unit.kind()
                && let Some(direction) = Direction::between(origin, target)
            {
                let mut attack = hold(unit, origin);
                attack.direction = Some(direction);
                attack.attack_move = Some(true);
                result.push(Edit::new(Category::AttackInPlace, attack));
            }
            if distance(origin, target) <= rules.range
                && let Some(direction) = direct_target(origin, target)
            {
                let mut ambush = hold(unit, origin);
                ambush.direction = Some(direction);
                ambush.ambush = Some(true);
                result.push(Edit::new(Category::AmbushContact, ambush));
            }
        }
        if combat::can_afford_indirect_fire(unit) {
            for &tile in &self.targets {
                if combat::within_indirect_range(origin, tile, rules.indirect_range) {
                    let mut order = hold(unit, origin);
                    order.indirect_fire = Some(coordinate_input(tile));
                    result.push(Edit::new(Category::Bombard, order));
                }
            }
        }
        result
    }

    /// Try several exits both before travel and at the planned destination.
    /// Held passenger orders use the carrier's initial square for both.
    fn unloads(
        &self,
        truck: &Unit,
        origin: Coordinate,
        route: &UnitOrderInput,
        passengers: &[&Unit],
    ) -> Result<Vec<Edit>, &'static str> {
        let waiting = passengers
            .iter()
            .map(|u| hold(u, origin))
            .collect::<Vec<_>>();
        let mut options = vec![];
        let mut approaches = vec![hold(truck, origin)];
        if route.path.len() > 1 {
            let mut advance = hold(truck, origin);
            advance.path.clone_from(&route.path);
            approaches.push(advance);
        }
        for advance in approaches {
            let dest = end(&advance).ok_or("missing truck destination")?;
            for passenger in passengers {
                let legal = |u: &Unit, p| legal_unload(self.board, u, p, Some(truck.unit_id()));
                for tile in neighbors(dest).filter(|&p| legal(passenger, p)) {
                    let exit = UnloadOrderInput::new(passenger.unit_id(), tile);
                    options.push(Edit::unload(&advance, vec![exit.clone()], &waiting));
                    if let Some(other) = passengers
                        .iter()
                        .find(|u| u.unit_id() != passenger.unit_id())
                        && let Some(second) =
                            neighbors(dest).find(|&p| p != tile && legal(other, p))
                    {
                        let exits = vec![exit, UnloadOrderInput::new(other.unit_id(), second)];
                        options.push(Edit::unload(&advance, exits, &waiting));
                    }
                }
            }
        }
        Ok(options)
    }
}

fn ambushes(
    search: &Search<'_>,
    unit: &Unit,
    origin: Coordinate,
) -> Result<Vec<Edit>, &'static str> {
    let blocked = search
        .teacher
        .orders
        .iter()
        .filter(|o| o.unit_id != unit.id())
        .filter_map(end)
        .collect();
    let goal = artillery_spotters::strategic_goal(search.board, unit)?;
    let contact = Contact::near(search.contacts, unit, origin);
    let choices = artillery_spotters::candidates(
        search.board,
        unit,
        &blocked,
        &goal,
        contact,
        &BTreeSet::new(),
    )?;
    Ok(choices
        .into_iter()
        .filter(|order| order.indirect_fire.is_none() && order.ambush == Some(true))
        .map(|order| Edit::new(Category::Ambush, order))
        .collect())
}

pub(super) fn groups(
    search: &Search<'_>,
    rng: &mut StdRng,
) -> Result<Vec<Vec<Edit>>, &'static str> {
    let board = search.board;
    let side = search.teacher.player_number;
    let enemies: Vec<_> = board
        .units
        .iter()
        .filter(|u| u.player_number() != side)
        .filter_map(Unit::board_position)
        .collect();
    let aims = board
        .buildings
        .iter()
        .filter(|b| b.owner == Some(side.opponent()) && !b.is_destroyed())
        .map(|b| b.position);
    let targets = enemies
        .iter()
        .copied()
        .chain(aims)
        .chain(search.contacts.iter().map(|c| c.position))
        .filter(|&p| {
            !board
                .units
                .iter()
                .any(|u| u.player_number() == side && u.board_position() == Some(p))
        })
        .collect();
    let position = Position {
        board,
        enemies,
        targets,
    };
    let mut candidates = Vec::new();
    for unit in board.units.iter().filter(|u| u.player_number() == side) {
        let Some(origin) = unit.board_position() else {
            continue;
        };
        candidates.push(position.candidate(search.teacher, unit, origin)?);
    }
    // Shuffle all on-board units once. Stable sorting keeps that order
    // within each priority, including units with no immediate action.
    candidates.shuffle(rng);
    let mut roles = BTreeSet::new();
    let mut queue = candidates
        .into_iter()
        .map(|candidate| {
            let priority = match candidate.active_role {
                Some(role) if roles.insert(role) => Priority::FirstOfRole,
                Some(_) => Priority::Additional,
                None => Priority::Idle,
            };
            (priority, candidate)
        })
        .collect::<Vec<_>>();
    queue.sort_by_key(|(priority, _)| *priority);
    let mut result = Vec::new();
    for (_, mut candidate) in queue.into_iter().take(UNIT_LIMIT) {
        candidate
            .edits
            .extend(ambushes(search, candidate.unit, candidate.origin)?);
        result.push(candidate.edits);
    }
    Ok(result)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map_definition::MapDefinition,
        player_number::PlayerNumber,
        test_support::{FixtureValue, TestResult},
        visibility,
    };

    #[test]
    fn tank_contact_attacks_only_adjacent_enemies() -> TestResult {
        let board = MapDefinition::parse(
            r#"{
                "width":5,"height":3,"theme":"GreenForest","features":[],"depots":[],
                "units":[
                    {"id":1,"playerNumber":"Player1","kind":"Tank","direction":"East","position":{"x":2,"y":1}},
                    {"id":2,"playerNumber":"Player1","kind":"Infantry","direction":"East","position":{"x":3,"y":2}},
                    {"id":3,"playerNumber":"Player2","kind":"Infantry","direction":"East","position":{"x":1,"y":1}},
                    {"id":4,"playerNumber":"Player2","kind":"Infantry","direction":"West","position":{"x":4,"y":1}}
                ]
            }"#,
        )
        .fixture()?
        .scenario()
        .fixture()?;
        let side = PlayerNumber::Player1;
        let visible = visibility::visible_tiles(&board, side);
        let board = visibility::observed_scenario(&board, side, &visible);
        let tank = board
            .units
            .iter()
            .find(|u| u.kind() == UnitKind::Tank)
            .fixture()?;
        let origin = tank.board_position().fixture()?;
        let position = Position {
            board: &board,
            enemies: board
                .units
                .iter()
                .filter(|u| u.player_number() != side)
                .filter_map(Unit::board_position)
                .collect(),
            targets: BTreeSet::new(),
        };
        let edits = position.contact(tank, origin);
        let directions = |category| {
            edits
                .iter()
                .filter(|edit| edit.category == category)
                .map(|edit| edit.primary.direction)
                .collect::<Vec<_>>()
        };
        assert_eq!(directions(Category::AttackInPlace), [Some(Direction::West)]);
        assert!(directions(Category::AmbushContact).contains(&Some(Direction::East)));
        Ok(())
    }
}
