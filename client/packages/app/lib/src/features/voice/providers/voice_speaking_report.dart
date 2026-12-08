// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the server when this client speaks in a call, so the Space's AFK timeout can tell silence from speech.
///
/// Only clients know who is speaking, so the server counts on this. It reports once on connecting, which
/// starts the server's silence clock, then while speaking, at most once per [interval].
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
    Future<void> Function(String channelId, {required bool speaking})? send,
  }) : _now = now ?? DateTime.now,
       send =
           send ??
           ((id, {required speaking}) => ref
               .read(apiProvider)
               .reportVoiceSpeaking(id, speaking: speaking));

  final Future<void> Function(String channelId, {required bool speaking}) send;
  final Duration interval;
  final DateTime Function() _now;

  String? _channel;
  DateTime? _lastSent;
  bool _spokeSinceSent = false;
  Timer? _trailing;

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
    _channel = channel;
    _spokeSinceSent = false;
    _lastSent = null;
    if (channel != null) _post(channel, speaking: false);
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
    // Best-effort: a missed report only delays the silence clock's reset by one interval.
    unawaited(
      send(channel, speaking: speaking).catchError((
        Object error,
        StackTrace stack,
      ) {
        AppLog.swallowed(
          LogTag.voice,
          'A speaking report was not sent',
          error,
          stack,
        );
      }),
    );
  }

  void dispose() => _trailing?.cancel();
}
