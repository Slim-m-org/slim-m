// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Utterance detection on one person's 16 kHz mono stream.
//!
//! 20 ms frames. What is speech is up to a [`SpeechGate`]; the default is
//! loudness, whose threshold follows the stream's own noise floor, so a noisy
//! room and a quiet one both work. 600 ms of silence ends an utterance; one too
//! short is dropped; one longer than 15 s is cut and the rest becomes the next
//! utterance. PCM is held in memory only.

use std::collections::VecDeque;

use crate::voice::SpeechGate;

pub const SAMPLE_RATE: usize = 16_000;
const FRAME_SAMPLES: usize = SAMPLE_RATE / 50;
const FRAME_MS: i64 = 20;
const END_SILENCE_MS: i64 = 600;
const MIN_UTTERANCE_MS: i64 = 400;
pub const MAX_UTTERANCE_MS: i64 = 15_000;
/// How far the delivered audio may trail the clock before the timeline is re-anchored.
const RESYNC_GAP_MS: i64 = 500;
/// How far delivered audio may run ahead of the clock before an earlier re-anchor is undone.
const CATCH_UP_GAP_MS: i64 = 100;
/// Audio kept from before the first loud frame, so a word is not clipped.
const PRE_ROLL_FRAMES: usize = 5;
/// Speech must be this many times the noise floor.
const THRESHOLD_RATIO: f32 = 3.0;
/// The quietest threshold, so digital silence does not make every click speech.
const MIN_THRESHOLD: f32 = 150.0;
const MIN_FLOOR: f32 = 20.0;
/// How much of the floor survives a frame louder than it: a time constant of about 40 s.
const FLOOR_RISE_KEEP: f32 = 0.9995;

/// Speech between two silences.
#[derive(Debug, Clone, PartialEq)]
pub struct Utterance {
    pub start_ms: i64,
    /// The end of the PCM span, trailing silence included.
    pub end_ms: i64,
    /// The end of the last loud frame, which is what a person was heard until.
    pub voiced_end_ms: i64,
    pub pcm: Vec<i16>,
}

impl Utterance {
    pub fn duration_ms(&self) -> i64 {
        self.end_ms - self.start_ms
    }
}

pub struct Endpointer {
    /// When the first sample arrived, in milliseconds since the session started.
    origin_ms: i64,
    /// How far re-anchoring has moved the origin and nothing has taken back yet.
    advanced_ms: i64,
    pending: Vec<i16>,
    frames_seen: i64,
    gate: Box<dyn SpeechGate>,
    pre_roll: VecDeque<Vec<i16>>,
    active: Option<Active>,
    too_short: u32,
}

struct Active {
    start_frame: i64,
    /// Pre-roll frames, which are not speech.
    lead: i64,
    pcm: Vec<i16>,
    quiet_frames: i64,
}

/// Louder than the stream's own noise floor.
struct Loudness {
    floor: f32,
}

impl Loudness {
    /// Falls to quiet fast and rises slowly, so a room that gets noisier is
    /// learned within seconds and a long stretch of speech barely moves it.
    fn follow_floor(&mut self, level: f32) {
        let keep = if level < self.floor {
            0.9
        } else {
            FLOOR_RISE_KEEP
        };
        self.floor = (self.floor * keep + level * (1.0 - keep)).max(MIN_FLOOR);
    }
}

impl SpeechGate for Loudness {
    fn is_speech(&mut self, frame: &[i16]) -> bool {
        let level = rms(frame);
        let loud = level > (self.floor * THRESHOLD_RATIO).max(MIN_THRESHOLD);
        self.follow_floor(level);
        loud
    }

    fn pre_roll_frames(&self) -> usize {
        PRE_ROLL_FRAMES
    }

    fn min_utterance_ms(&self) -> i64 {
        MIN_UTTERANCE_MS
    }
}

impl Endpointer {
    /// Cuts by loudness.
    pub fn new(origin_ms: i64) -> Self {
        Self::with_gate(origin_ms, Box::new(Loudness { floor: 100.0 }))
    }

    pub fn with_gate(origin_ms: i64, gate: Box<dyn SpeechGate>) -> Self {
        Self {
            origin_ms,
            advanced_ms: 0,
            pending: Vec::new(),
            frames_seen: 0,
            gate,
            pre_roll: VecDeque::new(),
            active: None,
            too_short: 0,
        }
    }

    /// How many bursts were dropped as too short, so a log can tell clipped speech from silence.
    pub fn too_short(&self) -> u32 {
        self.too_short
    }

    /// Feeds samples that arrived at `now_ms`, first re-anchoring the clock if the stream fell behind real time.
    /// An utterance in progress is ended at the gap, since the audio on either side is not contiguous.
    /// A burst that follows a processing stall runs ahead of the clock, which takes the shift back.
    pub fn push_at(&mut self, samples: &[i16], now_ms: i64) -> Vec<Utterance> {
        let delivered = self.frames_seen * FRAME_MS + self.pending_ms();
        let behind = now_ms - self.origin_ms - delivered - samples_ms(samples.len());
        let mut done = Vec::new();
        if behind > RESYNC_GAP_MS {
            done.extend(self.finish());
            self.pending.clear();
            self.pre_roll.clear();
            self.origin_ms += behind;
            self.advanced_ms += behind;
        } else if -behind > CATCH_UP_GAP_MS {
            let undo = (-behind).min(self.advanced_ms);
            self.origin_ms -= undo;
            self.advanced_ms -= undo;
        }
        done.extend(self.push(samples));
        done
    }

    fn pending_ms(&self) -> i64 {
        samples_ms(self.pending.len())
    }

    /// Feeds samples and returns the utterances that ended in them.
    pub fn push(&mut self, samples: &[i16]) -> Vec<Utterance> {
        self.pending.extend_from_slice(samples);
        let mut done = Vec::new();
        while self.pending.len() >= FRAME_SAMPLES {
            let frame: Vec<i16> = self.pending.drain(..FRAME_SAMPLES).collect();
            if let Some(utterance) = self.frame(frame) {
                done.push(utterance);
            }
        }
        done
    }

    /// Ends whatever is in progress, for a speaker who left or stopped.
    pub fn finish(&mut self) -> Option<Utterance> {
        let active = self.active.take()?;
        self.close(active)
    }

    fn frame(&mut self, frame: Vec<i16>) -> Option<Utterance> {
        let loud = self.gate.is_speech(&frame);
        let index = self.frames_seen;
        self.frames_seen += 1;
        let Some(mut active) = self.active.take() else {
            if loud {
                self.begin(index, frame);
            } else {
                self.pre_roll.push_back(frame);
                if self.pre_roll.len() > self.gate.pre_roll_frames() {
                    self.pre_roll.pop_front();
                }
            }
            return None;
        };
        active.pcm.extend_from_slice(&frame);
        active.quiet_frames = if loud { 0 } else { active.quiet_frames + 1 };
        let length_ms = (index + 1 - active.start_frame) * FRAME_MS;
        if active.quiet_frames * FRAME_MS >= END_SILENCE_MS || length_ms >= MAX_UTTERANCE_MS {
            return self.close(active);
        }
        self.active = Some(active);
        None
    }

    fn begin(&mut self, index: i64, first: Vec<i16>) {
        let lead = self.pre_roll.len() as i64;
        let mut pcm: Vec<i16> = self.pre_roll.drain(..).flatten().collect();
        pcm.extend_from_slice(&first);
        self.active = Some(Active {
            start_frame: index - lead,
            lead,
            pcm,
            quiet_frames: 0,
        });
    }

    fn close(&mut self, active: Active) -> Option<Utterance> {
        let frames = (active.pcm.len() / FRAME_SAMPLES) as i64;
        let spoken_ms = (frames - active.quiet_frames - active.lead) * FRAME_MS;
        if spoken_ms < self.gate.min_utterance_ms() {
            self.too_short = self.too_short.saturating_add(1);
            return None;
        }
        let start_ms = self.origin_ms + active.start_frame * FRAME_MS;
        Some(Utterance {
            start_ms,
            end_ms: start_ms + frames * FRAME_MS,
            voiced_end_ms: start_ms + (frames - active.quiet_frames) * FRAME_MS,
            pcm: active.pcm,
        })
    }
}

fn samples_ms(samples: usize) -> i64 {
    (samples * 1000 / SAMPLE_RATE) as i64
}

fn rms(frame: &[i16]) -> f32 {
    let sum: f64 = frame.iter().map(|s| f64::from(*s) * f64::from(*s)).sum();
    (sum / frame.len().max(1) as f64).sqrt() as f32
}

#[cfg(test)]
mod tests;
