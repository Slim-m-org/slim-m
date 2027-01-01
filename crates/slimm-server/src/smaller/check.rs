// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What making files smaller would save, from trying some of the real ones and keeping nothing.

use std::time::{Duration, Instant};

use anyhow::Context;
use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};

use super::pass::rest;
use super::picture::{Looked, Source, try_out};
use super::tries::noted;
use super::video;
use crate::arrange::Arrange as _;
use crate::media::to_hex;
use crate::state::AppState;
use crate::store::smaller::{Amount, PICTURE_STEP, Scope, VIDEO_STEP};

/// Pictures and videos tried; every stored byte is equally likely to be in one.
const PICTURES_TRIED: usize = 200;
const VIDEOS_TRIED: usize = 40;
/// Less than this in all is not worth taking the originals away for.
const NEXT_TO_NOTHING: i64 = 10 * 1000 * 1000;

/// What a check found; `None` of it changed anything.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Found {
    pub pictures: Amount,
    pub videos: Amount,
    pub sounds: Amount,
    pub others: Amount,
    /// Originals kept beside a compressed upload, which go completely.
    pub originals: Amount,
    /// How many pictures were tried.
    pub tried: i64,
    /// Bytes the pictures would lose, from and to.
    pub saves_from: i64,
    pub saves_to: i64,
    /// How long the pictures would take.
    pub takes_seconds: i64,
    pub is_worth_it: bool,
    /// The same for videos; absent when no video transcoder was there to try them.
    pub video_estimate: Option<Estimate>,
}

/// What making one kind of file smaller would bring.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Estimate {
    pub tried: i64,
    pub saves_from: i64,
    pub saves_to: i64,
    pub takes_seconds: i64,
    pub is_worth_it: bool,
}

/// The files to try, each with how often it was drawn.
struct Sample {
    all: Amount,
    files: Vec<(Vec<u8>, i64, u32)>,
    is_all: bool,
}

/// What trying some files said, one share for every time a file was drawn.
#[derive(Default)]
struct Said {
    /// Of its bytes, what each loses.
    shares: Vec<f64>,
    /// Seconds for each byte.
    pace: Vec<f64>,
    /// One standard error of all that was tried, squared.
    error: f64,
}

pub(super) async fn run(state: &AppState, turn: i64, scope: Scope) -> anyhow::Result<()> {
    let store = &state.store;
    if scope == Scope::Copied {
        store.mark_copied_files().await?;
    }
    let amounts = store.stored_amounts(scope).await?;
    let pictures = Sample::draw(state, PICTURE_STEP, scope, PICTURES_TRIED).await?;
    let videos = match state.video_transcoder.is_set() {
        true => Some(Sample::draw(state, VIDEO_STEP, scope, VIDEOS_TRIED).await?),
        false => None,
    };
    let count = |sample: &Sample| sample.files.len() as i64;
    let total = count(&pictures) + videos.as_ref().map_or(0, count);
    let mut looked = 0;

    let metadata = store.media_compression().await?.metadata;
    let mut said = Said::default();
    for (sha256, size, hits) in &pictures.files {
        // With this write, because a pass writes down every file as well and rests longer for it.
        let mut began = Instant::now();
        if !store.note_smaller_check(turn, looked, total).await? {
            return Ok(());
        }
        looked += 1;
        let source = Source::Stored(state.media.attachment_blob(&to_hex(sha256)));
        let bytes = u64::try_from(*size)?;
        let (tried, took) = loop {
            let trying = try_out(&state.media, source.clone(), bytes, metadata);
            match noted(store, sha256, trying).await {
                Ok(Looked::Busy) if store.is_smaller_turn_at_work(turn).await? => {
                    began = Instant::now();
                }
                tried => break (tried, began.elapsed()),
            }
        };
        let saves = match tried {
            Ok(Looked::Smaller(small)) => size - i64::try_from(small)?,
            Ok(_) => 0,
            Err(err) => {
                tracing::warn!(error = %err, attachment = %to_hex(sha256), "a picture could not be tried");
                0
            }
        };
        said.add((*size, *hits), saves, 0, took);
        // Somebody waits for the answer, so half the time is enough of a rest.
        tokio::time::sleep(took).await;
    }
    let pictures = pictures.estimate(&said);

    let mut video_estimate = None;
    if let Some(videos) = videos {
        let mut said = Said::default();
        for (sha256, size, hits) in &videos.files {
            if !store.note_smaller_check(turn, looked, total).await? {
                return Ok(());
            }
            looked += 1;
            let Some(tried) = video::try_out(state, turn, sha256, *size).await? else {
                break;
            };
            let took = Duration::from_millis(tried.millis.try_into()?);
            said.add((*size, *hits), tried.saves, tried.error, took);
        }
        let is_whole = said.shares.len() == videos.draws();
        video_estimate = is_whole.then(|| videos.estimate(&said));
    }
    let found = Found {
        pictures: amounts.pictures,
        videos: amounts.videos,
        sounds: amounts.sounds,
        others: amounts.others,
        originals: amounts.originals,
        tried: pictures.tried,
        saves_from: pictures.saves_from,
        saves_to: pictures.saves_to,
        takes_seconds: pictures.takes_seconds,
        is_worth_it: is_worth_it(&pictures, amounts.originals.bytes),
        video_estimate,
    };
    let found = serde_json::to_string(&found).context("a check's result")?;
    store.end_smaller_check(turn, &found).await
}

fn is_worth_it(said: &Estimate, more: i64) -> bool {
    (said.saves_from + said.saves_to) / 2 + more >= NEXT_TO_NOTHING
}

impl Sample {
    async fn draw(state: &AppState, step: i64, scope: Scope, most: usize) -> anyhow::Result<Self> {
        let store = &state.store;
        let all = store.unseen_files(step, scope).await?;
        let is_all = all.files <= most as i64;
        let points = if is_all {
            Vec::new()
        } else {
            points(all.bytes, most)
        };
        let files = store.unseen_files_at(step, scope, &points).await?;
        Ok(Self { all, files, is_all })
    }

    fn draws(&self) -> usize {
        self.files.iter().map(|it| it.2 as usize).sum()
    }

    fn estimate(&self, said: &Said) -> Estimate {
        let bytes = self.all.bytes as f64;
        let count = said.shares.len().max(1) as f64;
        // Of all of them each counts by its size, and drawn ones are more often the large ones.
        let (saves, error, seconds) = match self.is_all {
            true => {
                let of = |each: &[f64]| {
                    let each = each.iter().zip(&self.files);
                    each.map(|(it, (_, size, _))| it * *size as f64)
                        .sum::<f64>()
                };
                (of(&said.shares), said.error.sqrt(), of(&said.pace))
            }
            false => {
                let pace = said.pace.iter().sum::<f64>() / count;
                let (share, error) = mean(&said.shares);
                (share * bytes, error * bytes, pace * bytes)
            }
        };
        let within = |it: f64| it.clamp(0.0, bytes).round() as i64;
        let mut estimate = Estimate {
            tried: self.files.len() as i64,
            // Two standard errors to each side.
            saves_from: within(saves - 2.0 * error),
            saves_to: within(saves + 2.0 * error),
            takes_seconds: seconds.round() as i64,
            is_worth_it: false,
        };
        estimate.is_worth_it = is_worth_it(&estimate, 0);
        estimate
    }
}

impl Said {
    /// A file that would lose `saves` bytes, `error` off, and `took` so long here.
    fn add(&mut self, (size, hits): (i64, u32), saves: i64, error: i64, took: Duration) {
        let size = size.max(1) as f64;
        let seconds = (took + rest(took)).as_secs_f64();
        for _ in 0..hits {
            self.shares.push(saves as f64 / size);
            self.pace.push(seconds / size);
        }
        self.error += (error as f64).powi(2);
    }
}

fn points(bytes: i64, count: usize) -> Vec<i64> {
    let bytes = bytes.max(1) as u64;
    let point = |_| (OsRng.next_u64() % bytes) as i64;
    let mut points: Vec<i64> = (0..count).map(point).collect();
    points.arrange();
    points
}

/// The mean, and one standard error of it.
fn mean(shares: &[f64]) -> (f64, f64) {
    let count = shares.len().max(1) as f64;
    let mean = shares.iter().sum::<f64>() / count;
    let off = shares.iter().map(|share| (share - mean).powi(2));
    let spread = off.sum::<f64>();
    (mean, (spread / (count - 1.0).max(1.0) / count).sqrt())
}

#[cfg(test)]
mod tests {
    use super::*;

    const SECOND: Duration = Duration::from_secs(1);

    fn sample(files: i64, size: i64, is_all: bool) -> Sample {
        let one = |_| (Vec::new(), size, 1);
        let drawn = files.min(200);
        Sample {
            all: Amount {
                files,
                bytes: files * size,
            },
            files: (0..drawn).map(one).collect(),
            is_all,
        }
    }

    #[test]
    fn a_drawn_range_is_two_standard_errors_wide_on_each_side() {
        let sample = sample(1000, 1000, false);
        let mut said = Said::default();
        for number in 0..200 {
            said.add((1000, 1), number % 2 * 600, 0, SECOND);
        }
        let found = sample.estimate(&said);
        let (from, to) = (found.saves_from, found.saves_to);
        assert!(((from + to) / 2 - 300_000).abs() < 10, "{from} to {to}");
        assert!((84_000..86_000).contains(&(to - from)), "{from} to {to}");
        assert_eq!(
            (found.tried, found.takes_seconds),
            (200, 4000),
            "with its rests"
        );
    }

    #[test]
    fn when_all_were_tried_only_what_each_was_off_by_is_left() {
        let sample = sample(3, 1000, true);
        let mut said = Said::default();
        for error in [0, 30, 40] {
            said.add((1000, 1), 500, error, SECOND);
        }
        let found = sample.estimate(&said);
        assert_eq!((found.saves_from, found.saves_to), (1400, 1600));
        assert_eq!(found.takes_seconds, 12);
    }

    #[test]
    fn a_range_never_leaves_what_there_is() {
        let nothing = sample(0, 0, true).estimate(&Said::default());
        assert_eq!((nothing.saves_from, nothing.saves_to), (0, 0));
        let mut said = Said::default();
        said.add((1000, 1), 990, 100, SECOND);
        let found = sample(1, 1000, true).estimate(&said);
        assert_eq!((found.saves_from, found.saves_to), (790, 1000));
    }

    #[test]
    fn a_long_one_rests_shortly() {
        let mut said = Said::default();
        said.add((1, 1), 0, 0, SECOND * 60);
        assert_eq!(said.pace, [65.0]);
    }
}
