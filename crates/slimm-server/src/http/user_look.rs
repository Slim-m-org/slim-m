// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The ring and the call tile as `/me` and every profile carry them.

use serde::{Deserialize, Serialize};

use super::error::ApiError;
use super::user_status::validate_rgb;
use crate::store::{CallTile, ProfileLook};

/// Always resolved: an account that never chose reads as ring on and `banner`.
#[derive(Serialize)]
pub(super) struct LookDto {
    profile_ring: bool,
    call_tile: &'static str,
    call_tile_rgb: Option<i64>,
}

impl From<ProfileLook> for LookDto {
    fn from(look: ProfileLook) -> Self {
        Self {
            profile_ring: look.ring.unwrap_or(true),
            call_tile: look.call_tile.unwrap_or_default().as_str(),
            call_tile_rgb: look.call_tile_rgb,
        }
    }
}

/// Every field is optional, absence leaving it as it is, like the rest of `PATCH /me`.
#[derive(Deserialize)]
pub(super) struct LookRequest {
    profile_ring: Option<bool>,
    call_tile: Option<String>,
    call_tile_rgb: Option<i64>,
}

impl LookRequest {
    pub(super) fn validated(&self) -> Result<ProfileLook, ApiError> {
        let call_tile = match self.call_tile.as_deref() {
            None => None,
            Some(word) => Some(CallTile::parse(word).ok_or(ApiError::BadRequest(
                "call_tile must be banner, picture, color or plain",
            ))?),
        };
        let call_tile_rgb = self
            .call_tile_rgb
            .map(|rgb| validate_rgb(rgb, "call_tile_rgb is out of range"))
            .transpose()?;
        Ok(ProfileLook {
            ring: self.profile_ring,
            call_tile,
            call_tile_rgb,
        })
    }
}
