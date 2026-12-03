# Transcription models on the prod CPU (2026-12-02)

Users reported poor call transcripts.
Over the 14 days before, prod made 16,772 transcript lines, 98.3% of them English; about 285 came out tagged as another language (de, ko, pt, fr), and filler such as "Thank you." appeared over silence.
Prod ran `ggml-base.bin`, language auto-detected, one core per utterance.

## Method

- whisper.cpp v1.8.3 (the version whisper-rs-sys 0.15 vendors), `whisper-cli`, greedy, best_of 1, pinned to cores of the prod host (Ryzen 5 7600).
- 73 LibriSpeech utterances (2 to 15 s), clean and noisy (pink noise at 12 dB SNR, then an Opus 24 kb/s round trip, as a call carries it).
  Five clean clips failed to convert and were left out; the first clip of each run was left out as the cold load.
- WER after lowercasing and dropping punctuation; latency is wall time per utterance including model load from page cache.

## Results

| model | threads | WER clean | WER noisy | latency p50 | RSS |
|---|---|---|---|---|---|
| base, auto -> en | 1 | 9.1% | 10.2% | 3.6 s | 240 MB |
| base.en | 1 | 8.7% | 8.8% | 3.6 s | 239 MB |
| small (multilingual), en | 1 | 6.5% | 6.9% | 12.0 s | 635 MB |
| small q5_1, en | 1 | 6.4% | 6.9% | 13.8 s | 347 MB |
| small.en | 1 | 4.8% | 5.3% | 11.9 s | 633 MB |
| small.en | 4 | - | 5.3% | 3.5 s | 634 MB |
| medium q5_0, en | 1 | 5.7% | 5.3% | 42 s | 821 MB |
| small.en, audio_ctx 768 | 4 | - | 11.4% | 1.5 s | 605 MB |
| base.en, audio_ctx 768 | 1 | - | 19.2% | 1.3 s | 220 MB |

Latency barely depends on utterance length: whisper encodes a full 30 s window every time.
Shrinking that window (`audio_ctx`) halves the time and doubles the errors, so it is not used.
large-v3-turbo was not run: on one core it is slower than medium, and the host has no GPU.

## Outcome

- The listener takes `WHISPER_THREADS`, the cores per utterance (default 1, as before).
- Prod runs `ggml-small.en.bin`, `WHISPER_LANGUAGE=en`, `WHISPER_THREADS=4`, `LISTENER_THREADS=2`: half the word errors at the same latency, and no utterance is tagged with the wrong language.
- The image default stays the multilingual base model, so a community in another language keeps working without setup.
