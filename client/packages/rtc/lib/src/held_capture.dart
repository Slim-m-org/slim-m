// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the engine from freeing a microphone source while the recording runs; see docs/voice-input-gate.md.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;

import 'input_gate.dart' show hasDesktopCaptureChain;
import 'replaced_captures.dart';

/// Moves the freeing of [track]'s capture to [held], before livekit stops or restarts it.
///
/// Only the Linux and Windows engine needs it, so elsewhere this does nothing.
/// Everything else still reaches the capture, so a mute that lands meanwhile silences it.
void holdCapture(lk.LocalAudioTrack track, ReplacedCaptures held) {
  // Livekit has let go of an inactive one already, so there is nothing left to hold.
  if (!hasDesktopCaptureChain || !track.isActive) return;
  final sent = track.mediaStreamTrack;
  if (sent is _HeldTrack) return;
  final stream = track.mediaStream;
  held.hold(() async {
    await sent.stop();
    await stream.dispose();
  });
  track.updateMediaStreamAndTrack(_HeldStream(stream), _HeldTrack(sent));
}

/// A capture whose [stop] does nothing: the list that holds it frees it later.
class _HeldTrack extends rtc.MediaStreamTrack {
  _HeldTrack(this._track);

  final rtc.MediaStreamTrack _track;

  @override
  String? get id => _track.id;
  @override
  String? get label => _track.label;
  @override
  String? get kind => _track.kind;
  @override
  bool? get muted => _track.muted;
  @override
  bool get enabled => _track.enabled;
  @override
  set enabled(bool value) => _track.enabled = value;
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {}
}

class _HeldStream extends rtc.MediaStream {
  _HeldStream(this._stream) : super(_stream.id, _stream.ownerTag);

  final rtc.MediaStream _stream;

  @override
  bool? get active => _stream.active;
  @override
  Future<void> getMediaTracks() async {}
  @override
  Future<void> addTrack(rtc.MediaStreamTrack track,
          {bool addToNative = true}) =>
      _stream.addTrack(track, addToNative: addToNative);
  @override
  Future<void> removeTrack(rtc.MediaStreamTrack track,
          {bool removeFromNative = true}) =>
      _stream.removeTrack(track, removeFromNative: removeFromNative);
  @override
  List<rtc.MediaStreamTrack> getTracks() => _stream.getTracks();
  @override
  List<rtc.MediaStreamTrack> getAudioTracks() => _stream.getAudioTracks();
  @override
  List<rtc.MediaStreamTrack> getVideoTracks() => _stream.getVideoTracks();
  @override
  Future<void> dispose() async {}
}
