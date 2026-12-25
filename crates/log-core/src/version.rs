// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use serde::{Deserialize, Deserializer, Serialize, de::Error};

/// The version of one kind of message. `NEWEST` is the highest this program can read.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(transparent)]
pub struct Version<const NEWEST: u16>(u16);

impl<const NEWEST: u16> Version<NEWEST> {
    /// The version the message was written in.
    pub fn number(self) -> u16 {
        self.0
    }
}

impl<const NEWEST: u16> Default for Version<NEWEST> {
    fn default() -> Self {
        Self(NEWEST)
    }
}

impl<'de, const NEWEST: u16> Deserialize<'de> for Version<NEWEST> {
    fn deserialize<D: Deserializer<'de>>(from: D) -> Result<Self, D::Error> {
        let number = u16::deserialize(from)?;
        if (1..=NEWEST).contains(&number) {
            return Ok(Self(number));
        }
        Err(D::Error::custom(format_args!(
            "version {number} of this message, and this program reads 1 to {NEWEST}"
        )))
    }
}
