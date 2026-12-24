// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Speech to text on this machine's CPU. The engine is behind [`Transcriber`]
//! so tests need no model; `whisper` and `parakeet` hold the real ones. A fixed pool
//! of worker threads runs one utterance at a time each, so a busy call queues
//! (see `backlog`) rather than spreading over every core of a home server.

use std::panic::{AssertUnwindSafe, catch_unwind};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{Receiver, Sender, channel};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use tokio::sync::mpsc::UnboundedSender;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Transcript {
    pub text: String,
    pub language: Option<String>,
}

pub trait Transcriber: Send + Sync + 'static {
    /// The text of 16 kHz mono `pcm`, detecting the language unless one is given.
    fn transcribe(&self, pcm: &[i16], language: Option<&str>) -> anyhow::Result<Transcript>;

    /// Like [`Self::transcribe`], giving up early once `cancel` is set. An engine that cannot stop mid-run keeps the default.
    fn transcribe_until(
        &self,
        pcm: &[i16],
        language: Option<&str>,
        _cancel: &AtomicBool,
    ) -> anyhow::Result<Transcript> {
        self.transcribe(pcm, language)
    }

    /// The model's file name, for `ready`.
    fn model(&self) -> String;

    /// Gets the model back into memory after [`Self::release`]. An engine that never lets go keeps the default.
    fn warm(&self) {}

    /// Lets go of the model's memory until it is next needed; true when there was some to let go of.
    fn release(&self) -> bool {
        false
    }
}

/// Who an utterance belongs to, carried through the pool untouched.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Meta {
    pub session: String,
    pub identity: String,
    pub start_ms: i64,
    pub end_ms: i64,
    /// The speaker's consent generation when this was dispatched; a result from an older one is stale.
    pub generation: u64,
}

pub struct Work {
    pub meta: Meta,
    pub pcm: Vec<i16>,
    pub language: Option<String>,
    pub reply: UnboundedSender<Done>,
    /// Set by whoever no longer wants the result, so the job is skipped or stops early.
    pub cancel: Option<Arc<AtomicBool>>,
}

pub struct Done {
    pub meta: Meta,
    pub result: anyhow::Result<Transcript>,
}

/// A fixed set of worker threads sharing one queue.
pub struct Pool {
    work: Sender<Work>,
    size: usize,
    model: String,
    transcriber: Arc<dyn Transcriber>,
    usage: Arc<Usage>,
}

/// Who still needs the model, so it is let go of only between calls.
struct Usage {
    calls: AtomicUsize,
    last: Mutex<Instant>,
}

impl Usage {
    fn touch(&self) {
        *self.last.lock().unwrap_or_else(PoisonError::into_inner) = Instant::now();
    }

    fn idle_for(&self, limit: Duration) -> bool {
        let last = *self.last.lock().unwrap_or_else(PoisonError::into_inner);
        self.calls.load(Ordering::Acquire) == 0 && last.elapsed() >= limit
    }
}

/// Keeps the model in memory while a call is being heard.
pub struct InCall(Arc<Usage>);

impl Drop for InCall {
    fn drop(&mut self) {
        self.0.touch();
        self.0.calls.fetch_sub(1, Ordering::AcqRel);
    }
}

impl Pool {
    pub fn new(transcriber: Arc<dyn Transcriber>, threads: usize) -> Self {
        let (work, queue) = channel::<Work>();
        let queue: Arc<Mutex<Receiver<Work>>> = Arc::new(Mutex::new(queue));
        let usage = Arc::new(Usage {
            calls: AtomicUsize::new(0),
            last: Mutex::new(Instant::now()),
        });
        let size = threads.max(1);
        for n in 0..size {
            let (queue, transcriber) = (Arc::clone(&queue), Arc::clone(&transcriber));
            let usage = Arc::clone(&usage);
            std::thread::Builder::new()
                .name(format!("stt-{n}"))
                .spawn(move || worker(&queue, transcriber.as_ref(), &usage))
                .expect("spawning a transcription worker");
        }
        Self {
            work,
            size,
            model: transcriber.model(),
            transcriber,
            usage,
        }
    }

    pub fn submit(&self, work: Work) {
        self.usage.touch();
        let _ = self.work.send(work);
    }

    /// Marks a call as being heard and loads the model for it in the background.
    pub fn in_call(&self) -> InCall {
        self.usage.calls.fetch_add(1, Ordering::AcqRel);
        let transcriber = Arc::clone(&self.transcriber);
        std::thread::spawn(move || transcriber.warm());
        InCall(Arc::clone(&self.usage))
    }

    /// Lets go of the model if no call was heard and nothing was transcribed for `limit`.
    pub fn release_if_idle(&self, limit: Duration) -> bool {
        self.usage.idle_for(limit) && self.transcriber.release()
    }

    /// How many utterances can be in flight at once.
    pub fn size(&self) -> usize {
        self.size
    }

    pub fn model(&self) -> &str {
        &self.model
    }
}

fn worker(queue: &Mutex<Receiver<Work>>, transcriber: &dyn Transcriber, usage: &Usage) {
    loop {
        let next = queue
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .recv();
        let Ok(work) = next else { return };
        let result = run_job(transcriber, &work);
        usage.touch();
        let _ = work.reply.send(Done {
            meta: work.meta,
            result,
        });
    }
}

/// Runs one job, turning a panic in the engine into an error so the worker and its slot survive.
fn run_job(transcriber: &dyn Transcriber, work: &Work) -> anyhow::Result<Transcript> {
    let never = AtomicBool::new(false);
    let cancel = work.cancel.as_deref().unwrap_or(&never);
    if cancel.load(Ordering::Acquire) {
        anyhow::bail!("cancelled before it started");
    }
    catch_unwind(AssertUnwindSafe(|| {
        transcriber.transcribe_until(&work.pcm, work.language.as_deref(), cancel)
    }))
    .unwrap_or_else(|_| Err(anyhow::anyhow!("the transcription engine panicked")))
}

/// Text whisper emits for silence or noise, which is not something anyone said: nothing but
/// `[...]` and `(...)` markers.
pub fn is_noise_marker(text: &str) -> bool {
    let mut rest = text.trim();
    while let Some(first) = rest.chars().next() {
        let close = match first {
            '[' => ']',
            '(' => ')',
            _ => return false,
        };
        let Some(end) = rest.find(close) else {
            return false;
        };
        rest = rest[end + 1..].trim_start();
    }
    true
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use super::*;

    struct Echo;

    impl Transcriber for Echo {
        fn transcribe(&self, pcm: &[i16], language: Option<&str>) -> anyhow::Result<Transcript> {
            Ok(Transcript {
                text: format!("{} samples", pcm.len()),
                language: language.map(str::to_owned),
            })
        }

        fn model(&self) -> String {
            "echo".into()
        }
    }

    fn meta(identity: &str) -> Meta {
        Meta {
            session: "s".into(),
            identity: identity.into(),
            start_ms: 0,
            end_ms: 1,
            generation: 0,
        }
    }

    #[tokio::test]
    async fn the_pool_runs_work_and_replies_with_the_meta_it_was_given() {
        let pool = Pool::new(Arc::new(Echo), 2);
        let (reply, mut done) = tokio::sync::mpsc::unbounded_channel();
        for who in ["a", "b", "c"] {
            pool.submit(Work {
                meta: meta(who),
                pcm: vec![0; 160],
                language: Some("en".into()),
                reply: reply.clone(),
                cancel: None,
            });
        }
        let mut seen = Vec::new();
        for _ in 0..3 {
            let got = tokio::time::timeout(Duration::from_secs(5), done.recv())
                .await
                .unwrap()
                .unwrap();
            assert_eq!(got.result.unwrap().text, "160 samples");
            seen.push(got.meta.identity);
        }
        seen.sort();
        assert_eq!(seen, ["a", "b", "c"]);
        assert_eq!((pool.size(), pool.model()), (2, "echo"));
    }

    /// Panics on the first utterance, then behaves.
    struct Flaky(AtomicBool);

    impl Transcriber for Flaky {
        fn transcribe(&self, pcm: &[i16], _: Option<&str>) -> anyhow::Result<Transcript> {
            assert!(self.0.swap(true, Ordering::SeqCst), "the engine blew up");
            Ok(Transcript {
                text: format!("{} samples", pcm.len()),
                language: None,
            })
        }

        fn model(&self) -> String {
            "flaky".into()
        }
    }

    fn job(
        who: &str,
        cancel: Option<Arc<AtomicBool>>,
    ) -> (Work, tokio::sync::mpsc::UnboundedReceiver<Done>) {
        let (reply, done) = tokio::sync::mpsc::unbounded_channel();
        let work = Work {
            meta: meta(who),
            pcm: vec![0; 160],
            language: None,
            reply,
            cancel,
        };
        (work, done)
    }

    #[tokio::test]
    async fn a_panicking_engine_answers_with_an_error_and_keeps_its_worker() {
        let pool = Pool::new(Arc::new(Flaky(AtomicBool::new(false))), 1);
        for (who, ok) in [("first", false), ("second", true)] {
            let (work, mut done) = job(who, None);
            pool.submit(work);
            let got = tokio::time::timeout(Duration::from_secs(5), done.recv())
                .await
                .expect("the worker answered")
                .unwrap();
            assert_eq!(got.result.is_ok(), ok, "{who}");
        }
    }

    /// Runs until its cancel flag is set, then says so.
    struct UntilCancelled(Arc<AtomicBool>);

    impl Transcriber for UntilCancelled {
        fn transcribe(&self, _: &[i16], _: Option<&str>) -> anyhow::Result<Transcript> {
            self.0.store(true, Ordering::SeqCst);
            anyhow::bail!("ran to the end")
        }

        fn transcribe_until(
            &self,
            _: &[i16],
            _: Option<&str>,
            cancel: &AtomicBool,
        ) -> anyhow::Result<Transcript> {
            while !cancel.load(Ordering::Acquire) {
                std::thread::sleep(Duration::from_millis(5));
            }
            anyhow::bail!("stopped early")
        }

        fn model(&self) -> String {
            "until".into()
        }
    }

    #[tokio::test]
    async fn a_cancelled_job_is_not_started_and_a_running_one_is_told_to_stop() {
        let ran = Arc::new(AtomicBool::new(false));
        let pool = Pool::new(Arc::new(UntilCancelled(Arc::clone(&ran))), 1);
        let cancelled = Arc::new(AtomicBool::new(true));
        let (work, mut done) = job("before", Some(cancelled));
        pool.submit(work);
        let got = done.recv().await.unwrap();
        assert!(got.result.unwrap_err().to_string().contains("cancelled"));
        assert!(!ran.load(Ordering::SeqCst), "the engine never started it");

        let flag = Arc::new(AtomicBool::new(false));
        let (work, mut done) = job("during", Some(Arc::clone(&flag)));
        pool.submit(work);
        tokio::time::sleep(Duration::from_millis(50)).await;
        flag.store(true, Ordering::Release);
        let got = tokio::time::timeout(Duration::from_secs(5), done.recv())
            .await
            .expect("the running job stopped")
            .unwrap();
        assert!(
            got.result
                .unwrap_err()
                .to_string()
                .contains("stopped early")
        );
    }

    #[test]
    fn silence_markers_are_not_speech() {
        for marker in [
            "",
            "  ",
            "[BLANK_AUDIO]",
            "(music)",
            " [ Silence ] ",
            "[Music] (applause)",
        ] {
            assert!(is_noise_marker(marker), "{marker:?}");
        }
        for speech in [
            "hello [there]",
            "[BLANK_AUDIO] hello [BLANK_AUDIO]",
            "[unclosed",
        ] {
            assert!(!is_noise_marker(speech), "{speech:?}");
        }
    }

    /// Counts loads and releases of a model that can be let go of.
    #[derive(Default)]
    struct Heavy {
        warmed: AtomicUsize,
        released: AtomicUsize,
    }

    impl Transcriber for Heavy {
        fn transcribe(&self, _: &[i16], _: Option<&str>) -> anyhow::Result<Transcript> {
            anyhow::bail!("not used")
        }

        fn model(&self) -> String {
            "heavy".into()
        }

        fn warm(&self) {
            self.warmed.fetch_add(1, Ordering::AcqRel);
        }

        fn release(&self) -> bool {
            self.released.fetch_add(1, Ordering::AcqRel) == 0
        }
    }

    #[test]
    fn the_model_is_let_go_of_only_between_calls_and_only_after_the_limit() {
        let heavy = Arc::new(Heavy::default());
        let pool = Pool::new(Arc::clone(&heavy) as Arc<dyn Transcriber>, 1);
        let released = || heavy.released.load(Ordering::Acquire);
        assert!(!pool.release_if_idle(Duration::from_secs(600)));
        let (one, two) = (pool.in_call(), pool.in_call());
        drop(one);
        assert!(!pool.release_if_idle(Duration::ZERO));
        assert_eq!(released(), 0);
        drop(two);
        assert!(!pool.release_if_idle(Duration::from_secs(600)));
        assert!(pool.release_if_idle(Duration::ZERO));
        assert_eq!(released(), 1);
    }
}
