// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the operator sets, all by environment variable.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::path::PathBuf;
use std::time::Duration;

use crate::voice::Cutter;

/// The shortest secret accepted, matching the server's own rule.
const MIN_SECRET_CHARS: usize = 32;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Config {
    pub listen: SocketAddr,
    /// The bearer secret the server presents.
    pub secret: String,
    pub engine: Engine,
    /// `None` detects the language of each utterance.
    pub language: Option<String>,
    pub threads: usize,
    /// Cores whisper uses for one utterance; a larger model needs more to keep up with speech.
    pub whisper_threads: usize,
    pub max_sessions: u32,
    /// The Piper binary and voice for `/v1/speak`; `None` without a voice leaves speech off.
    pub piper: Option<PiperConfig>,
    /// How long after the last call or clip the model leaves memory; `None` keeps it.
    pub release_after: Option<Duration>,
}

/// What turns speech into text.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Engine {
    /// whisper.cpp with this model file, for any language it knows.
    Whisper(PathBuf),
    /// Parakeet unified, English only, with the Silero voice detector.
    Parakeet { folder: PathBuf, detector: PathBuf },
}

impl Engine {
    /// The engine's name, as `ready` tells the server.
    pub fn name(&self) -> &'static str {
        match self {
            Self::Whisper(_) => "whisper.cpp",
            Self::Parakeet { .. } => "parakeet",
        }
    }

    /// How calls are cut into utterances for this engine.
    pub fn cutter(&self) -> Cutter {
        match self {
            Self::Whisper(_) => Cutter::Loudness,
            Self::Parakeet { detector, .. } => Cutter::Silero(detector.clone()),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PiperConfig {
    pub bin: PathBuf,
    pub model: PathBuf,
}

impl Config {
    pub fn from_env() -> anyhow::Result<Self> {
        Self::from_map(&std::env::vars().collect())
    }

    pub fn from_map(env: &HashMap<String, String>) -> anyhow::Result<Self> {
        let get = |key: &str| env.get(key).map(|v| v.trim()).filter(|v| !v.is_empty());
        let secret = get("LISTENER_SECRET").unwrap_or_default().to_owned();
        if secret.chars().count() < MIN_SECRET_CHARS {
            anyhow::bail!("LISTENER_SECRET must be at least {MIN_SECRET_CHARS} characters");
        }
        let language = get("WHISPER_LANGUAGE")
            .filter(|l| !l.eq_ignore_ascii_case("auto"))
            .map(str::to_owned);
        let engine = match get("LISTENER_ENGINE").unwrap_or("whisper") {
            "whisper" => Engine::Whisper(
                get("WHISPER_MODEL")
                    .unwrap_or("/models/ggml-base.bin")
                    .into(),
            ),
            "parakeet" => {
                if let Some(other) = language.as_deref().filter(|l| *l != "en") {
                    anyhow::bail!("LISTENER_ENGINE=parakeet writes English only, not {other:?}");
                }
                Engine::Parakeet {
                    folder: get("PARAKEET_MODEL")
                        .unwrap_or("/models/parakeet-unified-en-0.6b")
                        .into(),
                    detector: get("SILERO_MODEL")
                        .unwrap_or("/models/silero_vad.onnx")
                        .into(),
                }
            }
            other => {
                anyhow::bail!("LISTENER_ENGINE must be whisper or parakeet, not {other:?}")
            }
        };
        let release_minutes = number(get("LISTENER_RELEASE_MINUTES"), 10)?;
        Ok(Self {
            listen: get("LISTENER_ADDR").unwrap_or("0.0.0.0:9400").parse()?,
            secret,
            engine,
            language,
            threads: number(get("LISTENER_THREADS"), 4)?.max(1) as usize,
            whisper_threads: number(get("WHISPER_THREADS"), 1)?.max(1) as usize,
            max_sessions: number(get("LISTENER_MAX_SESSIONS"), 2)?.max(1),
            piper: get("PIPER_MODEL").map(|model| PiperConfig {
                bin: get("PIPER_BIN").unwrap_or("piper").into(),
                model: model.into(),
            }),
            release_after: (release_minutes > 0)
                .then(|| Duration::from_secs(u64::from(release_minutes) * 60)),
        })
    }
}

fn number(raw: Option<&str>, default: u32) -> anyhow::Result<u32> {
    raw.map_or(Ok(default), |v| Ok(v.parse()?))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env(pairs: &[(&str, &str)]) -> HashMap<String, String> {
        pairs
            .iter()
            .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
            .collect()
    }

    const SECRET: &str = "0123456789abcdef0123456789abcdef";

    #[test]
    fn defaults_are_two_sessions_four_threads_and_auto_language() {
        let config = Config::from_map(&env(&[("LISTENER_SECRET", SECRET)])).unwrap();
        assert_eq!(config.max_sessions, 2);
        assert_eq!(config.threads, 4);
        assert_eq!(config.whisper_threads, 1);
        assert_eq!(config.language, None);
        assert_eq!(
            config.engine,
            Engine::Whisper(PathBuf::from("/models/ggml-base.bin"))
        );
        assert_eq!(config.engine.cutter(), Cutter::Loudness);
        assert_eq!(config.release_after, Some(Duration::from_secs(600)));
    }

    #[test]
    fn parakeet_comes_with_the_voice_detector_and_refuses_another_language() {
        let mut set = env(&[
            ("LISTENER_SECRET", SECRET),
            ("LISTENER_ENGINE", "parakeet"),
            ("SILERO_MODEL", "/m/vad.onnx"),
        ]);
        let config = Config::from_map(&set).unwrap();
        assert_eq!(config.engine.cutter(), Cutter::Silero("/m/vad.onnx".into()));
        assert_eq!(config.engine.name(), "parakeet");
        set.insert("WHISPER_LANGUAGE".into(), "en".into());
        assert!(Config::from_map(&set).is_ok());
        set.insert("WHISPER_LANGUAGE".into(), "de".into());
        assert!(Config::from_map(&set).is_err());
    }

    #[test]
    fn an_unknown_engine_is_refused_and_zero_minutes_keeps_the_model() {
        let bad = env(&[("LISTENER_SECRET", SECRET), ("LISTENER_ENGINE", "other")]);
        assert!(Config::from_map(&bad).is_err());
        let keep = env(&[
            ("LISTENER_SECRET", SECRET),
            ("LISTENER_RELEASE_MINUTES", "0"),
        ]);
        assert_eq!(Config::from_map(&keep).unwrap().release_after, None);
    }

    #[test]
    fn a_missing_or_short_secret_is_refused() {
        assert!(Config::from_map(&env(&[])).is_err());
        assert!(Config::from_map(&env(&[("LISTENER_SECRET", "short")])).is_err());
    }

    #[test]
    fn language_auto_means_detect_and_a_code_is_kept() {
        let auto = env(&[("LISTENER_SECRET", SECRET), ("WHISPER_LANGUAGE", "AUTO")]);
        assert_eq!(Config::from_map(&auto).unwrap().language, None);
        let set = env(&[("LISTENER_SECRET", SECRET), ("WHISPER_LANGUAGE", "de")]);
        assert_eq!(
            Config::from_map(&set).unwrap().language.as_deref(),
            Some("de")
        );
    }

    #[test]
    fn speech_is_off_without_a_voice_and_on_with_one() {
        let off = Config::from_map(&env(&[("LISTENER_SECRET", SECRET)])).unwrap();
        assert_eq!(off.piper, None);
        let on = Config::from_map(&env(&[
            ("LISTENER_SECRET", SECRET),
            ("PIPER_MODEL", "/v/a.onnx"),
        ]))
        .unwrap();
        assert_eq!(
            on.piper,
            Some(PiperConfig {
                bin: PathBuf::from("piper"),
                model: PathBuf::from("/v/a.onnx")
            })
        );
    }

    #[test]
    fn numbers_come_from_the_environment() {
        let config = Config::from_map(&env(&[
            ("LISTENER_SECRET", SECRET),
            ("LISTENER_THREADS", "8"),
            ("LISTENER_MAX_SESSIONS", "3"),
            ("WHISPER_THREADS", "4"),
        ]))
        .unwrap();
        assert_eq!(
            (config.threads, config.max_sessions, config.whisper_threads),
            (8, 3, 4)
        );
    }
}
