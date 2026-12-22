// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the server when this client speaks in a call, so the Space's AFK timeout can tell silence from speech.
///
/// Only clients know who is speaking, so the server counts on this. It reports quietly on connecting, which
/// starts the server's silence clock, and again from [repeatQuiet] so a restart or a lost first report heals,
/// then while speaking, at most once per [interval].
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart' show Ref;
import 'package:slimm_api/api.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../providers/providers.dart' show apiProvider;
import 'voice_state.dart';

class VoiceSpeakingReport {
  VoiceSpeakingReport(
    Ref ref, {
    DateTime Function()? now,
    this.interval = const Duration(seconds: 10),
    this.quietEvery = const Duration(minutes: 1),
    Future<void> Function(String channelId, {required bool speaking})? send,
  }) : _now = now ?? DateTime.now,
       send =
           send ??
           ((id, {required speaking}) => ref
               .read(apiProvider)
               .reportVoiceSpeaking(id, speaking: speaking));

  final Future<void> Function(String channelId, {required bool speaking}) send;
  final Duration interval;
  final Duration quietEvery;
  final DateTime Function() _now;

  String? _channel;
  DateTime? _lastSent;
  bool _spokeSinceSent = false;
  Timer? _trailing;
  DateTime? _lastQuiet;

  void onState(VoiceState s) {
    final channel = s.state == VoiceSessionState.connected ? s.channelId : null;
    if (channel != _channel) _enter(channel);
    if (channel == null) return;
    if (s.participants.any((p) => p.isLocal && p.isSpeaking)) {
      _spokeSinceSent = true;
      _flush();
    }
  }

  void _enter(String? channel) {
    _trailing?.cancel();
    _trailing = null;
    _lastQuiet = null;
    _channel = channel;
    _spokeSinceSent = false;
    _lastSent = null;
    if (channel == null) return;
    _lastQuiet = _now();
    _post(channel, speaking: false);
  }

  /// Called after each recorded heartbeat; repeats the quiet report at most once per [quietEvery].
  void repeatQuiet(String channelId) {
    if (channelId != _channel) return;
    final last = _lastQuiet;
    if (last != null && _now().difference(last) < quietEvery) return;
    _lastQuiet = _now();
    // Never touches _lastSent, so it cannot delay a real speaking report.
    unawaited(_send(channelId, speaking: false));
  }

  void _flush() {
    final channel = _channel;
    if (channel == null || !_spokeSinceSent) return;
    final elapsed = _lastSent == null
        ? interval
        : _now().difference(_lastSent!);
    if (elapsed >= interval) {
      _spokeSinceSent = false;
      _post(channel, speaking: true);
      return;
    }
    _trailing ??= Timer(interval - elapsed, () {
      _trailing = null;
      _flush();
    });
  }

  void _post(String channel, {required bool speaking}) {
    _lastSent = _now();
    unawaited(_send(channel, speaking: speaking));
  }

  // Best-effort: a missed report only delays the silence clock's reset by one interval.
  Future<void> _send(String channel, {required bool speaking}) {
    return send(channel, speaking: speaking).catchError((
      Object error,
      StackTrace stack,
    ) {
      AppLog.swallowed(
        LogTag.voice,
        'A speaking report was not sent',
        error,
        stack,
      );
    });
  }

  void dispose() {
    _trailing?.cancel();
  }
}
