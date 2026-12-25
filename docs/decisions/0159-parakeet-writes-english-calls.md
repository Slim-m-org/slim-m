<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# 0159 - Parakeet writes down English calls, whisper everything else

Status: proposed
Date: 2026-12-24

## Context

Whisper computes 30 s of sound for every phrase, so a lively call took five to six cores, and under a cap it lost most phrases.
The measurements are in [the benchmark](../research/listener-benchmark-2026-12-24.md).

## Decision

- `LISTENER_ENGINE` is `auto`, `parakeet` or `whisper`.
- `auto` takes Parakeet when `WHISPER_LANGUAGE` is `en` and whisper otherwise, because Parakeet unified knows English only.
- With Parakeet, the Silero voice detector cuts the phrases instead of loudness.
- The model leaves memory ten minutes after the last call or voice message (`LISTENER_RELEASE_MINUTES`, 0 keeps it) and loads again when a call starts.
- Whisper stays for one release as the way back: `LISTENER_ENGINE=whisper`.
- Kick and timeout by voice still only offer people to choose from; names that sound alike are offered last.

## Licence

The model is under the NVIDIA Open Model License, which allows commercial use and redistribution.
The image downloads it from a pinned commit and checks every file; the agreement and the required notice are in `/usr/share/licenses/slimm-listener/` and are copied beside the model.
Whoever runs the listener accepts that agreement by using the model.

## Consequences

- A server that already set `WHISPER_LANGUAGE=en` moves to Parakeet with its next image and downloads 663 MB once.
- When Parakeet cannot be fetched, the listener starts with whisper and says so, because captions from the older engine are better than none.
- sherpa-onnx is linked as a shared library, because its static build crashes beside libwebrtc.
- The image is published for amd64 only, as before.
