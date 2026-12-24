// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Numbers that depend only on the seed and on what they are for.

pub const EPOCH_MS: u64 = 1_420_070_400_000;
const LOW: u64 = (1 << 22) - 1;

/// One round of splitmix64 per part.
pub fn mix(parts: &[u64]) -> u64 {
    let mut state = 0x9e37_79b9_7f4a_7c15_u64;
    for part in parts {
        state = state
            .wrapping_add(*part)
            .wrapping_add(0x9e37_79b9_7f4a_7c15);
        state = (state ^ (state >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        state = (state ^ (state >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        state ^= state >> 31;
    }
    state
}

/// The snowflake of `ms` (unix) with `low` as its worker and counter bits.
pub fn snowflake(ms: u64, low: u64) -> u64 {
    ((ms - EPOCH_MS) << 22) | (low & LOW)
}

pub fn ms_of(snowflake: u64) -> u64 {
    (snowflake >> 22) + EPOCH_MS
}

/// Discord writes six digits and an offset, not `Z`.
pub fn iso(ms: u64) -> String {
    let at = jiff::Timestamp::from_millisecond(ms as i64).expect("a time Discord has seen");
    at.strftime("%Y-%m-%dT%H:%M:%S.%6f+00:00").to_string()
}

pub fn from_iso(text: &str) -> Option<u64> {
    let at: jiff::Timestamp = text.parse().ok()?;
    u64::try_from(at.as_millisecond()).ok()
}
