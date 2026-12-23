// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! slim-m's permission bits and Discord's, both ways.

/// Each slim-m bit with the Discord bit that stands for it when Discord's bits are read.
const PAIRS: [(u32, u32); 18] = [
    (0, 3),
    (1, 10),
    (2, 11),
    (3, 13),
    (4, 4),
    (5, 28),
    (6, 1),
    (7, 2),
    (8, 0),
    (9, 6),
    (10, 15),
    (11, 20),
    (12, 21),
    (15, 5),
    (16, 17),
    (18, 7),
    (19, 24),
    (22, 26),
];

/// The soundboard bit pairs too, but lies past the others in Discord's numbering.
const SOUNDBOARD: (u32, u32) = (21, 42);

/// Discord bits slim-m does not tell apart: whoever holds the slim-m bit holds these as well.
const IMPLIED: [(u32, u32); 23] = [
    (1, 16),
    (2, 12),
    (2, 14),
    (2, 18),
    (2, 31),
    (2, 35),
    (2, 36),
    (2, 37),
    (2, 38),
    (2, 46),
    (2, 49),
    (3, 51),
    (4, 34),
    (6, 22),
    (6, 23),
    (6, 27),
    (6, 40),
    (11, 25),
    (12, 9),
    (12, 45),
    (15, 29),
    (15, 30),
    (15, 43),
];

pub const ADMINISTRATOR: u64 = 1 << 3;
pub const VIEW_CHANNEL: u64 = 1 << 10;
pub const SEND_MESSAGES: u64 = 1 << 11;
pub const MANAGE_MESSAGES: u64 = 1 << 13;
pub const MANAGE_GUILD: u64 = 1 << 5;
pub const MANAGE_WEBHOOKS: u64 = 1 << 29;
pub const MANAGE_THREADS: u64 = 1 << 34;
pub const USE_APPLICATION_COMMANDS: u64 = 1 << 31;
/// Every bit Discord defines today; what an administrator resolves to.
pub const ALL: u64 = (1 << 53) - 1 - (1 << 47);

/// slim-m's bits as Discord would show them.
pub fn to_discord(slim: i64) -> u64 {
    PAIRS
        .iter()
        .chain([&SOUNDBOARD])
        .chain(&IMPLIED)
        .filter(|(ours, _)| slim >> ours & 1 == 1)
        .fold(0, |bits, (_, theirs)| bits | 1 << theirs)
}

/// [`to_discord`] for resolved rights, where an administrator holds everything.
pub fn resolved(slim: i64) -> u64 {
    if slim & 1 == 1 { ALL } else { to_discord(slim) }
}

/// The rights [`IMPLIED`] gives a person with their role, but no bot: one is asked for them by name.
const NAMED_FOR_BOTS: u64 = MANAGE_WEBHOOKS | MANAGE_THREADS;

/// [`to_discord`] for a bot's own role, which holds of those rights only the `approved` ones.
pub fn of_bot(slim: i64, approved: u64) -> u64 {
    to_discord(slim) & !NAMED_FOR_BOTS | approved & NAMED_FOR_BOTS
}

/// [`of_bot`] for resolved rights, where an administrator holds everything.
pub fn resolved_of_bot(slim: i64, approved: u64) -> u64 {
    if slim & 1 == 1 {
        ALL
    } else {
        of_bot(slim, approved)
    }
}

/// What an overwrite allows and denies. It cannot give a bot those rights, nor touch Manage
/// Webhooks, which counts for the whole server; who is denied Manage Channels loses the threads.
pub fn overwrite(allow: i64, deny: i64) -> (u64, u64) {
    (
        to_discord(allow) & !NAMED_FOR_BOTS,
        to_discord(deny) & !MANAGE_WEBHOOKS,
    )
}

/// Discord's bits as slim-m stores them; `before` keeps the slim-m bits Discord has no name for.
pub fn to_slim(discord: u64, before: i64) -> i64 {
    let paired = || PAIRS.iter().chain([&SOUNDBOARD]);
    let known = paired().fold(0i64, |bits, (ours, _)| bits | 1 << ours);
    paired()
        .filter(|(_, theirs)| discord >> theirs & 1 == 1)
        .fold(before & !known, |bits, (ours, _)| bits | 1 << ours)
}

/// Reads a permission value the way libraries send it: a decimal string or a number.
pub fn parse(value: &serde_json::Value) -> Option<u64> {
    match value {
        serde_json::Value::String(text) => text.parse().ok(),
        serde_json::Value::Number(number) => number.as_u64(),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_slim_bit_that_has_a_name_there_survives_the_way_and_back() {
        for (ours, _) in PAIRS.iter().chain([&SOUNDBOARD]) {
            let bit = 1i64 << ours;
            assert_eq!(to_slim(to_discord(bit), 0), bit, "bit {ours}");
        }
    }

    #[test]
    fn a_pair_never_uses_a_bit_twice() {
        let mut seen = std::collections::HashSet::new();
        for (_, theirs) in PAIRS.iter().chain([&SOUNDBOARD]) {
            assert!(
                seen.insert(theirs),
                "Discord bit {theirs} stands for two of ours"
            );
        }
    }

    #[test]
    fn bits_discord_does_not_know_are_kept_and_never_granted() {
        let canvas = 1 << 13;
        assert_eq!(to_slim(0, canvas), canvas);
        assert_eq!(to_slim(u64::MAX, 0) & canvas, 0);
    }

    #[test]
    fn taking_a_bit_away_takes_it_away() {
        let before = 1 << 1 | 1 << 2 | 1 << 13;
        assert_eq!(to_slim(VIEW_CHANNEL, before), 1 << 1 | 1 << 13);
    }

    #[test]
    fn an_administrator_has_everything() {
        assert_eq!(resolved(1), ALL);
        assert_eq!(resolved(1 << 1) & SEND_MESSAGES, 0);
    }

    #[test]
    fn a_bots_role_shows_only_what_the_bot_was_approved_for() {
        let large = 1 << 4 | 1 << 15;
        let named = MANAGE_WEBHOOKS | MANAGE_THREADS;
        assert_eq!(to_discord(large) & named, named);
        assert_eq!(of_bot(large, 0) & named, 0);
        assert_eq!(of_bot(0, MANAGE_THREADS | MANAGE_GUILD), MANAGE_THREADS);
        assert_eq!(resolved_of_bot(1, 0), ALL);
        assert_eq!(
            resolved_of_bot(large, MANAGE_WEBHOOKS) & named,
            MANAGE_WEBHOOKS
        );
    }

    #[test]
    fn an_overwrite_gives_no_such_right_and_takes_only_the_threads() {
        let large = 1 << 4 | 1 << 15;
        let (allow, deny) = overwrite(large, large);
        assert_eq!(allow & (MANAGE_WEBHOOKS | MANAGE_THREADS), 0);
        assert_eq!(deny & (MANAGE_WEBHOOKS | MANAGE_THREADS), MANAGE_THREADS);
    }

    #[test]
    fn both_spellings_of_a_value_are_read() {
        assert_eq!(parse(&serde_json::json!("1024")), Some(VIEW_CHANNEL));
        assert_eq!(parse(&serde_json::json!(1024)), Some(VIEW_CHANNEL));
        assert_eq!(parse(&serde_json::json!(null)), None);
    }
}
