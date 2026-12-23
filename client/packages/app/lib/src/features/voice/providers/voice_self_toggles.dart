// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call's own mute and deafen toggles, shown at once while the transport mends.
library;

import 'dart:async';

import 'package:slimm_rtc/rtc.dart';

import 'mic_failure_advice.dart';
import 'voice_audio_devices.dart';
import 'voice_state_access.dart';

class VoiceSelfToggles {
  VoiceSelfToggles(
    this._session,
    this._access,
    this._devices,
    this._callGeneration,
  );

  final VoiceSession _session;
  final VoiceStateAccess _access;
  final VoiceAudioDevices _devices;
  final int Function() _callGeneration;

  /// Guarded by the call generation: the SFU round trip can outlive the call it was asked in.
  ///
  /// While the transport mends the session only queues the ask, so the button shows it at once;
  /// the queued ask still runs when the connection is back, and a refusal puts the old value back.
  Future<void> toggleMicrophone() async {
    final generation = _callGeneration();
    final before = _access.state.microphoneEnabled;
    final want = !before;
    final queued = _showAtOnce(microphone: want);
    final got = await _session.setMicrophoneEnabled(want);
    if (generation != _callGeneration()) return;
    if (got) unawaited(_devices.publishMutedState(!want));
    // What happened, not what was asked: a refused track never reads as an open mic.
    final error = got
        ? null
        : micRefusalError(want ? 'unmute' : 'mute', _devices.micFailure);
    final current = _access.state;
    _access.state = current.copyWith(
      // A revoke can land between the session's answer and this line.
      microphoneEnabled: got
          ? want && current.canPublish
          : (queued ? before : current.microphoneEnabled),
      error: error,
      clearError: error == null,
    );
    if (!got) _devices.noteRefused();
  }

  /// Toggles local playback of everyone else's audio; independent of muting.
  Future<void> toggleDeafen() async {
    final generation = _callGeneration();
    final before = _access.state.deafened;
    final want = !before;
    final queued = _showAtOnce(deafened: want);
    final got = await _session.setDeafened(want);
    if (generation != _callGeneration()) return;
    if (got) unawaited(_devices.publishDeafenedState(want));
    final current = _access.state;
    _access.state = current.copyWith(
      deafened: got ? want : (queued ? before : current.deafened),
      error: got ? null : 'Could not ${want ? 'deafen' : 'undeafen'}.',
      clearError: got,
    );
  }

  /// Shows an ask made mid-reconnect as done; whether it was, so a refusal knows to undo it.
  bool _showAtOnce({bool? microphone, bool? deafened}) {
    final current = _access.state;
    if (!current.reconnecting) return false;
    _access.state = current.copyWith(
      microphoneEnabled: microphone,
      deafened: deafened,
    );
    return true;
  }
}
