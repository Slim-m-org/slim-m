// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Names that end up in paths, so what is not plain is refused before anybody can use it.

use std::collections::BTreeMap;
use std::fmt;

use serde::{Deserialize, Serialize};

#[derive(Debug, PartialEq, Eq)]
pub struct BadName(&'static str);

impl BadName {
    /// For names that another crate checks by its own rule.
    pub const fn of(what: &'static str) -> Self {
        Self(what)
    }
}

impl fmt::Display for BadName {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(to, "not a valid {}", self.0)
    }
}

impl std::error::Error for BadName {}

macro_rules! name {
    ($(#[$doc:meta])* $type:ident, $what:literal, $valid:expr) => {
        $(#[$doc])*
        #[derive(Debug, Clone, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
        #[serde(try_from = "String", into = "String")]
        pub struct $type(String);

        impl $type {
            pub fn new(name: impl Into<String>) -> Result<Self, BadName> {
                let name = name.into();
                let valid: fn(&str) -> bool = $valid;
                if valid(&name) { Ok(Self(name)) } else { Err(BadName($what)) }
            }

            pub fn as_str(&self) -> &str {
                &self.0
            }
        }

        impl TryFrom<String> for $type {
            type Error = BadName;
            fn try_from(name: String) -> Result<Self, BadName> {
                Self::new(name)
            }
        }

        impl From<$type> for String {
            fn from(name: $type) -> Self {
                name.0
            }
        }

        impl fmt::Display for $type {
            fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
                to.write_str(&self.0)
            }
        }
    };
}

fn is_label(name: &str) -> bool {
    let plain = |byte: u8| byte.is_ascii_lowercase() || byte.is_ascii_digit();
    (1..=63).contains(&name.len())
        && name.bytes().all(|byte| plain(byte) || byte == b'-')
        && name.bytes().next().is_some_and(plain)
}

fn is_release(name: &str) -> bool {
    (1..=63).contains(&name.len())
        && name
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || b".+-".contains(&byte))
        && name.starts_with(|first: char| first.is_ascii_alphanumeric())
}

fn is_db_file(name: &str) -> bool {
    let module = name
        .strip_prefix("modules/")
        .and_then(|rest| rest.strip_suffix(".db"));
    name == "slimm.db" || module.is_some_and(is_module_id)
}

/// The same rule as `valid_file_id` in the server's `module_runtime/data_sqlite.rs`.
fn is_module_id(id: &str) -> bool {
    let plain = |byte: u8| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-';
    (1..=64).contains(&id.len()) && !id.starts_with('-') && id.bytes().all(plain)
}

fn is_hex16(text: &str) -> bool {
    is_hex(text, 16)
}

fn is_sha256(text: &str) -> bool {
    is_hex(text, 64)
}

fn is_hex(text: &str, len: usize) -> bool {
    text.len() == len && text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

fn is_file_id(name: &str) -> bool {
    let plain = |byte: u8| byte.is_ascii_alphanumeric() || b"._-".contains(&byte);
    (1..=128).contains(&name.len())
        && name.bytes().all(plain)
        && name.starts_with(|first: char| first.is_ascii_alphanumeric())
}

name!(
    /// A Space for its whole life, also after it moved or changed its address. Up to 63 of `a-z`,
    /// `0-9` and `-`, not starting with `-`, so a lower-case UUID fits.
    SpaceId, "Space id", is_label
);
name!(
    /// A machine, in the same alphabet as a Space's id.
    HostId, "host id", is_label
);
name!(
    /// A release of the server, which is also the name of its folder under `/opt/slimm`.
    ServerVersion, "server version", is_release
);

name!(
    /// A database of a Space as its path below the Space's folder: `slimm.db` or `modules/<id>.db`.
    /// Nothing else can be named.
    DbFile, "database file", is_db_file
);
name!(
    /// 16 lower-case hex digits, for the salts and checksums of a log.
    Hex16, "row of 16 hex digits", is_hex16
);
name!(
    /// A file somebody uploaded, by its name in the store.
    FileId, "file id", is_file_id
);

name!(
    /// The SHA-256 of a file, as 64 lower-case hex digits.
    Sha256, "SHA-256", is_sha256
);

impl DbFile {
    /// The one that no Space is without.
    pub fn is_main(&self) -> bool {
        self.as_str() == "slimm.db"
    }
}

/// A new run of the same Space never has a lower number, on whichever host it is.
pub type Run = u64;

/// Where a record stands. Compared from left to right, and never given to two different contents.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
pub struct Position {
    pub epoch: Epoch,
    pub run: Run,
    pub k: u64,
}

/// Grows with every change of a Space's home. Only control makes new ones.
#[derive(
    Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Default, Serialize, Deserialize,
)]
#[serde(transparent)]
pub struct Epoch(pub u64);

impl fmt::Display for Epoch {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.fmt(to)
    }
}

impl Position {
    /// Orders runs over all homes: two homes can use the same run number in different epochs.
    pub fn in_run(self) -> (Epoch, Run) {
        (self.epoch, self.run)
    }

    pub fn next(self) -> Option<Self> {
        let k = self.k.checked_add(1)?;
        Some(Self { k, ..self })
    }
}

impl fmt::Display for Position {
    fn fmt(&self, to: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(to, "{}-{}-{}", self.epoch, self.run, self.k)
    }
}

/// What `collect` makes of pairs, one `insert` at a time: `collect` sorts a copy of them first, with
/// a sort that is compiled for every kind of value, 6 KB each.
pub fn by_file<V>(pairs: impl IntoIterator<Item = (DbFile, V)>) -> BTreeMap<DbFile, V> {
    let mut map = BTreeMap::new();
    for (file, value) in pairs {
        map.insert(file, value);
    }
    map
}
