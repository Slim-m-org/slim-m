// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Runs recordings through the shipped cutter and engine, one phrase at a time, and writes what came out and what it cost.
//!
//! `bench <model> <threads> <manifest.json> <out.jsonl> [cuts dir]`, where the model is a whisper file, `none`,
//! or `<parakeet folder>,<silero file>`; docs/research/listener-benchmark-2026-12-24.md says how to use it.

use std::io::Write;
use std::path::{Path, PathBuf};
use std::time::Instant;

use slimm_listener::endpoint::{SAMPLE_RATE, Utterance};
use slimm_listener::parakeet::ParakeetTranscriber;
use slimm_listener::stt::Transcriber;
use slimm_listener::voice::Cutter;
use slimm_listener::whisper::WhisperTranscriber;
use whisper_rs::{WhisperContext, WhisperContextParameters};

const FRAME: usize = SAMPLE_RATE / 100;
/// The kernel counts process time in hundredths of a second on every platform this runs on.
const TICKS: f64 = 100.0;

fn read_wav(path: &Path) -> Vec<i16> {
    let bytes = std::fs::read(path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
    bytes[44..]
        .chunks_exact(2)
        .map(|b| i16::from_le_bytes([b[0], b[1]]))
        .collect()
}

fn write_wav(path: &Path, pcm: &[i16]) {
    let bytes = u32::try_from(pcm.len() * 2).unwrap();
    let rate = u32::try_from(SAMPLE_RATE).unwrap();
    let mut out = Vec::with_capacity(44 + pcm.len() * 2);
    out.extend(b"RIFF");
    out.extend((36 + bytes).to_le_bytes());
    out.extend(b"WAVEfmt ");
    out.extend(16_u32.to_le_bytes());
    out.extend([1, 0, 1, 0]);
    out.extend(rate.to_le_bytes());
    out.extend((rate * 2).to_le_bytes());
    out.extend([2, 0, 16, 0]);
    out.extend(b"data");
    out.extend(bytes.to_le_bytes());
    out.extend(pcm.iter().flat_map(|s| s.to_le_bytes()));
    std::fs::write(path, out).unwrap();
}

/// Processor seconds of every thread of this process so far.
fn cpu_seconds() -> f64 {
    let stat = std::fs::read_to_string("/proc/self/stat").unwrap();
    let after = &stat[stat.rfind(')').unwrap() + 2..];
    let fields: Vec<&str> = after.split(' ').collect();
    (fields[11].parse::<f64>().unwrap() + fields[12].parse::<f64>().unwrap()) / TICKS
}

fn peak_rss_mb() -> u64 {
    let status = std::fs::read_to_string("/proc/self/status").unwrap();
    let line = status.lines().find(|l| l.starts_with("VmHWM:")).unwrap();
    line.split_whitespace()
        .nth(1)
        .unwrap()
        .parse::<u64>()
        .unwrap()
        / 1024
}

fn cut(pcm: &[i16], prime_ms: usize, cutter: &Cutter) -> Vec<Utterance> {
    // A call's noise floor is learnt long before anyone speaks; the clip's own lead-in stands in for it.
    let lead_in = &pcm[..(prime_ms * SAMPLE_RATE / 1000).min(pcm.len())];
    let rounds = 120_000 / prime_ms.max(1) * usize::from(prime_ms > 0);
    let mut endpoint = cutter.endpointer(-i64::try_from(rounds * prime_ms).unwrap());
    for _ in 0..rounds {
        endpoint.push(lead_in);
    }
    let mut found: Vec<Utterance> = pcm.chunks(FRAME).flat_map(|c| endpoint.push(c)).collect();
    found.extend(endpoint.finish());
    found.into_iter().filter_map(within_clip).collect()
}

/// Drops what the warm-up said before the clip began.
fn within_clip(mut utterance: Utterance) -> Option<Utterance> {
    let before = usize::try_from(-utterance.start_ms).unwrap_or(0) * SAMPLE_RATE / 1000;
    if before >= utterance.pcm.len() {
        return None;
    }
    utterance.pcm.drain(..before);
    utterance.start_ms = utterance.start_ms.max(0);
    Some(utterance)
}

/// The parts of one phrase, timed apart: setting up a state, the spectrogram and the encoder; the rest is the decoder.
fn phases(model: &str, threads: usize, pcm: &[i16]) {
    let context = WhisperContext::new_with_params(model, WhisperContextParameters::default())
        .expect("the model loads");
    let mut audio = vec![0.0_f32; pcm.len()];
    whisper_rs::convert_integer_to_float_audio(pcm, &mut audio).unwrap();
    for _ in 0..5 {
        let mut last = (Instant::now(), cpu_seconds());
        let mut lap = |name: &str| {
            let now = (Instant::now(), cpu_seconds());
            let wall = (now.0 - last.0).as_secs_f64();
            eprintln!("phase {name}: {wall:.3} s, {:.2} cpu s", now.1 - last.1);
            last = now;
        };
        let mut state = context.create_state().unwrap();
        lap("state");
        state.pcm_to_mel(&audio, threads).unwrap();
        lap("mel");
        state.encode(0, threads).unwrap();
        lap("encode");
        drop(state);
        lap("free");
    }
}

fn load(model: &str, threads: usize) -> (Option<Box<dyn Transcriber>>, Cutter) {
    if let Some((folder, detector)) = model.split_once(',') {
        let engine = ParakeetTranscriber::load(Path::new(folder)).unwrap();
        return (Some(Box::new(engine)), Cutter::Silero(detector.into()));
    }
    let whisper = (model != "none").then(|| {
        let engine = WhisperTranscriber::load(Path::new(model)).unwrap();
        Box::new(engine.with_threads(threads)) as Box<dyn Transcriber>
    });
    (whisper, Cutter::Loudness)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let [model, threads, manifest, out, cuts @ ..] = args.as_slice() else {
        panic!("bench <model> <threads> <manifest.json> <out.jsonl> [cuts dir]");
    };
    let threads: usize = threads.parse().unwrap();
    let manifest = PathBuf::from(manifest);
    let dir = manifest.parent().unwrap();
    let clips: Vec<serde_json::Value> =
        serde_json::from_slice(&std::fs::read(&manifest).unwrap()).unwrap();
    if out == "phases" {
        let pcm = read_wav(&dir.join(clips[0]["file"].as_str().unwrap()));
        return phases(model, threads, &pcm[..pcm.len().min(5 * SAMPLE_RATE)]);
    }
    let (engine, cutter) = load(model, threads);
    let mut out = std::fs::File::create(out).unwrap();
    for clip in clips {
        let file = clip["file"].as_str().unwrap();
        let pcm = read_wav(&dir.join(file));
        let prime = usize::try_from(clip["prime_ms"].as_u64().unwrap_or(0)).unwrap();
        for (n, utterance) in cut(&pcm, prime, &cutter).into_iter().enumerate() {
            if let Some(cuts) = cuts.first() {
                let name = format!("{}.{n}.wav", file.replace('/', "_"));
                write_wav(&Path::new(cuts).join(name), &utterance.pcm);
            }
            let (wall, cpu) = (Instant::now(), cpu_seconds());
            let text = engine.as_ref().map_or_else(String::new, |engine| {
                engine.transcribe(&utterance.pcm, Some("en")).unwrap().text
            });
            let row = serde_json::json!({
                "file": file, "n": n, "text": text,
                "start_ms": utterance.start_ms, "end_ms": utterance.end_ms,
                "voiced_end_ms": utterance.voiced_end_ms,
                "wall_s": wall.elapsed().as_secs_f64(), "cpu_s": cpu_seconds() - cpu,
            });
            writeln!(out, "{row}").unwrap();
        }
    }
    eprintln!("peak {} MB", peak_rss_mb());
}
