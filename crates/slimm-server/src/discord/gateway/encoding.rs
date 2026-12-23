// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How a connection writes its frames: as JSON, or as the terms of Erlang.

use axum::body::Bytes;
use axum::extract::ws::Utf8Bytes;
use slimm_discord::etf;
use slimm_discord::gateway::Frame;

use super::MAX_INCOMING_BYTES;

#[derive(Clone, Copy)]
pub(super) enum Encoding {
    Json,
    Etf,
}

/// A frame as it is before it is packed.
pub(super) enum Written<'a> {
    Text(&'a str),
    Term(Vec<u8>),
}

impl Written<'_> {
    pub(super) fn bytes(&self) -> &[u8] {
        match self {
            Self::Text(text) => text.as_bytes(),
            Self::Term(term) => term,
        }
    }
}

/// A frame of the bot, in the kind of message it came in.
pub(super) enum Said {
    Text(Utf8Bytes),
    Binary(Bytes),
}

impl Encoding {
    /// `None` for a kind Discord does not have.
    pub(super) fn named(name: Option<&str>) -> Option<Self> {
        match name {
            None | Some("json") => Some(Self::Json),
            Some("etf") => Some(Self::Etf),
            Some(_) => None,
        }
    }

    /// Sessions keep their frames as JSON, so that a bot may come back in the other encoding.
    pub(super) fn write(self, json: &str) -> serde_json::Result<Written<'_>> {
        match self {
            Self::Json => Ok(Written::Text(json)),
            Self::Etf => etf::from_json(json).map(Written::Term),
        }
    }

    /// `None` for what does not decode. Discord takes JSON in either kind of message, and terms
    /// only in a binary one.
    pub(super) fn read(self, said: &Said) -> Option<Frame> {
        match (self, said) {
            (Self::Json, Said::Text(text)) => serde_json::from_str(text).ok(),
            (Self::Json, Said::Binary(bytes)) => serde_json::from_slice(bytes).ok(),
            (Self::Etf, Said::Text(_)) => None,
            (Self::Etf, Said::Binary(bytes)) => {
                serde_json::from_value(etf::to_json(bytes, MAX_INCOMING_BYTES)?).ok()
            }
        }
    }
}
