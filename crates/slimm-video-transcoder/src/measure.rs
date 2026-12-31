// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What making a video smaller would save and take, from doing it to short pieces of it here.

use std::path::Path;
use std::time::{Duration, Instant};

use serde::Serialize;

use crate::check::Refusal;
use crate::config::Config;
use crate::engine::{Engine, Failure, Piece};
use crate::job::{IN, OUT};
use crate::probe::{Packet, probe};
use crate::rules::{self, Stays, Video};

const PIECES: usize = 3;
/// As many pictures as the encoder puts behind one whole picture, so a piece has its fair share of those.
const PICTURES: usize = 250;
/// After so long no further piece is begun.
const LONG_ENOUGH: Duration = Duration::from_secs(20);
/// How far one piece alone can be off, of what it says would be left.
const ONE_PIECE_OFF: f64 = 0.2;
/// And several are never trusted closer than this.
const AT_LEAST_OFF: f64 = 0.05;

/// What the server is told. All zero for a video that stays, but for the time of finding that out.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize)]
pub struct Estimate {
    /// Bytes that would go.
    pub saves: u64,
    /// One standard error of that.
    pub error: u64,
    pub millis: u64,
}

/// Tries pieces of the video in `dir`, which is `size` bytes long.
pub async fn measure(
    config: &Config,
    engine: &Engine,
    dir: &Path,
    video: &Video,
    size: u64,
) -> Result<Estimate, Refusal> {
    let began = Instant::now();
    let (mut tried, mut took) = (Vec::new(), Duration::ZERO);
    let pieces = pieces(video);
    for piece in &pieces {
        let run = Instant::now();
        let bytes = match one(config, engine, dir, video, *piece).await {
            Ok(bytes) => bytes,
            Err(why) => return Err(why),
        };
        // Three programs start for a piece as for a whole video, which adds up only here.
        took += run.elapsed().saturating_sub(engine.start() * 3);
        tried.push((bytes, before(video, *piece)));
        if began.elapsed() > LONG_ENOUGH {
            break;
        }
    }
    let pictures: usize = pieces[..tried.len()].iter().map(|it| it.pictures).sum();
    let share = pictures as f64 / video.pictures.len() as f64;
    Ok(estimate(&tried, share, took, video.bytes(), size))
}

/// The bytes a piece comes out with.
async fn one(
    config: &Config,
    engine: &Engine,
    dir: &Path,
    video: &Video,
    piece: Piece,
) -> Result<u64, Refusal> {
    let done = engine
        .shrink(dir, (IN, OUT), video, Some(piece), u64::MAX)
        .await;
    let done = match done {
        Ok(()) => engine.play(dir, OUT, video).await,
        failed => failed,
    };
    if let Err(failure) = done {
        return Err(match failure {
            Failure::TooLarge => Stays::LittleToGain.into(),
            Failure::Broken(why) => Refusal::Broken(why),
        });
    }
    let made = probe(config, dir, OUT).await?;
    Ok(made.packets.iter().map(|it| it.bytes).sum())
}

/// Where to look: evenly over the video, each from a picture where playing can begin. A short video
/// is one piece.
fn pieces(video: &Video) -> Vec<Piece> {
    let pictures = &video.pictures;
    if pictures.len() <= PIECES * PICTURES {
        return vec![Piece {
            from: pictures[0].at,
            pictures: pictures.len(),
        }];
    }
    let last = pictures.len() - PICTURES;
    let mut begins: Vec<usize> = (0..PIECES)
        .map(|n| last * (2 * n + 1) / (2 * PIECES))
        .filter_map(|wanted| pictures[..=wanted].iter().rposition(|it| it.is_key))
        .collect();
    begins.dedup();
    let piece = |at: usize| Piece {
        from: pictures[at].at,
        pictures: PICTURES,
    };
    begins.into_iter().map(piece).collect()
}

/// The bytes the same pictures have now.
fn before(video: &Video, piece: Piece) -> u64 {
    let from = video.pictures.iter().skip_while(|it| it.at < piece.from);
    from.take(piece.pictures).map(|it: &Packet| it.bytes).sum()
}

/// From the `(after, before)` of each piece, which together are `share` of the video and `took` so
/// long. `bytes` is the video without its sound, and `size` the whole file.
fn estimate(tried: &[(u64, u64)], share: f64, took: Duration, bytes: u64, size: u64) -> Estimate {
    let sum = |of: fn(&(u64, u64)) -> u64| tried.iter().map(of).sum::<u64>().max(1) as f64;
    let left = sum(|it| it.0) / sum(|it| it.1);
    let off = match tried.len() {
        1 if share >= 1.0 => 0.0,
        1 => ONE_PIECE_OFF * left,
        count => {
            let each = tried.iter().map(|it| it.0 as f64 / it.1.max(1) as f64);
            let spread: f64 = each.map(|it| (it - left).powi(2)).sum();
            let off = (spread / (count - 1) as f64 / count as f64).sqrt();
            off.max(AT_LEAST_OFF * left)
        }
    };
    let bytes = bytes as f64;
    let whole = took.as_secs_f64() / share;
    let after = size as f64 - bytes * (1.0 - left);
    let most = rules::most_bytes(size) as f64;
    // A result that grows past what is used is given up there.
    let (saves, off, whole) = match after <= most {
        true => (bytes * (1.0 - left), off * bytes, whole),
        false => (0.0, 0.0, whole * most / after),
    };
    Estimate {
        saves: saves as u64,
        error: off as u64,
        millis: (whole * 1000.0) as u64,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn video(seconds: usize, whole_every: usize) -> Video {
        let packet = |n| Packet {
            stream: 0,
            at: n as f64 / 60.0,
            bytes: 100,
            is_key: n % whole_every == 0,
        };
        Video {
            width: 1920,
            height: 1080,
            clock: 15360,
            lasts: (None, None),
            pictures: (0..seconds * 60).map(packet).collect(),
            sounds: Vec::new(),
        }
    }

    const MINUTE: Duration = Duration::from_secs(60);

    #[test]
    fn a_short_video_is_tried_whole() {
        let short = video(12, 250);
        let [piece] = pieces(&short)[..] else {
            panic!("one piece");
        };
        assert_eq!(piece.pictures, 720);
        assert_eq!(before(&short, piece), 72_000);
    }

    #[test]
    fn a_long_one_in_three_places_where_playing_can_begin() {
        let found = pieces(&video(600, 120));
        assert_eq!(found.len(), 3);
        assert!(found.iter().all(|it| it.from % 2.0 == 0.0), "{found:?}");
        let middle = found[1].from;
        assert!((290.0..310.0).contains(&middle), "{found:?}");
        assert_eq!(pieces(&video(600, 1_000_000)).len(), 1, "one whole picture");
    }

    #[test]
    fn what_a_whole_try_says_is_no_guess() {
        let said = estimate(&[(400, 1000)], 1.0, MINUTE, 10_000, 11_000);
        let whole = Estimate {
            saves: 6000,
            error: 0,
            millis: 60_000,
        };
        assert_eq!(said, whole);
    }

    #[test]
    fn pieces_that_differ_make_it_less_sure() {
        let alike = estimate(&[(400, 1000); 3], 0.1, MINUTE, 10_000, 10_000);
        assert_eq!(
            (alike.saves, alike.error, alike.millis),
            (6000, 200, 600_000)
        );
        let pieces = [(200, 1000), (400, 1000), (600, 1000)];
        let mixed = estimate(&pieces, 0.1, MINUTE, 10_000, 10_000);
        assert_eq!((mixed.saves, mixed.error), (6000, 1154));
    }

    #[test]
    fn less_than_a_quarter_counts_as_nothing_and_ends_early() {
        let said = estimate(&[(1500, 1000)], 0.5, MINUTE, 10_000, 10_000);
        assert_eq!((said.saves, said.error, said.millis), (0, 0, 60_000));
    }
}
