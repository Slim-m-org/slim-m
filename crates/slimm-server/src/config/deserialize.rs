// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How an environment variable that needs more than serde's own reading is read.

use serde::Deserialize;

/// Reads an optional number, treating an empty string as absent.
///
/// `envy` hands every variable through as a string, and a compose file that
/// writes `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES: ${VAR:-}` produces `""` rather
/// than an unset variable. Without this that empty value reaches `u64`'s own
/// parser and the process exits with "cannot parse integer from empty
/// string", which is how the shipped self-host example came to be unable to
/// start at all. Blank means "no ceiling", which is what leaving the line
/// alone is plainly meant to say.
pub(super) fn empty_as_none<'de, D, T>(deserializer: D) -> Result<Option<T>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: std::str::FromStr<Err: std::fmt::Display>,
{
    let raw = Option::<String>::deserialize(deserializer)?;
    match raw.as_deref().map(str::trim) {
        None | Some("") => Ok(None),
        Some(value) => value.parse().map(Some).map_err(serde::de::Error::custom),
    }
}

/// Reads an optional string, treating blank as absent, for the same compose
/// `${VAR:-}` reason as [`empty_as_none`]: a blank sidecar URL must mean "off",
/// not a startup error about a URL with no scheme.
pub(super) fn blank_as_none<'de, D>(deserializer: D) -> Result<Option<String>, D::Error>
where
    D: serde::Deserializer<'de>,
{
    let raw = Option::<String>::deserialize(deserializer)?;
    Ok(raw
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty()))
}

pub(super) fn slack_max_bytes() -> u64 {
    8 * 1024 * 1024 * 1024
}

/// Reads the limit of a Slack export; blank is the default, as [`empty_as_none`] explains.
pub(super) fn slack_max_bytes_or_blank<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<u64, D::Error> {
    Ok(empty_as_none(deserializer)?.unwrap_or_else(slack_max_bytes))
}

pub(super) fn on() -> bool {
    true
}

/// Reads a switch that is off unless told otherwise, refusing any other word.
pub(super) fn off_unless<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<bool, D::Error> {
    let said = blank_as_none(deserializer)?.map(|said| said.to_ascii_lowercase());
    match said.as_deref() {
        None | Some("off" | "false" | "0") => Ok(false),
        Some("on" | "true" | "1") => Ok(true),
        Some(_) => Err(serde::de::Error::custom("expected on or off")),
    }
}

/// Reads a switch that is on unless told otherwise. Any other word stops the start, so that a typo
/// never leaves open what was meant to be closed.
pub(super) fn switch<'de, D: serde::Deserializer<'de>>(deserializer: D) -> Result<bool, D::Error> {
    let said = blank_as_none(deserializer)?.map(|said| said.to_ascii_lowercase());
    match said.as_deref() {
        None | Some("on" | "true" | "1") => Ok(true),
        Some("off" | "false" | "0") => Ok(false),
        Some(_) => Err(serde::de::Error::custom("expected on or off")),
    }
}

/// How far end-to-end encrypted calls are switched on (`SLIMM_ENCRYPTED_CALLS`, decision 0171).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum EncryptedCalls {
    /// No call is encrypted, and the server answers as if it had never heard of it.
    #[default]
    Off,
    /// Direct and group calls are.
    Direct,
    /// Voice channels can be as well, and new ones begin so.
    All,
}

impl EncryptedCalls {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Off => "off",
            Self::Direct => "direct",
            Self::All => "all",
        }
    }
}

pub(super) fn encrypted_calls<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<EncryptedCalls, D::Error> {
    let said = blank_as_none(deserializer)?.map(|said| said.to_ascii_lowercase());
    match said.as_deref() {
        None | Some("off") => Ok(EncryptedCalls::Off),
        Some("direct") => Ok(EncryptedCalls::Direct),
        Some("all") => Ok(EncryptedCalls::All),
        Some(_) => Err(serde::de::Error::custom("expected off, direct or all")),
    }
}

/// Whether an update copies the database first (`SLIMM_PRE_UPDATE_COPY`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum PreUpdateCopy {
    /// Copy it, and update without one when that fails.
    #[default]
    On,
    /// Copy it, and stop the start when that fails.
    Required,
    Off,
}

pub(super) fn pre_update_copy<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> Result<PreUpdateCopy, D::Error> {
    let said = blank_as_none(deserializer)?.map(|said| said.to_ascii_lowercase());
    match said.as_deref() {
        None | Some("on") => Ok(PreUpdateCopy::On),
        Some("required") => Ok(PreUpdateCopy::Required),
        Some("off") => Ok(PreUpdateCopy::Off),
        Some(_) => Err(serde::de::Error::custom("expected on, required or off")),
    }
}
