// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! NVIDIA's Parakeet unified (English) through sherpa-onnx, on one core per utterance.
//! It computes only the sound it is given, where whisper always computes 30 s (docs/research/listener-benchmark-2026-12-24.md).

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use sherpa_onnx::{OfflineRecognizer, OfflineRecognizerConfig};

use crate::endpoint::SAMPLE_RATE;
use crate::stt::{Transcriber, Transcript};

const LANGUAGE: &str = "en";
/// Memory grows with the length decoded at once, so a longer clip is split.
const LONGEST_PIECE: usize = 20 * SAMPLE_RATE;
const SHORTEST_PIECE: usize = 10 * SAMPLE_RATE;
/// Makes "nothing said" a little less likely; without it four times as many short phrases came back empty.
const BLANK_PENALTY: f32 = 1.0;
const QUIET_WINDOW: usize = SAMPLE_RATE / 10;

pub struct ParakeetTranscriber {
    folder: PathBuf,
    loaded: Mutex<Option<Arc<OfflineRecognizer>>>,
}

impl ParakeetTranscriber {
    /// Loads the model once, so a missing or broken file stops the start and not the first call.
    pub fn load(folder: &Path) -> anyhow::Result<Self> {
        let found = Self {
            folder: folder.to_owned(),
            loaded: Mutex::new(None),
        };
        found.recognizer()?;
        Ok(found)
    }

    fn recognizer(&self) -> anyhow::Result<Arc<OfflineRecognizer>> {
        let mut loaded = self.loaded.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(recognizer) = loaded.as_ref() {
            return Ok(Arc::clone(recognizer));
        }
        let file = |name: &str| {
            let path = self.folder.join(name);
            anyhow::ensure!(path.is_file(), "{} is missing", path.display());
            Ok(Some(path.to_string_lossy().into_owned()))
        };
        let mut config = OfflineRecognizerConfig::default();
        config.model_config.transducer.encoder = file("encoder.int8.onnx")?;
        config.model_config.transducer.decoder = file("decoder.int8.onnx")?;
        config.model_config.transducer.joiner = file("joiner.int8.onnx")?;
        config.model_config.tokens = file("tokens.txt")?;
        config.model_config.model_type = Some("nemo_transducer".into());
        config.model_config.num_threads = 1;
        config.blank_penalty = BLANK_PENALTY;
        let recognizer = OfflineRecognizer::create(&config)
            .ok_or_else(|| anyhow::anyhow!("loading the model in {}", self.folder.display()))?;
        let recognizer = Arc::new(recognizer);
        *loaded = Some(Arc::clone(&recognizer));
        Ok(recognizer)
    }
}

impl Transcriber for ParakeetTranscriber {
    fn transcribe(&self, pcm: &[i16], language: Option<&str>) -> anyhow::Result<Transcript> {
        if let Some(other) = language.filter(|l| !matches!(*l, "" | "auto" | LANGUAGE)) {
            anyhow::bail!("this model writes English only, not {other:?}");
        }
        let recognizer = self.recognizer()?;
        let mut texts = Vec::new();
        for piece in pieces(pcm) {
            let mut text = decode(&recognizer, piece)?;
            if text.is_empty() {
                text = decode(&recognizer, &padded(piece))?;
            }
            texts.push(text);
        }
        texts.retain(|text| !text.is_empty());
        Ok(Transcript {
            text: texts.join(" "),
            language: Some(LANGUAGE.into()),
        })
    }

    fn model(&self) -> String {
        self.folder
            .file_name()
            .map_or_else(String::new, |n| n.to_string_lossy().into_owned())
    }

    fn warm(&self) {
        if let Err(err) = self.recognizer() {
            tracing::warn!(%err, "could not load the speech model");
        }
    }

    fn release(&self) -> bool {
        let mut loaded = self.loaded.lock().unwrap_or_else(PoisonError::into_inner);
        loaded.take().is_some()
    }
}

fn decode(recognizer: &OfflineRecognizer, pcm: &[i16]) -> anyhow::Result<String> {
    let samples: Vec<f32> = pcm.iter().map(|s| f32::from(*s) / 32768.0).collect();
    let stream = recognizer.create_stream();
    stream.accept_waveform(SAMPLE_RATE as i32, &samples);
    recognizer.decode(&stream);
    let result = stream
        .get_result()
        .ok_or_else(|| anyhow::anyhow!("the engine gave no result"))?;
    Ok(result.text.trim().to_owned())
}

/// `pcm` with silence around it: the model now and then writes nothing for speech, and hears it this way.
fn padded(pcm: &[i16]) -> Vec<i16> {
    let silence = [0; SAMPLE_RATE / 2];
    [&silence, pcm, &silence].concat()
}

/// `pcm` in pieces of at most 20 s, each cut at the quietest moment after its tenth second.
fn pieces(mut pcm: &[i16]) -> Vec<&[i16]> {
    let mut found = Vec::new();
    while pcm.len() > LONGEST_PIECE {
        let (at, _) = pcm[SHORTEST_PIECE..LONGEST_PIECE]
            .chunks_exact(QUIET_WINDOW)
            .map(|w| w.iter().map(|s| u64::from(s.unsigned_abs())).sum::<u64>())
            .enumerate()
            .min_by_key(|(_, loudness)| *loudness)
            .expect("ten seconds hold a window");
        let (piece, rest) = pcm.split_at(SHORTEST_PIECE + at * QUIET_WINDOW + QUIET_WINDOW / 2);
        found.push(piece);
        pcm = rest;
    }
    found.push(pcm);
    found
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_short_clip_stays_whole() {
        assert_eq!(pieces(&vec![5; LONGEST_PIECE]).len(), 1);
    }

    #[test]
    fn a_long_clip_is_cut_in_the_pause_and_loses_nothing() {
        let mut pcm = vec![1000_i16; 45 * SAMPLE_RATE];
        let pause = 14 * SAMPLE_RATE;
        pcm[pause..pause + SAMPLE_RATE / 2].fill(0);
        let cut = pieces(&pcm);
        assert!((pause..pause + SAMPLE_RATE / 2).contains(&cut[0].len()));
        assert!(cut.iter().all(|piece| piece.len() <= LONGEST_PIECE));
        assert_eq!(cut.concat(), pcm);
    }
}
