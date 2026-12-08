// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Speaker or earpiece on a phone that has no output picker.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'voice_audio_session.dart';

/// Where LiveKit's process-wide audio manager is reached, so tests can stand in.
typedef SpeakerApply = Future<void> Function(bool preferred);

/// The loudspeaker-versus-earpiece choice. Android lists real outputs in its
/// picker; iOS lists none, so this is the one routing control it has.
class SpeakerRoute {
  SpeakerRoute({bool? supported, bool? switchable, SpeakerApply? apply})
      : _supported = supported,
        _switchable = switchable,
        _apply = apply ?? _applyToLiveKit;

  final bool? _supported;
  final bool? _switchable;
  final SpeakerApply _apply;

  /// Capability, not shape: true where the platform can switch speakerphone
  /// yet AudioDeviceSwitching.supportsOutputSelection offers no picker.
  bool get supported =>
      _supported ??
      (lk.AudioManager.instance.canSwitchSpeakerphone &&
          lk.lkPlatformIs(lk.PlatformType.iOS));

  /// Whether the platform can switch speakerphone at all, picker or not.
  bool get switchable =>
      _switchable ?? lk.AudioManager.instance.canSwitchSpeakerphone;

  /// [preferred] chooses the loudspeaker; a connected headset still wins.
  Future<void> set(bool preferred) async {
    if (supported) await _apply(preferred);
  }

  /// The lock-screen speaker button: switches on any phone, since it has no picker to defer to.
  Future<void> setFromCallControls(bool preferred) async {
    if (switchable) await _apply(preferred);
  }

  static Future<void> _applyToLiveKit(bool preferred) async {
    await lk.AudioManager.instance.setSpeakerOutputPreferred(preferred);
    await VoiceAudioSession.speakerChanged();
  }
}
