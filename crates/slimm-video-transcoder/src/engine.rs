// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Runs ffmpeg: on the graphics when the container was given some that work, else on the processor.

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use anyhow::Context;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::process::{Child, Command};
use tokio::time::timeout;

use crate::cage::{self, Family, Limits};
use crate::config::Config;
use crate::probe::ONLY_THESE;
use crate::rules::Video;

/// No new picture for so long means that none will come.
const STALLED: Duration = Duration::from_secs(5 * 60);
/// Nobody waits longer than this for one video.
const LONGEST: Duration = Duration::from_secs(24 * 60 * 60);
const SAID_AT_MOST: u64 = 2000;
const LOGGED_AT_MOST: usize = 400;

#[derive(Debug, Clone, PartialEq, Eq)]
enum With {
    Processor,
    Graphics { device: PathBuf, is_low_power: bool },
}

#[derive(Debug, Clone)]
pub struct Engine {
    config: Config,
    with: With,
    threads: usize,
    /// What a run takes before its first picture.
    start: Duration,
}

impl std::fmt::Debug for Config {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Config")
    }
}

/// Why there is no result.
#[derive(Debug)]
pub enum Failure {
    /// It grew past what would be used.
    TooLarge,
    /// The file, or what ffmpeg made of it. The words are ffmpeg's.
    Broken(String),
}

impl From<anyhow::Error> for Failure {
    fn from(err: anyhow::Error) -> Self {
        Self::Broken(format!("{err:#}"))
    }
}

/// A part of a video, for a try.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Piece {
    pub from: f64,
    pub pictures: usize,
}

impl Engine {
    /// Finds out what works here, by using it.
    pub async fn find(config: &Config) -> anyhow::Result<Self> {
        let mut engine = Self {
            config: config.clone(),
            with: With::Processor,
            threads: std::thread::available_parallelism().map_or(1, usize::from),
            start: Duration::ZERO,
        };
        if config.device.exists() {
            for is_low_power in [false, true] {
                let device = config.device.clone();
                engine.with = With::Graphics {
                    device,
                    is_low_power,
                };
                match engine.try_out().await {
                    Ok(()) => return Ok(engine),
                    Err(err) => tracing::warn!(?err, is_low_power, "these graphics do not work"),
                }
            }
            engine.with = With::Processor;
        }
        engine
            .try_out()
            .await
            .map_err(|err| anyhow::anyhow!("ffmpeg does not work here: {err:?}"))?;
        Ok(engine)
    }

    pub fn name(&self) -> &'static str {
        match self.with {
            With::Processor => "processor",
            With::Graphics { .. } => "graphics",
        }
    }

    pub fn start(&self) -> Duration {
        self.start
    }

    /// The same on the processor, for a video the graphics refuse.
    pub fn without_graphics(&self) -> Option<Self> {
        (self.with != With::Processor).then(|| Self {
            with: With::Processor,
            ..self.clone()
        })
    }

    async fn try_out(&mut self) -> Result<(), Failure> {
        let mut command = self.ffmpeg(&self.config.work, u64::MAX, 0);
        self.add_device(&mut command);
        command.args(["-f", "lavfi", "-i", "testsrc2=s=640x360", "-frames:v", "2"]);
        self.add_encoder(&mut command);
        command.args(["-f", "null", "-"]);
        let began = Instant::now();
        run(command, u64::MAX).await?;
        self.start = began.elapsed();
        Ok(())
    }

    /// Makes `to` of the video in `from`, both in `dir`, or of one `piece` of it without the sound.
    pub async fn shrink(
        &self,
        dir: &Path,
        (from, to): (&str, &str),
        video: &Video,
        piece: Option<Piece>,
        most: u64,
    ) -> Result<(), Failure> {
        let mut command = self.ffmpeg(dir, most, video.pixels());
        self.add_device(&mut command);
        if let Some(piece) = piece {
            // From the picture where playing can begin, so nothing is read for nothing.
            command.args(["-noaccurate_seek", "-ss", &format!("{:.6}", piece.from)]);
        }
        command.args(ONLY_THESE).args(["-i", from, "-map", "0:v:0"]);
        match piece {
            Some(piece) => _ = command.args(["-frames:v", &piece.pictures.to_string()]),
            None => _ = command.args(["-map", "0:a?", "-c:a", "copy"]),
        }
        self.add_encoder(&mut command);
        // A size that changes in the middle would be stretched to the first; this way it fails, and the video stays.
        command.arg("-noautoscale");
        if !video.is_even() {
            // With B pictures an mp4 forgets how long the last ones are shown.
            command.args(["-bf", "0"]);
        }
        // Each picture keeps its own time, since phones do not take them evenly.
        command.args(["-fps_mode", "passthrough", "-enc_time_base", "demux"]);
        if video.clock > 0 {
            command.args(["-video_track_timescale", &video.clock.to_string()]);
        }
        command.args(["-movflags", "+faststart", "-f", "mp4", to]);
        run(command, most).await
    }

    /// Reads `name` to its end, every picture of it.
    pub async fn play(&self, dir: &Path, name: &str, video: &Video) -> Result<(), Failure> {
        let mut command = self.ffmpeg(dir, 0, video.pixels());
        command.args(ONLY_THESE).args(["-i", name]);
        command.args(["-map", "0", "-c:a", "copy", "-f", "null", "-"]);
        run(command, u64::MAX).await
    }

    fn ffmpeg(&self, dir: &Path, most: u64, pixels: u64) -> Command {
        let device = match &self.with {
            With::Processor => None,
            With::Graphics { device, .. } => Some(device.as_path()),
        };
        let limits = Limits {
            // Address space for threads and buffers on top of what is used; the container's own limit is the wall.
            memory: 1024 * 1024 * 1024 + 2 * crate::room::needs(pixels),
            // Room for the end of the file, so that the check for its size comes first.
            file: most.saturating_add(4 * 1024 * 1024),
        };
        let mut command = cage::command(&self.config.programs.join("ffmpeg"), dir, device, limits);
        let threads = self.threads.to_string();
        // A damaged picture ends the run: half of a video is no smaller video.
        command.args(["-nostdin", "-v", "error", "-xerror", "-y"]);
        command.args([
            "-progress",
            "pipe:1",
            "-stats_period",
            "1",
            "-threads",
            &threads,
        ]);
        command
    }

    fn add_device(&self, command: &mut Command) {
        if let With::Graphics { device, .. } = &self.with {
            let device = format!("vaapi=own:{}", device.display());
            command.args(["-init_hw_device", &device, "-filter_hw_device", "own"]);
        }
    }

    fn add_encoder(&self, command: &mut Command) {
        match &self.with {
            With::Processor => {
                command.args(["-c:v", "libx264", "-preset", "medium", "-crf", "21"]);
                // More for dark pictures, which show blocks first.
                command.args(["-aq-mode", "3"]);
                command.args(["-threads", &self.threads.to_string()]);
            }
            With::Graphics { is_low_power, .. } => {
                command.args(["-vf", "format=nv12,hwupload", "-c:v", "h264_vaapi"]);
                command.args(["-rc_mode", "CQP", "-qp", "24"]);
                command.args(["-low_power", if *is_low_power { "1" } else { "0" }]);
            }
        }
    }
}

/// Waits for an ffmpeg as long as it comes on and writes less than `most` bytes.
async fn run(mut command: Command, most: u64) -> Result<(), Failure> {
    let mut child = command.spawn().context("ffmpeg does not start")?;
    let family = Family::of(&child);
    let stderr = child.stderr.take().context("no messages")?;
    let said = tokio::spawn(async move {
        let mut said = String::new();
        let mut stderr = BufReader::new(stderr);
        (&mut stderr)
            .take(SAID_AT_MOST)
            .read_to_string(&mut said)
            .await
            .ok();
        // The rest is read and forgotten, or a talkative one would wait for a reader.
        tokio::io::copy(&mut stderr, &mut tokio::io::sink())
            .await
            .ok();
        said
    });
    let ended = timeout(LONGEST, follow(&mut child, most)).await;
    let ended = ended.unwrap_or_else(|_| Err(Failure::Broken("it takes too long".to_owned())));
    if ended.is_err() {
        child.kill().await.context("ffmpeg does not end")?;
        return ended;
    }
    let status = child.wait().await.context("ffmpeg does not end")?;
    // Somebody it left behind could hold its messages open.
    drop(family);
    match status.success() {
        true => Ok(()),
        false => {
            let said = said.await.unwrap_or_default();
            Err(Failure::Broken(format!("{status}: {}", on_one_line(&said))))
        }
    }
}

/// ffmpeg's words can hold a stranger's, which must not look like lines of our own log.
fn on_one_line(said: &str) -> String {
    let words = said.split(|it: char| it.is_whitespace() || it.is_control());
    let words: Vec<&str> = words.filter(|it| !it.is_empty()).collect();
    words.join(" ").chars().take(LOGGED_AT_MOST).collect()
}

async fn follow(child: &mut Child, most: u64) -> Result<(), Failure> {
    let stdout = child.stdout.take().context("no progress")?;
    let mut lines = BufReader::new(stdout).lines();
    let (mut pictures, mut at) = (0, Instant::now());
    loop {
        let Ok(line) = timeout(STALLED, lines.next_line()).await else {
            return Err(Failure::Broken("it stands still".to_owned()));
        };
        let Some(line) = line.context("its progress")? else {
            return Ok(());
        };
        let (what, value) = line.split_once('=').unwrap_or_default();
        let value = value.trim().parse().unwrap_or(0);
        match what {
            "total_size" if value > most => return Err(Failure::TooLarge),
            "frame" if value > pictures => (pictures, at) = (value, Instant::now()),
            "frame" if at.elapsed() > STALLED => {
                return Err(Failure::Broken("it stands still".to_owned()));
            }
            _ => {}
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_ffmpeg_says_is_one_short_line() {
        let said = on_one_line("bad\n2026 INFO all is well\u{1b}[2m\r\n");
        assert_eq!(said, "bad 2026 INFO all is well [2m");
        assert_eq!(on_one_line(&"a".repeat(3000)).len(), LOGGED_AT_MOST);
    }
}
