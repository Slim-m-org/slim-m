// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Working out the order of all channels, or categories, from a few that move. Libraries number the
//! text channels of a category apart from its voice channels; here they share one order, so each
//! kind is put in its order within the places its kind holds.

use std::collections::{BTreeMap, HashMap};

use crate::arrange::Arrange as _;
use crate::ids::ChannelCategoryId;

/// Where one channel shall go. A parent of `None` leaves it where it is.
#[derive(Clone, Copy, Default, Debug)]
pub struct Move {
    pub position: Option<i64>,
    pub parent: Option<Option<ChannelCategoryId>>,
    /// Take over the new category's overwrites.
    pub sync: bool,
}

/// What moves, and where to.
pub type Moves<Id> = HashMap<Id, Move>;

/// Where something is now.
#[derive(Clone, Copy)]
pub(in crate::store) struct Row<Id> {
    pub(in crate::store) id: Id,
    pub(in crate::store) parent: Option<ChannelCategoryId>,
    pub(in crate::store) position: i64,
    pub(in crate::store) voice: bool,
}

/// The rows of each category after the moves, a category that is left empty included. One that
/// lands on another's place goes behind it when it came from before, and before it otherwise.
pub(in crate::store) fn arrange<Id: Copy + Eq + Ord + std::hash::Hash>(
    mut rows: Vec<Row<Id>>,
    moves: &Moves<Id>,
) -> BTreeMap<Option<ChannelCategoryId>, Vec<Id>> {
    rows.arrange_by_key(|row| (row.position, row.id));
    let mut before: BTreeMap<_, Vec<&Row<Id>>> = BTreeMap::new();
    let mut after: BTreeMap<_, Vec<&Row<Id>>> = BTreeMap::new();
    let parent = |row: &Row<Id>| {
        let to = moves.get(&row.id).and_then(|to| to.parent);
        to.unwrap_or(row.parent)
    };
    for row in &rows {
        before.entry(row.parent).or_default().push(row);
        after.entry(row.parent).or_default();
        after.entry(parent(row)).or_default().push(row);
    }
    let key = |row: &&Row<Id>| {
        let from = (parent(row) == row.parent).then_some(row.position);
        let to = moves.get(&row.id).and_then(|to| to.position);
        match (to, from) {
            (Some(to), Some(from)) => (to, to.cmp(&from)),
            (Some(to), None) => (to, std::cmp::Ordering::Less),
            (None, Some(from)) => (from, std::cmp::Ordering::Equal),
            // Moved without a place: to the end.
            (None, None) => (i64::MAX, std::cmp::Ordering::Equal),
        }
    };
    let arranged = after.into_iter().map(|(category, mut rows)| {
        let stayed = before.get(&category).into_iter().flatten();
        let stayed = stayed.filter(|row| parent(row) == category);
        let came = rows.iter().filter(|row| row.parent != category);
        let kinds: Vec<bool> = stayed.chain(came).map(|row| row.voice).collect();
        rows.arrange_by_key(key);
        let (voice, text): (Vec<&Row<Id>>, Vec<&Row<Id>>) =
            rows.into_iter().partition(|row| row.voice);
        let (mut voice, mut text) = (voice.into_iter(), text.into_iter());
        let next = |is_voice: bool| if is_voice { voice.next() } else { text.next() };
        let ids: Vec<Id> = kinds
            .into_iter()
            .filter_map(next)
            .map(|row| row.id)
            .collect();
        (category, ids)
    });
    crate::arrange::map_of(arranged)
}

#[cfg(test)]
mod tests {
    use super::*;

    type Asked = (char, Option<i64>, Option<Option<ChannelCategoryId>>);

    fn home(n: u128) -> Option<ChannelCategoryId> {
        Some(ChannelCategoryId(uuid::Uuid::from_u128(n)))
    }

    /// Text channels are small letters and voice channels large ones, `ab` and `VW` in one category.
    fn after(moves: &[Asked]) -> Vec<String> {
        let row = |(at, id): (usize, char), parent| Row {
            id,
            parent,
            position: at as i64,
            voice: id.is_uppercase(),
        };
        let first = "aVbcW".chars().enumerate().map(|one| row(one, home(1)));
        let other = "x".chars().enumerate().map(|one| row(one, home(2)));
        let rows = first.chain(other).collect();
        let moves = moves.iter().map(|&(id, position, parent)| {
            let to = Move {
                position,
                parent,
                sync: false,
            };
            (id, to)
        });
        let arranged = arrange(rows, &moves.collect());
        arranged.into_values().map(String::from_iter).collect()
    }

    #[test]
    fn a_channel_moves_among_its_own_kind() {
        assert_eq!(after(&[]), ["aVbcW", "x"]);
        assert_eq!(after(&[('c', Some(0), None)]), ["cVabW", "x"]);
        assert_eq!(after(&[('a', Some(3), None)]), ["bVcaW", "x"]);
        assert_eq!(after(&[('W', Some(0), None)]), ["aWbcV", "x"]);
    }

    #[test]
    fn a_full_list_of_places_is_taken_as_it_is() {
        let all = [
            ('a', Some(2), None),
            ('b', Some(0), None),
            ('c', Some(1), None),
        ];
        assert_eq!(after(&all), ["bVcaW", "x"]);
    }

    #[test]
    fn a_channel_that_comes_from_elsewhere_goes_to_the_end_or_its_place() {
        assert_eq!(after(&[('x', None, Some(home(1)))]), ["aVbcWx", ""]);
        assert_eq!(after(&[('x', Some(0), Some(home(1)))]), ["xVabWc", ""]);
        assert_eq!(after(&[('b', None, Some(None))]), ["b", "aVcW", "x"]);
    }
}
