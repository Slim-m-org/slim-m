# Listener benchmark: what speech recognition costs, and what it gets right (2026-12-24)

The owner asked for proof that transcription uses six cores, and for it to get lighter without getting worse.
This note holds the measurements behind decision 0159.

## Short answer

- Six cores is true in lively calls and false as an average: prod averaged 1.3 cores over all call time and 2.0 to 2.6 in lively calls.
- Nearly all of it is whisper's encoder. It computes a fixed 30 s window for every phrase, so "yes" costs as much as a long sentence.
- NVIDIA's Parakeet unified model with a voice detector, as built into the listener, makes 4.0% word errors where small.en makes 8.6%, for about 1/22 of the processor time per phrase.

## Prod, read only

The container's cgroup and log since 2026-12-22 10:48 UTC, counting phrases and never reading text:

- 109,287 processor seconds, 8,933 phrases, all inside calls, 12.2 s per phrase; near zero outside calls.
- 11% of the phrases gave no words.
- Phrases per call minute: median 11, p90 19, highest 32. From phrase starts and the mean cost, about 70 minutes needed four cores or more and 13 needed five or more.

## Today's engine in simulated calls

The shipped image and prod's settings (small.en, 2 workers of 4 threads) on the prod host, on six cores of its own, 150 s per call.
Delay runs from the end of speech to the caption's arrival.

| call | cores mean / peak | captions / phrases cut | delay p50 / p95 |
|---|---|---|---|
| 5 people, silent | 0.03 / 0.06 | 0 / 0 | - |
| 1 person | 1.26 / 4.04 | 20 / 18 | 3.2 / 3.4 s |
| 2 in turn | 1.60 / 5.90 | 24 / 22 | 3.2 / 5.4 s |
| 5 in turn | 1.88 / 5.79 | 27 / 24 | 3.2 / 5.9 s |
| 10 in turn | 1.80 / 5.55 | 26 / 25 | 3.2 / 5.6 s |
| 2 at once | 4.61 / 5.90 | 44 / 43 | 7.4 / 12.9 s |
| 5 at once | 5.54 / 5.80 | 53 / 109 | 13.9 / 20.2 s |
| 10 at once | 5.34 / 5.61 | 54 / 243 | 9.7 / 17.6 s |
| meeting, 4 people | 5.34 / 5.85 | 32 / 63 | 16.9 / 24.7 s |
| meeting, 5 people | 5.48 / 5.80 | 30 / 64 | 18.8 / 28.4 s |
| 5 people, music | 3.20 / 5.77 | 0 / 44 | - |
| 5 people, game | 3.27 / 5.84 | 3 / 37 | 6.1 / 17.0 s |
| 5 people, room noise | 0.68 / 4.26 | 0 / 2 | - |
| 5 in turn, cap of 3 cores | 2.12 / 3.06 | 27 / 24 | 6.3 / 12.1 s |
| meeting, 4 people, cap of 3 cores | 2.95 / 3.12 | 13 / 63 | 41.1 / 56.2 s |

"In turn" and "at once" are LibriSpeech sentences; the meetings are AMI's personal microphones.
The last two rows use prod's cap of three cores since 2026-12-23: the backlog drops the oldest speech, so 13 of 63 phrases arrived, 41 s late.
Five people with music or a game behind them use over three cores for almost no words, because the endpointer cuts by loudness.

Where the time goes, per phrase on one thread: encoder 8.6 s, state set-up 0.035 s, mel 0.01 s, free 0.02 s, the rest decoding.
Audio decoding was 0.5% of a meeting. Keeping one whisper state would save about 0.5%.

## Engines

One thread each, 819 clips, 211 minutes of sound with 118 minutes of speech.
"Detector" means Silero VAD cut the phrases instead of the shipped endpointer.
Commands go through the server's own parser.

The first two columns are the listener's own code; the others ran through sherpa-onnx's Python package.

| | small.en | **Parakeet unified, shipped** | parakeet-110m, detector | tdt-0.6b-v2, detector | tdt-0.6b-v3 | moonshine-base |
|---|---|---|---|---|---|---|
| word errors, all read speech | 8.6% | 4.0% | 6.5% | 4.3% | 6.1% | 13.3% |
| - quiet, clean | 2.2% | 1.0% | 1.8% | 0.7% | 2.0% | 2.3% |
| - with noise | 6.0% | 2.6% | 6.3% | 3.4% | 5.9% | 12.3% |
| - soft voice | 4.1% | 1.2% | 2.5% | 1.8% | 4.9% | 6.2% |
| - hard recordings | 8.4% | 4.3% | 6.4% | 4.9% | 5.2% | 9.0% |
| - hard with noise | 21.7% | 9.5% | 14.7% | 9.8% | 11.5% | 33.2% |
| - accents | 4.8% | 3.4% | 4.9% | 3.3% | 4.1% | 7.7% |
| meeting, own words missed or wrong | 25.6% | 14.4% | 20.8% | 16.9% | 19.5% | 24.8% |
| processor seconds per phrase | 10.2 | 0.46 | 0.11 | 0.47 | 0.42 | 0.13 |
| engine time p50 / p95, s | 11.4 / 13.7 | 0.34 / 1.31 | 0.09 / 0.38 | 0.35 / 1.37 | 0.32 / 1.13 | 0.09 / 0.38 |
| words written for 12 min of noise | 6 | 1 | 0 | 1 | 9 | 0 |

Through the server's parser, before and after its change of the same day (the phrase as one word, names by sound):

| | small.en, old parser | small.en, new parser | Parakeet unified, new parser |
|---|---|---|---|
| commands heard: clean | 67 of 72 | 70 | 69 |
| - music behind | 63 of 72 | 69 | 69 |
| - game behind | 59 of 72 | 64 | 61 |
| - room noise behind | 54 of 72 | 54 | 61 |
| kick or timeout understood | 39 of 52 | 46 | 48 |
| the right person offered | 27 of 52 | 35 | 46 |
| only wrong people offered | not counted | 1 | 0 |
| commands acted on in 407 recordings without one | 0 | 0 | 0 |

Cost without contention, read clips only, one engine at a time:

| | processor s per phrase | time p50 / p95, s |
|---|---|---|
| small.en, 4 threads (prod) | 13.4 | 3.86 / 4.79 |
| Parakeet unified, 1 thread | 0.55 | 0.46 / 1.34 |
| parakeet-110m, 1 thread | 0.14 | 0.11 / 0.35 |

- Meeting: a headset also hears the neighbours, so extra words say little.
- parakeet-unified-streaming (560 ms) needed 2.6 times real time and was dropped; nemotron-streaming 0.31 times and was only run on part of the clips.
- Name hints (beam search) on parakeet-tdt-0.6b-v2 gained 4 names of 52 at score 2 and lost commands in noise.
- Live captions by decoding the phrase so far every second: 7.5 processor seconds per spoken minute with the 110M model, 28.8 with unified. First words after 1 s of speech.

Limits of this test: read English, synthetic voices for the commands and names, UK and Irish accents only, one host.
The parser's spelling list was tuned on whisper, which favours whisper.

## The listener with Parakeet, same calls

The finished image, two workers, on the same six cores; the same phrases count for both, those with words in an offline run.

| call | small.en: cores mean / peak | captioned | delay p50 / p95 | Parakeet: cores mean / peak | captioned | delay p50 / p95 |
|---|---|---|---|---|---|---|
| meeting, 5 people | 5.48 / 5.80 | 75% of 40 | 18.9 / 28.5 s | 0.13 / 1.12 | 95% | 0.9 / 1.3 s |
| meeting, 4 people | 5.34 / 5.85 | 78% of 40 | 17.0 / 24.8 s | 0.13 / 1.27 | 95% | 0.9 / 1.3 s |
| 5 at once | 5.54 / 5.80 | 50% of 106 | 14.0 / 20.3 s | 0.43 / 1.69 | 100% | 1.1 / 1.8 s |
| 5 in turn | 1.88 / 5.79 | 100% of 19 | 3.3 / 6.0 s | 0.12 / 0.82 | 100% | 1.1 / 1.6 s |
| 5 people, silent | 0.03 / 0.06 | - | - | 0.04 / 0.07 | - | - |
| 5 people, music | 3.20 / 5.77 | - | - | 0.05 / 0.46 | - | - |
| 5 people, game | 3.27 / 5.84 | - | - | 0.05 / 0.33 | - | - |

The phrases that count are the ones Parakeet's own offline run wrote words for, which favours Parakeet.
A reviewer therefore repeated the four person meeting on the same host the same day, one run each, and also counted words against AMI's own transcript:

| engine | cores mean / peak | captioned, by the list above | words of the transcript written | delay p50 / p95 |
|---|---|---|---|---|
| small.en | 4.77 / 5.92 | 75% | 53% | 13.8 / 20.6 s |
| Parakeet | 0.13 / 1.11 | 95% | 75% | 0.9 / 1.3 s |

The transcript count covers about 250 words and matches them in order, so take it as a rough figure.

Every other row is one run.
The silent, music and game rows are from the build before the second try below; the others are from the final one.
The four phrases missed in the meetings were single words.
With the cap of three cores, small.en captioned 28% of the four person meeting, 40.8 s late (p95 55.9 s).

Memory of the container: 689 MB once the model is loaded, up to 1,009 MB in these calls, 74 MB after the model was let go of; loading it again takes about 2.5 s, when a call starts.
Each further long phrase decoded at the same time adds about 160 MB.
Parakeet now and then writes nothing for clear speech, up to seven seconds of it.
A second try with silence around the phrase and a blank penalty of 1.0 took the empty results from 35 to 9 of 1,474 phrases without a word more in noise.

## Microsoft Teams

Microsoft publishes no caption delay or error rate that we found, and Teams was not tested here.
One outside benchmark (disabilityworld.org, 22 May 2026, no named author) gives Teams a median delay of about 1.4 s and 9.6% word errors on scripted sessions with a custom word list.
Those clips are not ours, so the error rates do not compare directly.
Targets: first words within 1 s, final text within 2 s of the end of speech (p95), and errors near the best open models.

## Linking

sherpa-onnx 2.0.4 linked statically beside LiveKit's libwebrtc builds without a warning and crashes when it loads a model, because both carry their own copies of the same C++ code.
The shared library build works.

## Licences

| part | licence |
|---|---|
| parakeet-tdt-0.6b-v2, v3, parakeet-tdt_ctc-110m | CC BY 4.0, attribution |
| parakeet-unified-en-0.6b, nemotron-speech-streaming | NVIDIA Open Model License: commercial use allowed, ship the agreement and a notice |
| Moonshine (English), Silero VAD, whisper | MIT |
| sherpa-onnx | Apache-2.0 |

The clips are not in the repository; `sources.json` lists each source with licence and attribution.

## Running it

```bash
cd scripts/listener-bench
python3 fetch.py <sources>
PIPER_BIN=<piper> PIPER_VOICES=<name>=<voice.onnx>,... python3 corpus.py <sources> <corpus>
(cd ../../crates/slimm-listener && cargo run --release --no-default-features --features parakeet,whisper --example bench -- \
  <whisper file | none | parakeet folder,silero file> <threads> <corpus>/manifest.json <out.jsonl> [cuts])
python3 cut.py <silero_vad.onnx> <corpus>/manifest.json <phrases.jsonl> <cuts>
python3 engine.py nemo <model dir> 1 <phrases.jsonl> <cuts> <out.jsonl>
python3 score.py <corpus>/manifest.json <out.jsonl>...
LISTENER_BENCH_MANIFEST=<corpus>/manifest.json LISTENER_BENCH_RESULTS=<out.jsonl> \
  cargo test -p slimm-server --lib score_the_listener_benchmark -- --nocapture
```

`scenes.py` builds the calls, `call.py` plays one against a listener, `cores.py` samples a container, `delay.py` gives the delays.
It needs numpy, jiwer, whisper-normalizer, sherpa-onnx and livekit from PyPI, and ffmpeg.
