// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever hosts this Space, as the caller of a `/hosted/...` route. Not for any client.
//!
//! On the line the host's calls use a key of their own, sent as `Slimm-Host`. A server without
//! it goes by `SLIMM_MOVE_GATE_KEY` as a bearer token, and the host sends both.

use axum::extract::FromRequestParts;
use axum::http::header::AUTHORIZATION;
use axum::http::request::Parts;
use sha2::{Digest, Sha256};

use super::AppState;
use super::error::ApiError;
use super::extract::{LIVEKIT_WEBHOOK, RateLimited};
use crate::host_line::HostLine;

const HEADER: &str = "slimm-host";
const NOBODY: ApiError = ApiError::NotFound("nobody hosts this server");

/// The host itself. Charged by address first, like another caller without a session.
pub(super) struct Host;

/// [`Host`], for what exists on the line only.
pub(super) struct HostOnLine;

impl FromRequestParts<AppState> for Host {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, ApiError> {
        if parts.extensions.get::<HostLine>().is_some() {
            HostOnLine::from_request_parts(parts, state).await?;
            return Ok(Self);
        }
        RateLimited::<LIVEKIT_WEBHOOK>::from_request_parts(parts, state).await?;
        let key = state.discord_imports.gate_key().ok_or(NOBODY)?;
        let shown = parts.headers.get(AUTHORIZATION);
        let shown = shown.and_then(|it| it.to_str().ok()?.strip_prefix("Bearer "));
        // Digests, so that the time it takes says nothing about how much of a guess was right.
        match shown.is_some_and(|it| Sha256::digest(it) == Sha256::digest(key)) {
            true => Ok(Self),
            false => Err(ApiError::Unauthorized),
        }
    }
}

impl FromRequestParts<AppState> for HostOnLine {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &AppState) -> Result<Self, ApiError> {
        RateLimited::<LIVEKIT_WEBHOOK>::from_request_parts(parts, state).await?;
        let line = parts.extensions.get::<HostLine>().ok_or(NOBODY)?;
        let shown = parts.headers.get(HEADER);
        match line.is_the_host(shown.and_then(|it| it.to_str().ok())) {
            true => Ok(Self),
            false => Err(ApiError::Unauthorized),
        }
    }
}
