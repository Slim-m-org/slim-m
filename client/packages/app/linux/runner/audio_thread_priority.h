// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef FLUTTER_AUDIO_THREAD_PRIORITY_H_
#define FLUTTER_AUDIO_THREAD_PRIORITY_H_

/// Says whether a call is running. During one, the call's audio threads are
/// scheduled ahead of ordinary work through the realtime portal, or rtkit outside
/// it; after it they go back. A desktop that refuses gets one log line and is
/// asked again a few times, and at the next call. Nothing is asked between calls.
void audio_thread_priority_call(bool in_call);

#endif  // FLUTTER_AUDIO_THREAD_PRIORITY_H_
