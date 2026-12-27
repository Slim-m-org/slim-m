// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the settings say about the voice server.

use super::Config;

/// The shortest LiveKit API secret accepted.
pub const MIN_LIVEKIT_SECRET_CHARS: usize = 32;

impl Config {
    /// The LiveKit URL, key and secret, but only when all three carry a value.
    ///
    /// Blank is absent rather than configured. `envy` reads
    /// `SLIMM_LIVEKIT_URL=` as `Some("")` rather than `None` - the same
    /// behaviour `an_empty_origin_list_is_read_as_an_empty_string_not_dropped`
    /// pins for CORS - so a compose file that helpfully defaults the trio to
    /// empty strings would otherwise light up the enabled path and kill the
    /// process on a URL with no scheme. A text-only deployment must not be
    /// able to break itself by leaving voice alone, so the trimming lives
    /// here rather than at the call site. A secret under `MIN_LIVEKIT_SECRET_CHARS` only warns, see
    /// [`crate::sidecar_url::livekit_warnings`], so an upgrade never stops a working server.
    pub fn livekit_settings(&self) -> anyhow::Result<Option<(String, String, String)>> {
        let present = |value: &Option<String>| {
            value
                .as_deref()
                .map(str::trim)
                .filter(|value| !value.is_empty())
                .map(str::to_owned)
        };
        let (Some(url), Some(key), Some(secret)) = (
            present(&self.livekit_url),
            present(&self.livekit_api_key),
            present(&self.livekit_api_secret),
        ) else {
            return Ok(None);
        };
        Ok(Some((url, key, secret)))
    }

    /// The room service address override, blank read as absent like the trio.
    pub fn livekit_service_url(&self) -> Option<String> {
        self.livekit_service_url
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_owned)
    }
}
