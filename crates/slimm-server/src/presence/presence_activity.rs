// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a connected user says they are doing right now: listening to a track
//! or playing a game.
//!
//! Ephemeral like the rest of presence (decision 0044): it lives on the
//! user's [`crate::presence::PresenceTracker`] entry, so it disappears with
//! their last socket and is never written to SQLite.

use serde::{Deserialize, Serialize};

/// Longest title or subtitle, in characters. The client truncates to the same
/// number, so a well-behaved sender never sees the refusal.
pub const MAX_TEXT_CHARS: usize = 128;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
/// Serialised lowercase, matching the OpenAPI enum.
#[serde(rename_all = "snake_case")]
pub enum ActivityKind {
    Listening,
    Playing,
}

/// Longest `source` label, in characters ("Spotify", "Firefox").
pub const MAX_SOURCE_CHARS: usize = 32;

const ART_PREFIX: &str = "https://i.scdn.co/image/";
const ART_ID_LEN: usize = 40;

/// The `source` only the server's Steam poller may set (decision 0115).
pub const SOURCE_STEAM: &str = "steam";

/// Steam's image CDNs all live under this registrable domain.
const STEAM_CDN_SUFFIX: &str = ".steamstatic.com";

/// True only for a Spotify cover URL of exactly the shape the CDN serves:
/// no other host, port, userinfo, query or fragment can ride in (decision
/// 0056), because every viewer's client will fetch it.
pub fn is_spotify_art_url(url: &str) -> bool {
    url.strip_prefix(ART_PREFIX).is_some_and(|id| {
        id.len() == ART_ID_LEN && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    })
}

/// True only for an https image path on a Steam CDN host: no port, userinfo,
/// query or fragment, and a path of plain characters (decision 0115).
pub fn is_steam_art_url(url: &str) -> bool {
    if !url.starts_with("https://") || url.contains(['?', '#', '@', '\\', '%']) {
        return false;
    }
    let Ok(parsed) = url::Url::parse(url) else {
        return false;
    };
    let Some(host) = parsed.host_str() else {
        return false;
    };
    let host_ok = host.len() > STEAM_CDN_SUFFIX.len()
        && host.ends_with(STEAM_CDN_SUFFIX)
        && host
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'.' || b == b'-');
    let path = parsed.path();
    let path_ok = path.len() > 1
        && path.len() <= 200
        && !path.contains("..")
        && path
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'/' | b'_' | b'.' | b'-'));
    host_ok
        && path_ok
        && parsed.port().is_none()
        && parsed.username().is_empty()
        && url == format!("https://{host}{path}")
}

/// Whether viewers' clients may fetch `url` as activity art.
pub fn is_allowed_art_url(url: &str) -> bool {
    is_spotify_art_url(url) || is_steam_art_url(url)
}

/// One activity as it goes over the wire.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
/// Unknown fields are ignored, so a newer client's extra fields still land; the
/// only image is `art_url`, checked by [`is_allowed_art_url`].
pub struct Activity {
    #[serde(rename = "type")]
    pub kind: ActivityKind,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subtitle: Option<String>,
    /// Epoch milliseconds the activity began, when the source knows.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub started_at: Option<i64>,
    /// Which player reported it, so a browser tab is not read as Spotify.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source: Option<String>,
    /// Cover art on Spotify's CDN, the one host viewers are allowed to fetch.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub art_url: Option<String>,
    /// Track length, for a progress bar. Viewers extrapolate from `position_ms`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<i64>,
    /// Where in the track playback was at `position_at`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub position_ms: Option<i64>,
    /// Epoch milliseconds `position_ms` was sampled.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub position_at: Option<i64>,
    /// The Steam app being played, set only by the server's Steam poller so a
    /// viewer's Play button can open `steam://run/<id>`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub steam_app_id: Option<u32>,
}

/// One slot per kind, so a game and a track show together.
#[derive(Debug, Default)]
pub struct ActivitySlots {
    playing: Option<Activity>,
    listening: Option<Activity>,
}

impl ActivitySlots {
    fn slot(&mut self, kind: ActivityKind) -> &mut Option<Activity> {
        match kind {
            ActivityKind::Playing => &mut self.playing,
            ActivityKind::Listening => &mut self.listening,
        }
    }

    /// Playing first, then listening.
    pub fn to_vec(&self) -> Vec<Activity> {
        [&self.playing, &self.listening]
            .into_iter()
            .flatten()
            .cloned()
            .collect()
    }

    /// Fills the slot of `activity`'s kind; true when it changed.
    pub fn set(&mut self, activity: Activity) -> bool {
        let slot = self.slot(activity.kind);
        let changed = slot.as_ref() != Some(&activity);
        *slot = Some(activity);
        changed
    }

    /// Empties the `kind` slot; true when it held something.
    pub fn clear(&mut self, kind: ActivityKind) -> bool {
        self.slot(kind).take().is_some()
    }

    /// [`Self::set`] unless the slot holds a Steam activity, which only the
    /// poller ends.
    pub fn set_from_client(&mut self, activity: Activity) -> bool {
        if self
            .slot(activity.kind)
            .as_ref()
            .is_some_and(Activity::is_steam)
        {
            return false;
        }
        self.set(activity)
    }

    /// Clears `kind`, or both slots when `None`, sparing a Steam activity.
    pub fn clear_from_client(&mut self, kind: Option<ActivityKind>) -> bool {
        let kinds = match kind {
            Some(kind) => vec![kind],
            None => vec![ActivityKind::Playing, ActivityKind::Listening],
        };
        let mut changed = false;
        for kind in kinds {
            if !self.slot(kind).as_ref().is_some_and(Activity::is_steam) {
                changed |= self.clear(kind);
            }
        }
        changed
    }
}

/// The wire shape: `activities` (playing first) plus `activity`, its first
/// entry, which clients that predate two slots still read.
#[derive(Debug, Default, Serialize)]
pub struct WireActivities {
    #[serde(skip_serializing_if = "Option::is_none")]
    activity: Option<Activity>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    activities: Vec<Activity>,
}

impl From<Vec<Activity>> for WireActivities {
    fn from(activities: Vec<Activity>) -> Self {
        Self {
            activity: activities.first().cloned(),
            activities,
        }
    }
}

/// Longest track the progress fields accept, in milliseconds (24 hours).
pub const MAX_DURATION_MS: i64 = 86_400_000;

impl Activity {
    /// What a client may set: [`Self::validate`], plus nothing that claims to
    /// be Steam, and only Spotify art. The server builds Steam activities
    /// itself and never runs them through here.
    pub fn validate_from_client(&self) -> Result<(), &'static str> {
        let steam_source = self
            .source
            .as_deref()
            .is_some_and(|s| s.trim().eq_ignore_ascii_case(SOURCE_STEAM));
        if steam_source || self.steam_app_id.is_some() {
            return Err("the steam activity source is set by the server only");
        }
        if self
            .art_url
            .as_deref()
            .is_some_and(|u| !is_spotify_art_url(u))
        {
            return Err("activity art must be a Spotify cover");
        }
        self.validate()
    }

    /// Whether the Steam poller owns this activity.
    pub fn is_steam(&self) -> bool {
        self.source.as_deref() == Some(SOURCE_STEAM)
    }

    /// Refuses an empty, over-long or hidden-character text rather than
    /// trimming it, so what viewers read is exactly what the sender sent.
    pub fn validate(&self) -> Result<(), &'static str> {
        if self.title.trim().is_empty() {
            return Err("activity title must not be empty");
        }
        let subtitle = self.subtitle.as_deref().unwrap_or("");
        for text in [self.title.as_str(), subtitle] {
            if text.chars().count() > MAX_TEXT_CHARS {
                return Err("activity text is too long");
            }
            if text.chars().any(crate::hidden_chars::is_hidden_char) {
                return Err("activity text must not contain control characters");
            }
        }
        self.validate_source()?;
        self.validate_progress()?;
        match self.art_url.as_deref() {
            Some(url) if !is_allowed_art_url(url) => {
                Err("activity art must be a Spotify or Steam image")
            }
            _ => Ok(()),
        }
    }

    fn validate_progress(&self) -> Result<(), &'static str> {
        match (self.duration_ms, self.position_ms, self.position_at) {
            (None, None, None) => Ok(()),
            (Some(duration), Some(position), Some(at)) => {
                if !(1..=MAX_DURATION_MS).contains(&duration) {
                    return Err("activity duration is out of range");
                }
                if !(0..=duration).contains(&position) || at < 0 {
                    return Err("activity position is out of range");
                }
                Ok(())
            }
            _ => Err("activity progress needs duration, position and position time together"),
        }
    }

    fn validate_source(&self) -> Result<(), &'static str> {
        let Some(source) = self.source.as_deref() else {
            return Ok(());
        };
        if source.trim().is_empty() {
            return Err("activity source must not be empty");
        }
        if source.chars().count() > MAX_SOURCE_CHARS {
            return Err("activity source is too long");
        }
        if source.chars().any(crate::hidden_chars::is_hidden_char) {
            return Err("activity source must not contain control characters");
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(title: &str) -> Activity {
        Activity {
            kind: ActivityKind::Listening,
            title: title.to_owned(),
            subtitle: None,
            started_at: None,
            source: None,
            art_url: None,
            duration_ms: None,
            position_ms: None,
            position_at: None,
            steam_app_id: None,
        }
    }

    #[test]
    fn progress_is_all_or_nothing_and_bounded() {
        let with = |d, p, a| Activity {
            duration_ms: d,
            position_ms: p,
            position_at: a,
            ..sample("t")
        };
        assert!(with(Some(200_000), Some(5_000), Some(1)).validate().is_ok());
        assert!(
            with(Some(200_000), Some(200_000), Some(1))
                .validate()
                .is_ok()
        );
        assert!(
            with(Some(200_000), Some(200_001), Some(1))
                .validate()
                .is_err()
        );
        assert!(with(Some(200_000), Some(-1), Some(1)).validate().is_err());
        assert!(with(Some(0), Some(0), Some(1)).validate().is_err());
        assert!(
            with(Some(MAX_DURATION_MS + 1), Some(0), Some(1))
                .validate()
                .is_err()
        );
        assert!(with(Some(200_000), None, Some(1)).validate().is_err());
        assert!(with(None, Some(1), None).validate().is_err());
    }

    #[test]
    fn source_is_capped_and_refuses_hidden_text() {
        let with = |source: &str| Activity {
            source: Some(source.to_owned()),
            ..sample("t")
        };
        assert!(with("Spotify").validate().is_ok());
        assert!(with(&"s".repeat(MAX_SOURCE_CHARS)).validate().is_ok());
        assert!(with(&"s".repeat(MAX_SOURCE_CHARS + 1)).validate().is_err());
        assert!(with(" ").validate().is_err());
        assert!(with("a\u{202e}b").validate().is_err());
    }

    #[test]
    fn art_must_be_exactly_a_spotify_cover() {
        let id = "ab67616d0000b273bc2dd68b840b1d4b7c9e5ad9";
        assert!(is_allowed_art_url(&format!("https://i.scdn.co/image/{id}")));
        for url in [
            format!("http://i.scdn.co/image/{id}"),
            format!("https://i.scdn.co/image/{id}/"),
            format!("https://i.scdn.co/image/{id}?a=b"),
            format!("https://i.scdn.co/image/{id}#f"),
            format!("https://u@i.scdn.co/image/{id}"),
            format!("https://i.scdn.co:444/image/{id}"),
            format!("https://i.scdn.co.evil.example/image/{id}"),
            format!("https://i.scdn.co/image/{}", id.to_uppercase()),
            format!("https://i.scdn.co/other/{id}"),
            format!("https://i.scdn.co/image/{}", &id[1..]),
            format!("https://I.scdn.co/image/{id}"),
        ] {
            assert!(!is_allowed_art_url(&url), "{url}");
        }
    }

    #[test]
    fn steam_art_is_an_https_path_on_a_steam_cdn_host() {
        let ok =
            "https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/730/header.jpg";
        assert!(is_allowed_art_url(ok));
        assert!(is_allowed_art_url(
            "https://cdn.cloudflare.steamstatic.com/steam/apps/730/header.jpg"
        ));
        for url in [
            "http://cdn.cloudflare.steamstatic.com/steam/apps/730/header.jpg",
            "https://steamstatic.com/steam/apps/730/header.jpg",
            "https://evilsteamstatic.com/steam/apps/730/header.jpg",
            "https://cdn.steamstatic.com.evil.example/steam/apps/730/header.jpg",
            "https://u@cdn.steamstatic.com/steam/apps/730/header.jpg",
            "https://cdn.steamstatic.com:444/steam/apps/730/header.jpg",
            "https://cdn.steamstatic.com/steam/apps/730/header.jpg?t=1",
            "https://cdn.steamstatic.com/steam/apps/730/header.jpg#f",
            "https://cdn.steamstatic.com/steam/../x.jpg",
            "https://cdn.steamstatic.com/",
            "https://CDN.steamstatic.com/steam/apps/730/header.jpg",
            "https://cdn.steamstatic.com\\@evil.example/x.jpg",
        ] {
            assert!(!is_allowed_art_url(url), "{url}");
        }
    }

    #[test]
    fn a_client_cannot_claim_steam_or_use_steam_art() {
        let source = |s: &str| Activity {
            source: Some(s.to_owned()),
            ..sample("t")
        };
        assert!(source("Spotify").validate_from_client().is_ok());
        assert!(source("steam").validate_from_client().is_err());
        assert!(source(" Steam ").validate_from_client().is_err());
        let app = Activity {
            steam_app_id: Some(730),
            ..sample("t")
        };
        assert!(app.validate_from_client().is_err());
        let art = Activity {
            art_url: Some("https://cdn.steamstatic.com/steam/apps/730/header.jpg".to_owned()),
            ..sample("t")
        };
        assert!(art.validate().is_ok());
        assert!(art.validate_from_client().is_err());
    }

    #[test]
    fn accepts_the_cap_and_refuses_one_past_it() {
        assert!(sample(&"a".repeat(MAX_TEXT_CHARS)).validate().is_ok());
        assert!(sample(&"a".repeat(MAX_TEXT_CHARS + 1)).validate().is_err());
    }

    #[test]
    fn counts_characters_not_bytes() {
        assert!(sample(&"\u{e9}".repeat(MAX_TEXT_CHARS)).validate().is_ok());
    }

    #[test]
    fn refuses_empty_control_and_direction_text() {
        assert!(sample("  ").validate().is_err());
        assert!(sample("a\nb").validate().is_err());
        assert!(sample("a\u{202e}b").validate().is_err());
        // These three were accepted while this file kept a list of its own.
        for mark in ['\u{061C}', '\u{2060}', '\u{FEFF}'] {
            assert!(sample(&format!("a{mark}b")).validate().is_err(), "{mark:?}");
        }
    }
}
