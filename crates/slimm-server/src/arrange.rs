// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Stable sorting that is compiled once. The standard library's is 4 KB for each type and closure,
//! which made 360 KB for short lists. A list of many thousands is better off with that one.

use std::cmp::Ordering;
use std::collections::BTreeMap;

/// What `collect` makes of pairs, one `insert` at a time: `collect` sorts a copy of them first,
/// with the standard sort.
pub(crate) fn map_of<K: Ord, V>(pairs: impl IntoIterator<Item = (K, V)>) -> BTreeMap<K, V> {
    let mut map = BTreeMap::new();
    for (key, value) in pairs {
        map.insert(key, value);
    }
    map
}

/// [`map_of`] for a JSON object.
pub(crate) fn object_of(
    pairs: impl IntoIterator<Item = (String, serde_json::Value)>,
) -> serde_json::Map<String, serde_json::Value> {
    let mut object = serde_json::Map::new();
    for (key, value) in pairs {
        object.insert(key, value);
    }
    object
}

pub(crate) trait Arrange<T> {
    /// Sorts as `sort` does. Equal items keep their turn.
    fn arrange(&mut self)
    where
        T: Ord;

    /// Sorts as `sort_by` does.
    fn arrange_by(&mut self, compare: impl FnMut(&T, &T) -> Ordering);

    /// Sorts as `sort_by_key` does.
    fn arrange_by_key<K: Ord>(&mut self, key: impl FnMut(&T) -> K);
}

impl<T> Arrange<T> for [T] {
    fn arrange(&mut self)
    where
        T: Ord,
    {
        self.arrange_by(Ord::cmp);
    }

    fn arrange_by(&mut self, mut compare: impl FnMut(&T, &T) -> Ordering) {
        let mut from = order(self.len(), &mut |a, b| compare(&self[a], &self[b]));
        put_in_order(&mut from, &mut |a, b| self.swap(a, b));
    }

    fn arrange_by_key<K: Ord>(&mut self, mut key: impl FnMut(&T) -> K) {
        self.arrange_by(|a, b| key(a).cmp(&key(b)));
    }
}

/// For each place of the sorted list, where its item is now.
#[inline(never)]
fn order(len: usize, compare: &mut dyn FnMut(usize, usize) -> Ordering) -> Vec<usize> {
    let mut from: Vec<usize> = (0..len).collect();
    from.sort_by(|a, b| compare(*a, *b));
    from
}

/// Moves every item to its place, along each circle of places that take from one another.
#[inline(never)]
fn put_in_order(from: &mut [usize], swap: &mut dyn FnMut(usize, usize)) {
    for start in 0..from.len() {
        let mut at = start;
        loop {
            let source = std::mem::replace(&mut from[at], at);
            if source == start {
                break;
            }
            swap(at, source);
            at = source;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_order_of_a_list_with_equals_comes_out_as_from_the_standard_library() {
        for len in 0..=6_u32 {
            for picture in 0..4_u32.pow(len) {
                let list = (0..len).map(|at| (picture / 4_u32.pow(at) % 4, at.to_string()));
                let mut list: Vec<(u32, String)> = list.collect();
                let mut expected = list.clone();
                expected.sort_by_key(|(key, _)| *key);
                list.arrange_by_key(|(key, _)| *key);
                assert_eq!(list, expected);
                expected.sort_by_key(|(key, _)| std::cmp::Reverse(*key));
                list.arrange_by(|a, b| b.0.cmp(&a.0));
                assert_eq!(list, expected);
            }
        }
    }

    #[test]
    fn a_long_list_is_sorted_and_equals_keep_their_turn() {
        let mut list: Vec<(u32, u32)> = (0..5000).map(|at| (at * 7919 % 613, at)).collect();
        let mut expected = list.clone();
        expected.sort_by_key(|(key, _)| *key);
        list.arrange_by_key(|(key, _)| *key);
        assert_eq!(list, expected);
    }
}
