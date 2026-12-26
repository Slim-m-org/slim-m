// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One rule between slim-m's UUIDv7 and Discord's snowflake, both ways.
//!
//! A snowflake is the id's millisecond plus the low 22 bits of the UUID. An
//! imported object gets a UUID built around its Discord id, so the same rule
//! gives the original id back and a second import finds the same row.

use hmac::{Hmac, Mac};
use sha2::Sha256;
use uuid::Uuid;

/// Discord's epoch, the first millisecond of 2015.
pub const EPOCH_MS: u64 = 1_420_070_400_000;
const LOW_BITS: u32 = 22;
const LOW_MASK: u64 = (1 << LOW_BITS) - 1;
const MAX_MS: u64 = (1 << 48) - 1;
/// Snowflakes are kept in signed 64-bit columns.
const MAX_SINCE_EPOCH: u64 = (1 << 41) - 1;

/// What an id names. Discord reuses one number across kinds (a server and its
/// everyone role, a thread and its first message), so a lookup always has one.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum Kind {
    Guild = 1,
    Channel = 2,
    Message = 3,
    User = 4,
    Role = 5,
    Emoji = 6,
    Attachment = 7,
    Webhook = 8,
    Command = 9,
    Interaction = 10,
    Sticker = 11,
    Sound = 12,
}

/// Discord's own are 63-bit numbers. A number whose highest bit is set stands for a moment before
/// 2015, which something copied from elsewhere can have: read as signed, all of them rise with time.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash)]
pub struct Snowflake(pub u64);

impl Ord for Snowflake {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        (self.0 as i64).cmp(&(other.0 as i64))
    }
}

impl PartialOrd for Snowflake {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}

impl Snowflake {
    pub fn parse(text: &str) -> Option<Self> {
        let digits = !text.is_empty() && text.bytes().all(|b| b.is_ascii_digit());
        digits.then(|| text.parse().ok().map(Self)).flatten()
    }

    pub fn unix_ms(self) -> u64 {
        EPOCH_MS.saturating_add_signed(self.0 as i64 >> LOW_BITS)
    }

    /// The first number of a millisecond.
    pub fn first_at(unix_ms: i64) -> Self {
        let since = unix_ms.clamp(0, MAX_MS as i64) - EPOCH_MS as i64;
        Self((since.min(MAX_SINCE_EPOCH as i64) << LOW_BITS) as u64)
    }

    /// What `id` was made from by [`Self::imported_uuid`], whenever that was; `None` for any other id.
    pub fn imported_from(id: Uuid, kind: Kind, key: &[u8; 32]) -> Option<Self> {
        let bits = id.as_u128();
        let low = bits as u64 & LOW_MASK;
        let number = Self(Self::first_at((bits >> 80) as i64).0 | low);
        number.is_imported(id, kind, key).then_some(number)
    }

    /// `None` for an id from before 2015 or too far ahead: it needs a stored override.
    pub fn from_uuid(id: Uuid) -> Option<Self> {
        let bits = id.as_u128();
        let since = u64::try_from(bits >> 80).ok()?.checked_sub(EPOCH_MS)?;
        (since <= MAX_SINCE_EPOCH).then_some(Self((since << LOW_BITS) | (bits as u64 & LOW_MASK)))
    }

    /// Every UUIDv7 that maps to this snowflake lies in this range; the caller
    /// keeps those whose [`Snowflake::from_uuid`] is equal.
    pub fn uuid_range(self) -> (Uuid, Uuid) {
        let ms = u128::from(self.unix_ms().min(MAX_MS));
        (
            Uuid::from_u128(ms << 80),
            Uuid::from_u128((ms << 80) | ((1 << 80) - 1)),
        )
    }

    /// The UUIDv7 an imported object is stored under. The 52 free bits are keyed,
    /// so nobody can prepare a client-made id that an import would run into.
    pub fn imported_uuid(self, kind: Kind, key: &[u8; 32]) -> Uuid {
        let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
        mac.update(&[kind as u8]);
        mac.update(&self.0.to_be_bytes());
        let tag = mac.finalize().into_bytes();
        let tag = u64::from_be_bytes(tag[..8].try_into().expect("eight bytes"));
        let rand_a = u128::from(tag >> 52);
        let rand_b =
            (u128::from(tag & ((1 << 40) - 1)) << LOW_BITS) | u128::from(self.0 & LOW_MASK);
        let ms = u128::from(self.unix_ms());
        Uuid::from_u128((ms << 80) | (0x7 << 76) | (rand_a << 64) | (0b10 << 62) | rand_b)
    }

    pub fn is_imported(self, id: Uuid, kind: Kind, key: &[u8; 32]) -> bool {
        self.imported_uuid(kind, key) == id
    }
}

impl serde::Serialize for Snowflake {
    fn serialize<S: serde::Serializer>(&self, to: S) -> Result<S::Ok, S::Error> {
        to.collect_str(self)
    }
}

/// Takes a string or a bare number: some libraries send ids unquoted.
impl<'de> serde::Deserialize<'de> for Snowflake {
    fn deserialize<D: serde::Deserializer<'de>>(from: D) -> Result<Self, D::Error> {
        struct Digits;
        impl serde::de::Visitor<'_> for Digits {
            type Value = Snowflake;
            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("a snowflake")
            }
            fn visit_u64<E: serde::de::Error>(self, id: u64) -> Result<Snowflake, E> {
                Ok(Snowflake(id))
            }
            fn visit_str<E: serde::de::Error>(self, text: &str) -> Result<Snowflake, E> {
                Snowflake::parse(text).ok_or_else(|| E::custom("not a snowflake"))
            }
        }
        from.deserialize_any(Digits)
    }
}

impl std::fmt::Display for Snowflake {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.0)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const KEY: [u8; 32] = [7; 32];
    /// From Discord's own documentation: 2016-04-30 11:18:25.796 UTC.
    const DOCS: Snowflake = Snowflake(175_928_847_299_117_063);

    #[test]
    fn a_moment_before_2015_has_a_number_too() {
        let old = Snowflake(Snowflake::first_at(1_376_500_000_123).0 | 77);
        assert_eq!(old.unix_ms(), 1_376_500_000_123);
        assert!(old < Snowflake(0) && Snowflake::first_at(0) < old);
        let id = old.imported_uuid(Kind::Message, &KEY);
        assert_eq!(
            Snowflake::from_uuid(id),
            None,
            "no bot is told such a number"
        );
        assert_eq!(Snowflake::imported_from(id, Kind::Message, &KEY), Some(old));
        assert_eq!(Snowflake::imported_from(id, Kind::User, &KEY), None);
        assert_eq!(Snowflake::first_at(EPOCH_MS as i64), Snowflake(0));
        assert_eq!(Snowflake::parse(&old.to_string()), Some(old));
    }

    #[test]
    fn an_imported_id_gives_its_discord_id_back() {
        for id in [DOCS.0, 1, 81_384_788_765_712_384, i64::MAX as u64] {
            let id = Snowflake(id);
            let uuid = id.imported_uuid(Kind::Message, &KEY);
            assert_eq!(Snowflake::from_uuid(uuid), Some(id));
            assert_eq!(uuid.get_version_num(), 7);
            assert_eq!(uuid.get_variant(), uuid::Variant::RFC4122);
            assert!(id.is_imported(uuid, Kind::Message, &KEY));
        }
    }

    #[test]
    fn the_time_is_discords() {
        assert_eq!(DOCS.unix_ms(), 1_462_015_105_796);
    }

    #[test]
    fn kinds_and_keys_never_share_a_uuid() {
        let id = DOCS.imported_uuid(Kind::Message, &KEY);
        assert_ne!(id, DOCS.imported_uuid(Kind::Channel, &KEY));
        assert_ne!(id, DOCS.imported_uuid(Kind::Message, &[8; 32]));
    }

    #[test]
    fn a_native_id_is_found_again_through_its_range() {
        for _ in 0..1000 {
            let uuid = Uuid::now_v7();
            let id = Snowflake::from_uuid(uuid).unwrap();
            let (low, high) = id.uuid_range();
            assert!(low <= uuid && uuid <= high);
        }
    }

    #[test]
    fn order_follows_time() {
        let at = |ms: u64| Snowflake::from_uuid(Uuid::from_u128(u128::from(ms) << 80)).unwrap();
        assert!(at(EPOCH_MS + 1) < at(EPOCH_MS + 2));
    }

    #[test]
    fn an_id_outside_discords_time_is_refused() {
        assert_eq!(Snowflake::from_uuid(Uuid::from_u128(0)), None);
        assert_eq!(Snowflake::from_uuid(Uuid::max()), None);
    }

    #[test]
    fn json_writes_a_string_and_reads_a_string_or_a_number() {
        assert_eq!(serde_json::to_string(&Snowflake(5)).unwrap(), "\"5\"");
        assert_eq!(
            serde_json::from_str::<Snowflake>("\"5\"").unwrap(),
            Snowflake(5)
        );
        assert_eq!(
            serde_json::from_str::<Snowflake>("5").unwrap(),
            Snowflake(5)
        );
        assert!(serde_json::from_str::<Snowflake>("\"x\"").is_err());
        assert!(serde_json::from_str::<Snowflake>("-5").is_err());
    }

    #[test]
    fn only_plain_digits_parse() {
        assert_eq!(Snowflake::parse("175928847299117063"), Some(DOCS));
        for bad in ["", "+5", "-1", "12a", "99999999999999999999999"] {
            assert_eq!(Snowflake::parse(bad), None);
        }
    }
}
