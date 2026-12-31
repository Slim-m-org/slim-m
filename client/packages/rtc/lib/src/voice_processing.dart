// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which of libwebrtc's own microphone filters are on, for the desktop capture.
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:livekit_client/livekit_client.dart' as lk;

/// Whether [platform] can turn libwebrtc's noise suppression off and keep the
/// echo cancellation it had. Apple's voice processing is one unit, so libwebrtc
/// answers "no suppression" there by dropping its echo cancellation too.
/// Android's own suppressor would go with it, which nobody has tried on a phone.
bool suppressionStandsAlone(lk.PlatformType platform) => switch (platform) {
      lk.PlatformType.iOS ||
      lk.PlatformType.macOS ||
      lk.PlatformType.android =>
        false,
      _ => true,
    };

@immutable
class VoiceProcessing {
  const VoiceProcessing({
    this.echoCancellation = true,
    this.autoGainControl = true,
    this.noiseSuppression = true,
  });

  const VoiceProcessing.none()
      : echoCancellation = false,
        autoGainControl = false,
        noiseSuppression = false;

  final bool echoCancellation;
  final bool autoGainControl;
  final bool noiseSuppression;

  VoiceProcessing copyWith({
    bool? echoCancellation,
    bool? autoGainControl,
    bool? noiseSuppression,
  }) =>
      VoiceProcessing(
        echoCancellation: echoCancellation ?? this.echoCancellation,
        autoGainControl: autoGainControl ?? this.autoGainControl,
        noiseSuppression: noiseSuppression ?? this.noiseSuppression,
      );

  /// For the `voice-ns:` log lines.
  String get summary => 'webrtc_ns=${_on(noiseSuppression)} '
      'aec=${_on(echoCancellation)} agc=${_on(autoGainControl)}';

  static String _on(bool value) => value ? 'on' : 'off';

  @override
  bool operator ==(Object other) =>
      other is VoiceProcessing &&
      other.echoCancellation == echoCancellation &&
      other.autoGainControl == autoGainControl &&
      other.noiseSuppression == noiseSuppression;

  @override
  int get hashCode =>
      Object.hash(echoCancellation, autoGainControl, noiseSuppression);
}
