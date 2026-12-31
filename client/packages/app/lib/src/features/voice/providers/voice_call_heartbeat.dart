// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the server's proof of a live call fresh while [VoiceController]
/// holds one connected.
///
/// Split out of `voice_controller.dart` to keep that file under the review
/// budget: this is already a self-contained concern with its own test file
/// (`voice_call_heartbeat_test.dart`), which drives it entirely through
/// `VoiceController`'s public `join`/`leave` and never reaches in here, so
/// extracting it changes nothing a test could see.
///
/// Independent of `AppLifecycleState` on purpose: a phone call that stopped
/// the moment you switched apps would be useless, so this keeps ticking
/// through backgrounding and only really stops when the process does.
///
/// This bounds how long a killed app's ghost lingers for *other*
/// participants and the server's own bookkeeping; see
/// `crates/slimm-server/src/voice/heartbeat.rs`. It does not, and cannot,
/// bound how this same client renders its own state on its own next launch -
/// that answer lives in `voiceRosterProvider`, which drops this client's own
/// identity from any roster it reads regardless of whether the server has
/// caught up yet.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/providers.dart';
import 'call_encryption.dart';
import 'call_readmission.dart';

class VoiceCallHeartbeat {
  VoiceCallHeartbeat(
    this._ref, {
    required this.interval,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// How long a leave waits for a beat on the wire before telling the server anyway.
  static const forgetWait = Duration(seconds: 2);

  final Ref _ref;
  final Duration interval;
  final DateTime Function() _now;
  Timer? _timer;
  final Set<Future<void>> _inFlight = {};

  /// How many joins of each channel have begun, so a goodbye can tell it was overtaken.
  final _joins = <String, int>{};

  /// A join of [channelId] began, which is the newer word on that call.
  void joining(String channelId) =>
      _joins[channelId] = (_joins[channelId] ?? 0) + 1;

  CallEncryptionController get _encryption =>
      _ref.read(callEncryptionProvider.notifier);

  /// Runs after a beat the server recorded, with the call it was for.
  void Function(String channelId)? onBeat;

  /// The call the server was last told is live, until it is told that call was left.
  String? _toldLive;

  /// When the last heartbeat POST actually succeeded. `null` before the
  /// first send lands, so [isLagging] cannot misread a call that only just
  /// started as one whose heartbeat has been failing.
  DateTime? _lastSuccessAt;

  /// Whether heartbeats have been failing to reach the server for long
  /// enough that a `removed` drop is more likely this client's own stale
  /// entry than a moderator's decision. Read by [VoiceController] at the
  /// moment a drop arrives, since that is the only time the distinction
  /// matters; see `voice_rejoin.dart`.
  ///
  /// Two missed sends, not one: a single dropped request is exactly what
  /// `STALE_AFTER`'s own margin exists to survive, so flagging on the first
  /// miss would call an ordinary blip a heartbeat-lag eviction.
  bool get isLagging {
    final lastSuccessAt = _lastSuccessAt;
    return lastSuccessAt != null &&
        _now().difference(lastSuccessAt) >= interval * 2;
  }

  /// Starts refreshing the server's proof that this call is still live, if
  /// it is not running already. Guarded rather than assumed single-fire: no
  /// transition in the caller re-emits `connected` after `join`'s own, but
  /// the check costs nothing and removes the assumption that this stays true
  /// forever from something that would otherwise double the interval the
  /// moment it stopped holding.
  void start(String? channelId) {
    if (_timer != null || channelId == null) return;
    // A switch never passes through a leave, so the call switched from is forgotten here.
    final previous = _toldLive;
    if (previous != null && previous != channelId) unawaited(forget(previous));
    _toldLive = channelId;
    // Optimistic: a call that just connected has not failed anything yet.
    _lastSuccessAt = _now();
    _encryption.beatNow = () {
      if (_timer != null) unawaited(_send(channelId));
    };
    unawaited(_send(channelId));
    _timer = Timer.periodic(interval, (_) => unawaited(_send(channelId)));
  }

  /// [disown] also stops counting the call as this device's to forget: another device of the account is on it now.
  void stop({bool disown = false}) {
    _timer?.cancel();
    _timer = null;
    if (disown) _toldLive = null;
  }

  Future<void> _send(String channelId) {
    final sending = _post(channelId);
    _inFlight.add(sending);
    return sending.whenComplete(() => _inFlight.remove(sending));
  }

  Future<void> _post(String channelId) async {
    final card = _encryption.cardIn(channelId);
    final readmission = card == null ? null : _encryption.readmissionOf(card);
    final sentIn = readmission?.turn;
    try {
      if (card == null) {
        await _ref.read(apiProvider).sendVoiceHeartbeat(channelId);
      } else {
        final pulse = await _ref
            .read(apiProvider)
            .sendCallHeartbeat(channelId, card);
        _encryption.onPulse(channelId, pulse);
      }
      _lastSuccessAt = _now();
      onBeat?.call(channelId);
    } catch (e) {
      if (sentIn != null && isNotInCall(e)) {
        unawaited(readmission!.refused(sentIn));
      }
      // Best-effort, but a run of failures is worth seeing in diagnostics.
      _log('Could not tell the server this call is still going', detail: e);
    }
  }

  /// Tells the server a clean leave happened, so it does not keep a stale
  /// "removed a voice participant with no recent heartbeat" entry around
  /// until the staleness window catches up on its own.
  ///
  /// [sinceLeft] runs from the hang-up itself, where that was before now.
  Future<void> forget(String channelId, {Stopwatch? sinceLeft}) async {
    final left = sinceLeft ?? (clock.stopwatch()..start());
    if (_toldLive == channelId) _toldLive = null;
    final asOf = _joins[channelId];
    // Read now: after the wait a call joined meanwhile may have a card of its own here.
    final card = _encryption.cardIn(channelId);
    // A beat still on the wire would otherwise be recorded after this and re-register the member.
    final beats = _inFlight.toList();
    await Future.wait(
      beats,
    ).timeout(forgetWait, onTimeout: () => const <void>[]);
    // A goodbye naming a card ends only that card's call, and says when it was, so it is safe to send late.
    if (card == null && _joins[channelId] != asOf) return;
    await _sendForget(channelId, card, left);
    // A beat that outlasted the wait can still land after that request, and the server reads it as a join.
    for (final beat in beats.where(_inFlight.contains)) {
      unawaited(
        beat.whenComplete(() => _forgetAgain(channelId, card, asOf, left)),
      );
    }
  }

  Future<void> _forgetAgain(
    String channelId,
    String? card,
    int? asOf,
    Stopwatch left,
  ) async {
    // A call begun since owns the server's record of the channel now.
    if (_toldLive == channelId || card == null && _joins[channelId] != asOf) {
      return;
    }
    await _sendForget(channelId, card, left);
  }

  Future<void> _sendForget(
    String channelId,
    String? card,
    Stopwatch left,
  ) async {
    try {
      await _ref
          .read(apiProvider)
          .forgetVoiceHeartbeat(
            channelId,
            cardId: card,
            leftMs: left.elapsedMilliseconds,
          );
    } catch (e) {
      _log('Could not tell the server this call was left', detail: e);
    }
  }

  /// [forget] for the call being left, and for one switched from that the server was never told was left.
  Future<void> forgetLeft(String? channelId, Stopwatch sinceLeft) async {
    final switchedFrom = _toldLive;
    await Future.wait([
      if (channelId != null) forget(channelId, sinceLeft: sinceLeft),
      if (switchedFrom != null && switchedFrom != channelId)
        forget(switchedFrom, sinceLeft: sinceLeft),
    ]);
  }

  /// [forget] for whichever call the server still counts as live, if any.
  Future<void> forgetLast() async {
    final channelId = _toldLive;
    if (channelId != null) await forget(channelId);
  }

  void _log(String message, {Object? detail}) =>
      AppLog.warning(LogTag.voice, message, error: detail);
}
