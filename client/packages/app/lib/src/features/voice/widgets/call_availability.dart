// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why the mic and camera do nothing in this call, for the dock to say.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/providers.dart' show meProvider;
import '../providers/mic_button.dart';
import '../providers/voice_flags.dart';

export '../providers/mic_button.dart' show cannotSpeakReason, timedOutReason;

const joinedMutedHint = 'Unmute to talk. This channel joins muted.';

/// Null when the token lets this member publish; otherwise the reason it cannot.
String? listenOnlyReason(WidgetRef ref, VoiceFlags voice) => listenOnlyText(
  canPublish: voice.canPublish,
  timedOutUntil: voice.canPublish
      ? null
      : ref.watch(meProvider).valueOrNull?.timedOutUntil,
);
