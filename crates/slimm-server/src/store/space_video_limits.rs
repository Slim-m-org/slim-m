// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The space's limits on outgoing video: a codec preference and a bitrate cap.
//! Clients apply both to what they publish; the server does not inspect tracks.

use anyhow::Context;

use super::{Store, now_ms};

/// The largest bitrate cap an admin may set, in kbps.
pub const MAX_VIDEO_BITRATE_KBPS: i64 = 50_000;

/// The smallest nonzero cap, below which video is unwatchable. Zero means no cap.
pub const MIN_VIDEO_BITRATE_KBPS: i64 = 100;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum VideoCodecPreference {
    #[default]
    Auto,
    Software,
    H264,
}

impl VideoCodecPreference {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Software => "software",
            Self::H264 => "h264",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        match value {
            "auto" => Some(Self::Auto),
            "software" => Some(Self::Software),
            "h264" => Some(Self::H264),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct VideoLimits {
    pub codec: VideoCodecPreference,
    pub max_bitrate_kbps: i64,
}

/// Whether `kbps` is 0 (no cap) or inside the settable range.
pub fn bitrate_in_range(kbps: i64) -> bool {
    kbps == 0 || (MIN_VIDEO_BITRATE_KBPS..=MAX_VIDEO_BITRATE_KBPS).contains(&kbps)
}

impl Store {
    pub async fn video_limits(&self) -> anyhow::Result<VideoLimits> {
        let row = sqlx::query!(
            r#"SELECT video_codec_preference AS "codec!: String",
                      video_max_bitrate_kbps AS "kbps!: i64"
               FROM space_settings WHERE id = 1"#
        )
        .fetch_optional(&self.pool)
        .await
        .context("read video limits")?;
        Ok(row.map_or_else(VideoLimits::default, |r| VideoLimits {
            codec: VideoCodecPreference::parse(&r.codec).unwrap_or_default(),
            max_bitrate_kbps: r.kbps,
        }))
    }

    /// The caller range-checks the bitrate with [`bitrate_in_range`].
    pub async fn set_video_limits(&self, limits: VideoLimits) -> anyhow::Result<()> {
        let now = now_ms();
        let codec = limits.codec.as_str();
        sqlx::query!(
            "UPDATE space_settings SET video_codec_preference = ?, video_max_bitrate_kbps = ?, updated_at = ? WHERE id = 1",
            codec,
            limits.max_bitrate_kbps,
            now
        )
        .execute(&self.writer)
        .await
        .context("set video limits")?;
        Ok(())
    }
}
