// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the operator sets.

use std::net::SocketAddr;
use std::path::PathBuf;

use anyhow::{Context, bail};

/// The same rule as the server's, which refuses a shorter one too.
const MIN_SECRET_CHARS: usize = 32;
pub const PORT: u16 = 9600;

#[derive(Clone)]
pub struct Config {
    pub secret: String,
    pub addr: SocketAddr,
    /// Where the one video lies while it is worked on.
    pub work: PathBuf,
    /// The graphics device to try; absent or unusable means the processor does the work.
    pub device: PathBuf,
    /// The folder with `ffmpeg` and `ffprobe`.
    pub programs: PathBuf,
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        Self::read(|name| std::env::var(name).ok().filter(|value| !value.is_empty()))
    }

    fn read(var: impl Fn(&str) -> Option<String>) -> anyhow::Result<Self> {
        let secret = var("VIDEO_TRANSCODER_SECRET").unwrap_or_default();
        if secret.chars().count() < MIN_SECRET_CHARS {
            bail!("VIDEO_TRANSCODER_SECRET must have at least {MIN_SECRET_CHARS} characters");
        }
        let addr = match var("VIDEO_TRANSCODER_ADDR") {
            Some(addr) => addr.parse().context("VIDEO_TRANSCODER_ADDR")?,
            None => SocketAddr::from(([0, 0, 0, 0], PORT)),
        };
        let path = |name, default: &str| PathBuf::from(var(name).unwrap_or(default.to_owned()));
        Ok(Self {
            secret,
            addr,
            work: path("VIDEO_TRANSCODER_WORK", "/work"),
            device: path("VIDEO_TRANSCODER_DEVICE", "/dev/dri/renderD128"),
            programs: path("VIDEO_TRANSCODER_PROGRAMS", "/usr/local/bin"),
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_short_secret_or_none_is_refused() {
        assert!(Config::read(|_| None).is_err());
        assert!(Config::read(|_| Some("short".to_owned())).is_err());
        let secret = "s".repeat(32);
        let var = |name: &str| (name == "VIDEO_TRANSCODER_SECRET").then(|| secret.clone());
        assert_eq!(Config::read(var).unwrap().addr.port(), PORT);
    }
}
