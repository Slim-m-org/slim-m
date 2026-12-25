// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! whisper.cpp, for every language and as the way back from Parakeet.

use std::collections::HashMap;
use std::ffi::c_void;
use std::path::Path;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

use whisper_rs::{FullParams, SamplingStrategy, WhisperContext, WhisperContextParameters};

use crate::stt::{Transcriber, Transcript};

/// Decoder settings per language, built once: whisper-rs never frees the language string it is handed.
struct ParamsCache {
    built: Mutex<HashMap<Option<String>, FullParams<'static, 'static>>>,
    threads: usize,
}

impl Default for ParamsCache {
    fn default() -> Self {
        Self::with_threads(1)
    }
}

impl ParamsCache {
    fn with_threads(threads: usize) -> Self {
        Self {
            built: Mutex::default(),
            threads: threads.max(1),
        }
    }

    fn n_threads(&self) -> i32 {
        i32::try_from(self.threads).unwrap_or(i32::MAX)
    }

    /// A fresh copy of the settings for `language`; `None` and "auto" detect it.
    fn get(&self, language: Option<&str>) -> anyhow::Result<FullParams<'static, 'static>> {
        let language = language.filter(|l| !l.is_empty() && *l != "auto");
        if let Some(code) = language
            && (code.contains('\0') || whisper_rs::get_lang_id(code).is_none())
        {
            anyhow::bail!("unknown language {code:?}");
        }
        let mut built = self
            .built
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let key = language.map(str::to_owned);
        if let Some(found) = built.get(&key) {
            return Ok(found.clone());
        }
        let mut params = FullParams::new(SamplingStrategy::Greedy { best_of: 1 });
        params.set_n_threads(self.n_threads());
        if let Some(code) = &key {
            params.set_language(Some(Box::leak(code.clone().into_boxed_str())));
        } else {
            params.set_language(None);
        }
        params.set_print_special(false);
        params.set_print_progress(false);
        params.set_print_realtime(false);
        params.set_print_timestamps(false);
        params.set_no_context(true);
        built.insert(key, params.clone());
        Ok(params)
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.built.lock().unwrap().len()
    }
}

unsafe extern "C" fn cancelled(flag: *mut c_void) -> bool {
    // SAFETY: `flag` is the `AtomicBool` that `transcribe_until` keeps alive for the whole `full` call.
    unsafe { &*flag.cast::<AtomicBool>() }.load(Ordering::Acquire)
}

pub struct WhisperTranscriber {
    context: WhisperContext,
    model: String,
    params: ParamsCache,
}

impl WhisperTranscriber {
    pub fn load(path: &Path) -> anyhow::Result<Self> {
        let name = path
            .file_name()
            .map_or_else(String::new, |n| n.to_string_lossy().into_owned());
        let context = WhisperContext::new_with_params(path, WhisperContextParameters::default())
            .map_err(|e| anyhow::anyhow!("loading the model {}: {e}", path.display()))?;
        Ok(Self {
            context,
            model: name,
            params: ParamsCache::default(),
        })
    }

    /// Runs each utterance on `threads` cores instead of one.
    #[must_use]
    pub fn with_threads(mut self, threads: usize) -> Self {
        self.params = ParamsCache::with_threads(threads);
        self
    }
}

impl Transcriber for WhisperTranscriber {
    fn transcribe(&self, pcm: &[i16], language: Option<&str>) -> anyhow::Result<Transcript> {
        self.transcribe_until(pcm, language, &AtomicBool::new(false))
    }

    fn transcribe_until(
        &self,
        pcm: &[i16],
        language: Option<&str>,
        cancel: &AtomicBool,
    ) -> anyhow::Result<Transcript> {
        let mut params = self.params.get(language)?;
        let mut audio = vec![0.0_f32; pcm.len()];
        whisper_rs::convert_integer_to_float_audio(pcm, &mut audio)
            .map_err(|e| anyhow::anyhow!("converting audio: {e}"))?;
        let mut state = self.context.create_state()?;
        // SAFETY: `cancel` outlives `state.full`, the only place whisper calls back.
        unsafe {
            params.set_abort_callback(Some(cancelled));
            params.set_abort_callback_user_data(std::ptr::from_ref(cancel).cast_mut().cast());
        }
        state.full(params, &audio)?;
        let mut text = String::new();
        for segment in state.as_iter() {
            text.push_str(&segment.to_str_lossy()?);
        }
        let detected = whisper_rs::get_lang_str(state.full_lang_id_from_state()).map(str::to_owned);
        Ok(Transcript {
            text: text.trim().to_owned(),
            language: language.map(str::to_owned).or(detected),
        })
    }

    fn model(&self) -> String {
        self.model.clone()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_language_is_built_once_however_often_it_is_asked_for() {
        let cache = ParamsCache::default();
        for _ in 0..5 {
            cache.get(Some("en")).unwrap();
        }
        assert_eq!(cache.len(), 1);
    }

    #[test]
    fn auto_and_no_language_share_one_entry_that_allocates_nothing_per_call() {
        let cache = ParamsCache::default();
        for language in [None, Some("auto"), Some("")] {
            cache.get(language).unwrap();
        }
        assert_eq!(cache.len(), 1);
    }

    #[test]
    fn an_unknown_language_is_refused_and_never_cached() {
        let cache = ParamsCache::default();
        for code in ["xx-nope", "e\0n"] {
            assert!(cache.get(Some(code)).is_err(), "{code:?}");
        }
        assert_eq!(cache.len(), 0);
    }

    #[test]
    fn the_configured_thread_count_reaches_whisper() {
        assert_eq!(ParamsCache::with_threads(4).n_threads(), 4);
        assert_eq!(ParamsCache::with_threads(0).n_threads(), 1);
        assert_eq!(ParamsCache::default().n_threads(), 1);
    }
}
