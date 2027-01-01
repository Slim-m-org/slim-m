// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone's capture, opened while the call connects so the publish does not wait for it.
///
/// Nothing is sent from it: the track is in no connection until it is published.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// A microphone that can open ahead of its publish.
abstract interface class MicPreOpen {
  /// Starts opening the capture; the next enable publishes it.
  void openAhead(lk.AudioCaptureOptions options);

  /// Stops a capture opened ahead that is not to be published after all, or not yet.
  void dropAhead();
}

/// Holds the one capture opened ahead, until it is taken or dropped.
class PreOpenedMic {
  PreOpenedMic([this._create = lk.LocalAudioTrack.create]);

  final Future<lk.LocalAudioTrack> Function(lk.AudioCaptureOptions options)
      _create;

  ({Future<lk.LocalAudioTrack> opening, lk.AudioCaptureOptions options})? _held;

  void open(lk.AudioCaptureOptions options) {
    drop();
    final opening = _create(options);
    // Thrown to whoever takes it; with nobody taking it there is nothing to report.
    opening.ignore();
    _held = (opening: opening, options: options);
  }

  /// Whether a capture opened as [options] ask is waiting; one opened otherwise is dropped.
  bool holds(lk.AudioCaptureOptions options) {
    final held = _held;
    if (held == null) return false;
    if (_sameCapture(held.options, options)) return true;
    drop();
    return false;
  }

  /// The waiting capture, or null when it was dropped while it opened; a failed open throws here.
  Future<lk.LocalAudioTrack?> take() async {
    final held = _held;
    if (held == null) return null;
    try {
      final track = await held.opening;
      return identical(_held, held) ? track : null;
    } finally {
      if (identical(_held, held)) _held = null;
    }
  }

  void drop() {
    final held = _held;
    _held = null;
    if (held != null) unawaited(_stop(held.opening));
  }

  Future<void> _stop(Future<lk.LocalAudioTrack> opening) async {
    final lk.LocalAudioTrack track;
    try {
      track = await opening;
    } on Object catch (e, stack) {
      return AppLog.swallowed(LogTag.voice,
          'A microphone nobody asks for any more did not open', e, stack);
    }
    try {
      await track.stop();
    } on Object catch (e, stack) {
      AppLog.swallowed(
          LogTag.voice, 'Could not stop an unused microphone', e, stack);
    }
  }

  static bool _sameCapture(
    lk.AudioCaptureOptions a,
    lk.AudioCaptureOptions b,
  ) =>
      a.deviceId == b.deviceId &&
      a.echoCancellation == b.echoCancellation &&
      a.autoGainControl == b.autoGainControl &&
      a.noiseSuppression == b.noiseSuppression;
}
