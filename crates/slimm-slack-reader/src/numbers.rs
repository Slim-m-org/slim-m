// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Slack names things by text and messages by their time; a Space's copy goes by numbers that rise
//! with time. The same thing always gets the same number, from this file or a later one.

use sha2::{Digest, Sha256};
use slimm_discord::ids::{EPOCH_MS, Snowflake};

/// Numbers that say nothing about a time stay below this. As times they lie in the first weeks of
/// 2015, months before Discord opened, so they meet none of Discord's either.
pub const TIMELESS: u64 = 1 << 53;
/// Places for one moment. Two channels share a moment often, because Slack counts from zero
/// within a second in many of its times.
const PLACES: u64 = 2000;
/// From one place to the next; the odd ones belong to answers that also stand in the channel.
pub const STEP: u64 = 2;
/// The bits that hold the place: numbers that differ in no others are of the same microsecond.
pub const MOMENT: u64 = 4095;
const LATEST_MS: i64 = 4_000_000_000_000;

fn hash(kind: &str, id: &str) -> u64 {
    let digest = Sha256::digest(format!("{kind}:{id}"));
    u64::from_be_bytes(digest[..8].try_into().expect("eight bytes"))
}

fn at(ms: i64, low: u64) -> Snowflake {
    let since = ms - EPOCH_MS as i64;
    Snowflake(((since << 22) as u64) | low & 0x3f_ffff)
}

/// A person, a workspace, an app, a file or an emoji.
pub fn timeless(kind: &str, id: &str) -> Snowflake {
    Snowflake((hash(kind, id) % TIMELESS).max(1))
}

/// Slack promises an id of a person to be their own within a workspace only, so who somebody is
/// takes this and [`workspace`].
pub fn person(id: &str) -> Snowflake {
    timeless("user", id)
}

pub fn workspace(id: &str) -> Snowflake {
    timeless("workspace", id)
}

/// A channel, which keeps the day it was made.
pub fn channel(id: &str, created: Option<i64>) -> Snowflake {
    let made = created.filter(|seconds| (1..LATEST_MS / 1000).contains(seconds));
    let Some(seconds) = made else {
        return timeless("channel", id);
    };
    let hash = hash("channel", id);
    // Whole seconds are all Slack says, so the rest is free to tell channels apart.
    at(seconds * 1000 + (hash >> 32) as i64 % 1000, hash)
}

/// The microseconds of `1355517523.000005`.
fn micros(ts: &str) -> Option<i64> {
    let (seconds, rest) = ts.split_once('.').unwrap_or((ts, "0"));
    let is_plain = |text: &str| !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit());
    if !is_plain(seconds) || !is_plain(rest) || rest.len() > 6 {
        return None;
    }
    let rest: i64 = format!("{rest:0<6}").parse().ok()?;
    let micros = seconds.parse::<i64>().ok()?.checked_mul(1_000_000)?;
    let micros = micros.checked_add(rest)?;
    (1..LATEST_MS * 1000).contains(&micros).then_some(micros)
}

pub fn ms_of(ts: &str) -> Option<i64> {
    micros(ts).map(|micros| micros / 1000)
}

/// A message, by its channel and time. Those of one channel are in order down to the microsecond.
pub fn message(channel: &str, ts: &str) -> Option<Snowflake> {
    let micros = micros(ts)?;
    let place = hash("place", channel) % PLACES * STEP;
    Some(at(
        micros / 1000,
        ((micros % 1000) as u64 * (MOMENT + 1)) | place,
    ))
}

/// The same answer once more, as it stands in the channel.
pub fn in_channel_too(answer: Snowflake) -> Snowflake {
    Snowflake(answer.0 | 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn messages_of_a_channel_rise_with_time_across_2015() {
        let times = [
            "1355517523.000005",
            "1355517523.000006",
            "1420070399.999999",
            "1420070400.000000",
            "1420070400.0009",
            "1700000000.123456",
        ];
        let numbers = times.map(|ts| message("C1", ts).unwrap());
        assert!(numbers.is_sorted());
        for (number, ts) in numbers.iter().zip(times) {
            assert_eq!(Some(number.unix_ms() as i64), ms_of(ts), "{ts}");
            assert!(in_channel_too(*number) > *number);
        }
        assert_ne!(message("C1", times[0]), message("C2", times[0]));
    }

    #[test]
    fn only_a_time_is_a_time() {
        for wrong in [
            "",
            "x",
            "-1.0",
            "1.2345678",
            "1.",
            "99999999999999.0",
            "0",
            "1e9",
        ] {
            assert_eq!(message("C1", wrong), None, "{wrong}");
        }
    }

    #[test]
    fn a_channel_keeps_its_day_and_has_one_without() {
        assert_eq!(
            channel("C1", Some(1_360_782_804)).unix_ms() / 1000,
            1_360_782_804
        );
        assert_eq!(channel("C1", None), channel("C1", Some(0)));
        assert!(channel("C1", None).0 < TIMELESS);
    }
}
