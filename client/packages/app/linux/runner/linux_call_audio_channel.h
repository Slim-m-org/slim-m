// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
#ifndef FLUTTER_LINUX_CALL_AUDIO_CHANNEL_H_
#define FLUTTER_LINUX_CALL_AUDIO_CHANNEL_H_

#include <flutter_linux/flutter_linux.h>

/// The app's word that a call runs or has ended, for audio_thread_priority.h.
/// Dart's half is `call_audio_priority.dart`.
void linux_call_audio_channel_register(FlBinaryMessenger* messenger);

#endif  // FLUTTER_LINUX_CALL_AUDIO_CHANNEL_H_
