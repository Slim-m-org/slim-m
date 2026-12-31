// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The optional services beside the server that it dials: the call-audio listener (decision 0105)
//! and the bridge for Discord voice bots (docs/discord-compat/voice.md), which sit in calls, and
//! the transcoder that makes videos smaller (decision 0180).

use super::Config;

/// The shortest secret accepted for any of them.
pub const MIN_SIDECAR_SECRET_CHARS: usize = 32;

/// Where the call-audio listener is and how to authenticate to it.
#[derive(Clone, PartialEq, Eq)]
pub struct ListenerSettings {
    pub url: String,
    pub secret: String,
    /// The LiveKit address the listener dials; `None` only when voice is not configured either.
    pub livekit_url: Option<String>,
}

/// Where the bridge for Discord voice bots is and how to authenticate to it.
#[derive(Clone, PartialEq, Eq)]
pub struct BridgeSettings {
    pub url: String,
    pub secret: String,
    /// The LiveKit address the bridge dials; `None` only when voice is not configured either.
    pub livekit_url: Option<String>,
}

impl BridgeSettings {
    /// One of the bridge's own addresses, keeping a path a proxy in front of it needs.
    pub fn at(&self, route: &str) -> String {
        format!("{}{route}", self.url.trim_end_matches('/'))
    }
}

/// The checked address and secret of the service whose settings start with `prefix`, or `None`
/// when it has no address.
fn checked(
    prefix: &str,
    scheme: &str,
    url: Option<&str>,
    secret: Option<&str>,
) -> anyhow::Result<Option<(String, String)>> {
    let Some(url) = url else {
        return Ok(None);
    };
    let rest = url.strip_prefix(scheme).unwrap_or_default();
    if !(rest.starts_with("://") || rest.starts_with("s://")) {
        anyhow::bail!("{prefix}_URL ({url}) must start with {scheme}:// or {scheme}s://");
    }
    crate::sidecar_url::validate(url, &format!("{prefix}_URL"))?;
    let secret = secret.unwrap_or_default();
    if secret.chars().count() < MIN_SIDECAR_SECRET_CHARS {
        anyhow::bail!(
            "{prefix}_SECRET must be set to at least {MIN_SIDECAR_SECRET_CHARS} characters when {prefix}_URL is set"
        );
    }
    Ok(Some((url.to_owned(), secret.to_owned())))
}

impl Config {
    /// The listener's settings, or `None` when its URL is unset.
    pub fn listener_settings(&self) -> anyhow::Result<Option<ListenerSettings>> {
        let (url, secret) = (
            self.listener_url.as_deref(),
            self.listener_secret.as_deref(),
        );
        let Some((url, secret)) = checked("SLIMM_LISTENER", "ws", url, secret)? else {
            return Ok(None);
        };
        Ok(Some(ListenerSettings {
            url,
            secret,
            livekit_url: self.livekit_url_or(self.listener_livekit_url.as_deref())?,
        }))
    }

    /// The bridge's settings, or `None` when its URL is unset.
    pub fn voice_bridge_settings(&self) -> anyhow::Result<Option<BridgeSettings>> {
        let url = self.voice_bridge_url.as_deref();
        let secret = self.voice_bridge_secret.as_deref();
        let Some((url, secret)) = checked("SLIMM_VOICE_BRIDGE", "ws", url, secret)? else {
            return Ok(None);
        };
        Ok(Some(BridgeSettings {
            url,
            secret,
            livekit_url: self.livekit_url_or(self.voice_bridge_livekit_url.as_deref())?,
        }))
    }

    /// The video transcoder's address and secret, or `None` when its URL is unset.
    pub fn video_transcoder_settings(&self) -> anyhow::Result<Option<(String, String)>> {
        let url = self.video_transcoder_url.as_deref();
        let secret = self.video_transcoder_secret.as_deref();
        checked("SLIMM_VIDEO_TRANSCODER", "http", url, secret)
    }

    /// The address a service was given for LiveKit, or else the one clients use.
    fn livekit_url_or(&self, own: Option<&str>) -> anyhow::Result<Option<String>> {
        match own {
            Some(own) => Ok(Some(own.to_owned())),
            None => Ok(self.livekit_settings()?.map(|(url, _, _)| url)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn config(url: &str, secret: &str) -> Config {
        Config {
            voice_bridge_url: Some(url.to_owned()),
            voice_bridge_secret: Some(secret.to_owned()),
            ..Config::default()
        }
    }

    #[test]
    fn a_bridge_needs_a_websocket_address_and_a_long_secret() {
        let secret = "s".repeat(32);
        assert!(Config::default().voice_bridge_settings().unwrap().is_none());
        let found = config("ws://voice-bridge:9500/", &secret).voice_bridge_settings();
        assert_eq!(
            found.unwrap().unwrap().at("/v1/call"),
            "ws://voice-bridge:9500/v1/call"
        );
        for (url, secret) in [
            ("http://voice-bridge:9500", secret.as_str()),
            ("ws://public.example.com", &secret),
            ("ws://voice-bridge:9500", "short"),
        ] {
            assert!(config(url, secret).voice_bridge_settings().is_err());
        }
    }

    #[test]
    fn the_video_transcoder_needs_a_private_address_and_a_long_secret() {
        let secret = "s".repeat(32);
        let settings = |url: &str, secret: &str| {
            let config = Config {
                video_transcoder_url: Some(url.to_owned()),
                video_transcoder_secret: Some(secret.to_owned()),
                ..Config::default()
            };
            config.video_transcoder_settings()
        };
        assert!(
            Config::default()
                .video_transcoder_settings()
                .unwrap()
                .is_none()
        );
        assert!(settings("http://video-transcoder-api:9600", &secret).is_ok());
        assert!(settings("https://videos.example.com", &secret).is_ok());
        assert!(settings("ws://video-transcoder-api:9600", &secret).is_err());
        assert!(settings("http://videos.example.com", &secret).is_err());
        assert!(settings("http://video-transcoder-api:9600", "short").is_err());
    }
}
