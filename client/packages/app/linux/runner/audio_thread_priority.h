// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef FLUTTER_AUDIO_THREAD_PRIORITY_H_
#define FLUTTER_AUDIO_THREAD_PRIORITY_H_

/// Watches for the call's audio threads and asks the realtime portal, or rtkit
/// outside it, to schedule them ahead of ordinary work. A desktop that refuses
/// gets one log line and nothing else changes. Safe to call more than once.
void audio_thread_priority_start();

#endif  // FLUTTER_AUDIO_THREAD_PRIORITY_H_
