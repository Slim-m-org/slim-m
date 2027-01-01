// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone of a join under way: opened while the call connects, and
/// published as soon as the room answers, beside the connection that receives.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;

import 'mic_port.dart';
import 'mic_pre_open.dart';

/// What [VoiceJoinMic] needs from the session that owns it.
class VoiceJoinMicHost {
  const VoiceJoinMicHost({
    required this.wanted,
    required this.enable,
    required this.options,
    required this.applyGate,
    required this.note,
  });

  /// Whether the microphone opens, given what the join asked: never without Speak, and a mute while connecting wins.
  final bool Function(bool asked) wanted;

  /// Publishes it, and returns whether it ended open.
  final Future<bool> Function() enable;
  final lk.AudioCaptureOptions Function() options;

  /// Sends the noise filter and gate settings, which must be in place before any sound is.
  final void Function() applyGate;

  /// Into the call's own event list, for a copied debug report.
  final void Function(String line) note;
}

/// Opens nothing a muted or listen-only join would show in the system's microphone light.
class VoiceJoinMic {
  VoiceJoinMic(
    this._host,
    this._mic, {
    required this.early,
    required bool opensAhead,
  }) : _opensAhead = early && opensAhead;

  final VoiceJoinMicHost _host;
  final MicPort _mic;

  /// False on a phone and on a Mac, where livekit starts the device itself and only a stop call ends it: there it keeps its place after the connect.
  final bool early;
  final bool _opensAhead;

  bool _asked = false;
  Future<bool>? _opening;

  /// Before the connect, with the token's word already in.
  void begin({required bool asked}) {
    _asked = asked;
    _opening = null;
    if (!_host.wanted(asked)) return;
    if (early) _host.applyGate();
    if (!_opensAhead) return;
    if (_mic case final MicPreOpen port) port.openAhead(_host.options());
  }

  /// Publishes it, if it is wanted and that was not done yet: once the room answers where [early] allows, else after the connect.
  void publish() {
    if (_opening == null && _host.wanted(_asked)) _opening = _host.enable();
  }

  /// After the connect: whether the microphone ended open, or null when it was not wanted.
  Future<bool?> settled() async {
    publish();
    final opened = await _opening;
    if (opened != null) _host.note(opened ? 'Mic open' : 'Mic did not open');
    return opened;
  }

  /// Closes at once what a mute, a hang-up or a failed join no longer sends.
  void drop() {
    if (_mic case final MicPreOpen port) port.dropAhead();
  }
}
