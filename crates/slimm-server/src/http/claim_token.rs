// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `SLIMM_CLAIM_TOKEN`: what the first registration must bring, so a fresh server is not owned by whoever finds it.

use axum::http::StatusCode;
use sha2::{Digest, Sha256};

use super::error::ApiError;

/// Layered on the router when the variable is set. Holds only the digest, so it cannot be printed back.
#[derive(Clone, Copy)]
pub struct ClaimToken([u8; 32]);

impl ClaimToken {
    pub fn new(token: &str) -> Self {
        Self(Sha256::digest(token.trim().as_bytes()).into())
    }

    /// Compares digests without stopping at the first difference.
    fn admits(&self, offered: Option<&str>) -> bool {
        let offered = Self::new(offered.unwrap_or_default());
        let difference = self
            .0
            .iter()
            .zip(offered.0)
            .fold(0u8, |seen, (ours, theirs)| seen | (ours ^ theirs));
        std::hint::black_box(difference) == 0
    }

    /// Refuses a claim that does not bring the token. Call only while the server has no owner.
    pub(super) fn require(&self, offered: Option<&str>) -> Result<(), ApiError> {
        if self.admits(offered) {
            return Ok(());
        }
        Err(ApiError::Coded {
            status: StatusCode::FORBIDDEN,
            message: "this Space is not set up yet; its owner opens it with their own link",
            code: "claim_token_required",
        })
    }
}
