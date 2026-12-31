// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The times in which a token of a bot was live, and who was shown it.

use crate::arrange::Arrange as _;
use crate::ids::UserId;

/// Sorted spans that do not overlap, both ends included. A live token has no end.
#[derive(Default)]
struct Spans(Vec<(i64, i64)>);

impl Spans {
    fn merge(&mut self) {
        self.0.retain(|(start, end)| start <= end);
        self.0.arrange();
        self.0.dedup_by(|next, last| {
            let touches = next.0 <= last.1;
            if touches {
                last.1 = last.1.max(next.1);
            }
            touches
        });
    }

    fn hold(&self, at: i64) -> bool {
        let after = self.0.partition_point(|&(start, _)| start <= at);
        after > 0 && self.0[after - 1].1 >= at
    }
}

/// When the member held a token of a bot, among the times anybody did.
#[derive(Default)]
pub(super) struct Held {
    theirs: Spans,
    anyones: Spans,
}

impl Held {
    pub(super) fn add(&mut self, is_theirs: bool, created_at: i64, revoked_at: Option<i64>) {
        let span = (created_at, revoked_at.unwrap_or(i64::MAX));
        self.anyones.0.push(span);
        if is_theirs {
            self.theirs.0.push(span);
        }
    }

    pub(super) fn is_any_theirs(&self) -> bool {
        !self.theirs.0.is_empty()
    }

    /// Sorted once, after the last [`Self::add`], for [`Self::at`] to search.
    pub(super) fn merged(mut self) -> Self {
        self.theirs.merge();
        self.anyones.merge();
        self
    }

    /// Whether what the bot made then goes with the member: they held a token, or no token is
    /// on record for that time at all.
    pub(super) fn at(&self, at: i64) -> bool {
        self.theirs.hold(at) || !self.anyones.hold(at)
    }
}

/// The tokens of one bot by the time they began, to find whose was live at a given time.
pub(in crate::store) struct Issued(Vec<(i64, i64, Option<UserId>)>);

impl Issued {
    /// Each token as when it began, when it ended if it has, and who was shown it.
    pub(in crate::store) fn new(
        tokens: impl Iterator<Item = (i64, Option<i64>, Option<UserId>)>,
    ) -> Self {
        let span = |(from, to, by): (i64, Option<i64>, _)| (from, to.unwrap_or(i64::MAX), by);
        let mut spans: Vec<_> = tokens.map(span).collect();
        spans.arrange_by_key(|&(from, to, _)| (from, to));
        Self(spans)
    }

    pub(in crate::store) fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// Who was shown the token live at `at`, if one is on record.
    pub(in crate::store) fn author_at(&self, at: i64) -> Option<UserId> {
        let after = self.0.partition_point(|&(from, ..)| from <= at);
        let &(_, to, by) = self.0[..after].last()?;
        by.filter(|_| to >= at)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn held(tokens: &[(bool, i64, Option<i64>)]) -> Held {
        let mut held = Held::default();
        for &(is_theirs, from, to) in tokens {
            held.add(is_theirs, from, to);
        }
        held.merged()
    }

    #[test]
    fn a_time_is_theirs_while_they_held_a_token_and_when_nobody_is_known_to_have() {
        let held = held(&[
            (false, 40, None),
            (true, 10, Some(20)),
            (false, 20, Some(30)),
            (true, 15, Some(18)),
        ]);
        for (at, is_theirs) in [
            (5, true),
            (10, true),
            (19, true),
            (20, true),
            (21, false),
            (30, false),
            (35, true),
            (40, false),
            (i64::MAX, false),
        ] {
            assert_eq!(held.at(at), is_theirs, "{at}");
        }
    }

    #[test]
    fn a_token_that_ended_before_it_began_covers_nothing() {
        let held = held(&[(false, 50, Some(40)), (false, 10, None)]);
        assert!(held.at(5));
        assert!(!held.at(45));
    }
}
