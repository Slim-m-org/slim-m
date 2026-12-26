// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a full restart of the connection from opening a muted microphone; see docs/voice-input-gate.md.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'mic_port.dart';
import 'mic_release.dart';
import 'voice_log.dart';

/// Lets go of a muted microphone livekit would publish again, or just did.
///
/// Publishing a track opens the device even when the track is muted, so a
/// muted call goes on without one and the next unmute publishes a fresh one.
class MutedMicRestart {
  MutedMicRestart({
    required this.mic,
    required this.release,
    required this.wanted,
    required this.close,
    required this.reconnecting,
    required this.log,
  });

  final MicPort mic;
  final MicRelease release;

  /// Whether the person wants to be heard right now.
  final bool Function() wanted;

  /// Mutes whatever is published.
  final Future<void> Function() close;
  final bool Function() reconnecting;
  final VoiceLog log;

  /// A republish landed while a mute or unmute was in flight.
  bool _landed = false;

  /// How long after a publish a mute asks whether the microphone was sending yet.
  static const _fresh = Duration(seconds: 10);
  final _sincePublish = Stopwatch();

  void reset() {
    _landed = false;
    _sincePublish
      ..stop()
      ..reset();
  }

  /// A microphone was published, by a restart or an ask that nobody stands behind any more.
  void landed({required bool whileSetting}) {
    _sincePublish
      ..reset()
      ..start();
    if (wanted()) return;
    if (whileSetting) {
      _landed = reconnecting();
    } else {
      unawaited(_closeAndDrop());
    }
  }

  /// The microphone still counts as on, so it must be heard; a released talk key stays silent even then.
  void muteFailed() {
    final mic = this.mic;
    if (wanted() && !release.keepReady && mic is SilencingMic) {
      (mic as SilencingMic).restoreSound();
    }
  }

  /// The last mute or unmute in flight ended.
  void settled() {
    final landed = _landed;
    _landed = false;
    if (wanted()) return;
    if (landed) {
      unawaited(_closeAndDrop());
    } else if (_sincePublish.isRunning && _sincePublish.elapsed < _fresh) {
      unawaited(_dropUnsent());
    }
  }

  /// The engine closes the device at the mute of a sending track only; one muted before its first sound opens it later.
  Future<void> _dropUnsent() async {
    double? captured;
    try {
      captured = await mic.capturedSeconds();
    } on Object catch (e, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not read how much the microphone captured', e, stack);
    }
    if ((captured ?? 0) == 0) await drop();
  }

  Future<void> _closeAndDrop() async {
    if (mic.open) await close();
    await drop();
  }

  /// Does nothing under push to talk, which holds the device open by design.
  Future<void> drop() async {
    if (wanted() || release.holdsOpen || !mic.hasTrack) return;
    log('Muted before the microphone was sending; letting it go');
    try {
      await mic.discard();
      // Recording started by the platform itself outlives the track; an unmute meanwhile needs it.
      if (!wanted()) await mic.release();
    } on Object catch (error, stack) {
      AppLog.swallowed(
          LogTag.voice, 'Could not let a muted microphone go', error, stack);
    }
  }
}
