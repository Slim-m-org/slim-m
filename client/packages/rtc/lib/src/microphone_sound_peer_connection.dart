// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A peer connection whose microphone sounds as [LiveMicrophoneSound] says, in a running call too.
library;

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:slimm_api/api.dart' show LogLevel;

import 'delegating_peer_connection.dart';
import 'microphone_sound.dart';

/// Rewrites each answer, and sets the last offer and answer once more when the sound changes.
///
/// Nothing in them is new to the server, so it is not asked and a poor network cannot hold it up.
class MicrophoneSoundPeerConnection extends DelegatingPeerConnection
    implements MicrophoneSoundTarget {
  MicrophoneSoundPeerConnection(super.inner, this.sound) {
    sound.add(this);
  }

  final LiveMicrophoneSound sound;

  rtc.RTCSessionDescription? _offer;
  String? _answer;
  MicrophoneSound? _current;
  bool _waiting = false;

  /// Livekit's own steps wait here while the sound changes.
  Future<void> _change = Future.value();

  @override
  Future<rtc.RTCSessionDescription> createOffer([
    Map<String, dynamic>? constraints,
  ]) async {
    await _change;
    return super.createOffer(constraints);
  }

  @override
  Future<void> setLocalDescription(
      rtc.RTCSessionDescription description) async {
    await _change;
    if (description.type != 'offer') {
      return inner.setLocalDescription(description);
    }
    _waiting = true;
    await inner.setLocalDescription(description);
    _offer = description;
  }

  @override
  Future<void> setRemoteDescription(
      rtc.RTCSessionDescription description) async {
    await _change;
    final sdp = description.sdp;
    if (description.type != 'answer' || sdp == null) {
      return inner.setRemoteDescription(description);
    }
    final voiced = sdp.split(RegExp('(?=m=)')).any(
          (section) => takesVoice(section.split('\r\n')),
        );
    final next = voiced ? sound.soundAfter(_current) : null;
    await inner
        .setRemoteDescription(next == null ? description : _asking(sdp, next));
    _waiting = false;
    _answer = sdp;
    _current = next;
  }

  @override
  Future<void> applySound() {
    final change = _change.then((_) => _apply());
    return _change = change;
  }

  Future<void> _apply() async {
    final (offer, answer, before) = (_offer, _answer, _current);
    if (_waiting || offer == null || answer == null || before == null) return;
    final next = sound.soundAfter(before);
    if (next == before) return;
    try {
      await inner.setLocalDescription(offer);
      try {
        await inner.setRemoteDescription(_asking(answer, next));
        _current = next;
      } on Object {
        await inner.setRemoteDescription(_asking(answer, before));
        rethrow;
      }
    } on Object catch (error) {
      sound.diag(
        'voice: the microphone keeps its sound until the next join: $error',
        level: LogLevel.warning,
      );
    }
  }

  static rtc.RTCSessionDescription _asking(String sdp, MicrophoneSound sound) =>
      rtc.RTCSessionDescription(withMicrophoneSound(sdp, sound), 'answer');

  @override
  Future<void> close() {
    sound.remove(this);
    return super.close();
  }

  @override
  Future<void> dispose() {
    sound.remove(this);
    return super.dispose();
  }
}
