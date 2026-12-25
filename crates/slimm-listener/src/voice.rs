// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What counts as speech while cutting one person's stream into utterances: either loudness
//! against the room, or the Silero voice detector, which lets music and games pass by.

use std::path::{Path, PathBuf};

use crate::endpoint::Endpointer;

/// Decides for each 20 ms frame, in order, whether it is speech.
pub trait SpeechGate: Send {
    fn is_speech(&mut self, frame: &[i16]) -> bool;

    /// Frames kept from before the first speech frame, so a word is not clipped.
    fn pre_roll_frames(&self) -> usize;

    /// Shorter speech than this is dropped.
    fn min_utterance_ms(&self) -> i64;
}

/// How a session cuts its speakers' audio.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cutter {
    Loudness,
    /// The Silero model's file.
    Silero(PathBuf),
}

impl Cutter {
    /// A fresh endpointer; loudness takes over if the detector cannot load, so a speaker is never lost.
    pub fn endpointer(&self, origin_ms: i64) -> Endpointer {
        match self {
            Self::Loudness => Endpointer::new(origin_ms),
            Self::Silero(model) => match silero(model) {
                Ok(gate) => Endpointer::with_gate(origin_ms, gate),
                Err(err) => {
                    tracing::warn!(%err, "no voice detector, cutting by loudness");
                    Endpointer::new(origin_ms)
                }
            },
        }
    }
}

#[cfg(not(feature = "parakeet"))]
fn silero(_: &Path) -> anyhow::Result<Box<dyn SpeechGate>> {
    anyhow::bail!("this build has no voice detector; build with the parakeet feature")
}

#[cfg(feature = "parakeet")]
fn silero(model: &Path) -> anyhow::Result<Box<dyn SpeechGate>> {
    Ok(Box::new(detector::Silero::load(model)?))
}

#[cfg(feature = "parakeet")]
mod detector {
    use std::path::Path;

    use sherpa_onnx::{VadModelConfig, VoiceActivityDetector};

    use super::SpeechGate;
    use crate::endpoint::SAMPLE_RATE;

    /// Speech the detector must hear before it says so; the pre-roll reaches back over it.
    const MIN_SPEECH_S: f32 = 0.1;
    const MIN_SILENCE_S: f32 = 0.1;
    const PRE_ROLL_FRAMES: usize = 18;
    const MIN_UTTERANCE_MS: i64 = 200;
    const BUFFER_S: f32 = 30.0;

    pub struct Silero(VoiceActivityDetector);

    impl Silero {
        pub fn load(model: &Path) -> anyhow::Result<Self> {
            anyhow::ensure!(model.is_file(), "{} is missing", model.display());
            let mut config = VadModelConfig::default();
            config.silero_vad.model = Some(model.to_string_lossy().into_owned());
            config.silero_vad.threshold = 0.5;
            config.silero_vad.min_speech_duration = MIN_SPEECH_S;
            config.silero_vad.min_silence_duration = MIN_SILENCE_S;
            config.silero_vad.max_speech_duration = 15.0;
            config.silero_vad.window_size = 512;
            config.sample_rate = SAMPLE_RATE as i32;
            config.num_threads = 1;
            VoiceActivityDetector::create(&config, BUFFER_S)
                .map(Self)
                .ok_or_else(|| anyhow::anyhow!("loading {}", model.display()))
        }
    }

    impl SpeechGate for Silero {
        fn is_speech(&mut self, frame: &[i16]) -> bool {
            let samples: Vec<f32> = frame.iter().map(|s| f32::from(*s) / 32768.0).collect();
            self.0.accept_waveform(&samples);
            // Its own segments are not used, and it would keep them forever.
            self.0.clear();
            self.0.detected()
        }

        fn pre_roll_frames(&self) -> usize {
            PRE_ROLL_FRAMES
        }

        fn min_utterance_ms(&self) -> i64 {
            MIN_UTTERANCE_MS
        }
    }
}
