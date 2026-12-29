// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The ring this device sent: starting it, and leaving the call when nobody takes it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../../providers/providers.dart';
import 'dm_call_ring_state.dart';
import 'voice_controller.dart';

class DmCallRingOutgoing {
  DmCallRingOutgoing(
    this._ref, {
    required this.read,
    required this.write,
    required this.isMounted,
  });

  final Ref _ref;
  final DmCallRingState Function() read;
  final void Function(DmCallRingState) write;
  final bool Function() isMounted;

  /// Rings that ended recently, so one that ends before its own start
  /// response lands is not mistaken for still ringing.
  final _endedRings = <String, api.CallOutcome>{};
  static const _endedRingsKept = 16;

  bool hasEnded(String ringId) => _endedRings.containsKey(ringId);

  void remember(String ringId, api.CallOutcome outcome) {
    _endedRings[ringId] = outcome;
    if (_endedRings.length > _endedRingsKept) {
      _endedRings.remove(_endedRings.keys.first);
    }
  }

  /// Best-effort: a failure here means the callee's device is never told,
  /// but the caller's own call - already joined by the time this runs, see
  /// `dm_call_button.dart` - proceeds regardless, exactly as every call did
  /// before ringing existed. There is nothing durable to retry, and no
  /// persistent error state worth surfacing for a signal this transient.
  Future<void> start(String channelId) async {
    if (read().lastOutgoingEnd?.channelId == channelId) {
      write(read().copyWith(clearLastOutgoingEnd: true));
    }
    try {
      final started = await _ref.read(apiProvider).ringDmCall(channelId);
      if (!isMounted()) return;
      final everyoneOnDnd =
          started.timeoutMs == 0 && started.doNotDisturb.isNotEmpty;
      if (everyoneOnDnd) {
        _hangUpIfNobodyJoined(
          channelId,
          started.ringId,
          api.CallOutcome.timedOut,
          doNotDisturb: true,
        );
        return;
      }
      final endedAs = _endedRings[started.ringId];
      if (endedAs != null) {
        _hangUpIfNobodyJoined(channelId, started.ringId, endedAs);
        return;
      }
      write(
        read().copyWith(
          outgoing: OutgoingDmCallRing(
            channelId: channelId,
            ringId: started.ringId,
          ),
        ),
      );
    } on api.ApiException catch (error, stack) {
      api.reportFailure(
        api.LogTag.voice,
        'ring the other person',
        error,
        stack,
      );
      // Best-effort; see this method's own doc.
    }
  }

  /// Applies the end of [ringId] when it is the ring this device sent.
  void settle(String ringId, api.CallOutcome outcome) {
    final outgoing = read().outgoing;
    if (outgoing == null || outgoing.ringId != ringId) return;
    write(read().copyWith(clearOutgoing: true));
    _hangUpIfNobodyJoined(outgoing.channelId, ringId, outcome);
  }

  bool stillCalling(String channelId) {
    final voice = _ref.read(voiceControllerProvider);
    return voice.channelId == channelId &&
        voice.state != VoiceSessionState.failed &&
        !_someoneElseIsIn(channelId);
  }

  void hangUpIfStillOn(String channelId) {
    final voice = _ref.read(voiceControllerProvider);
    if (voice.channelId == channelId) {
      unawaited(_ref.read(voiceControllerProvider.notifier).leave());
    }
  }

  /// A declined or timed-out ring leaves the caller alone in a call: hang it up and say why.
  void _hangUpIfNobodyJoined(
    String channelId,
    String ringId,
    api.CallOutcome outcome, {
    bool doNotDisturb = false,
  }) {
    final reason = switch (outcome) {
      api.CallOutcome.declined => OutgoingRingEndReason.declined,
      api.CallOutcome.timedOut when doNotDisturb =>
        OutgoingRingEndReason.doNotDisturb,
      api.CallOutcome.timedOut => OutgoingRingEndReason.noAnswer,
      _ => null,
    };
    if (reason == null || _someoneElseIsIn(channelId)) return;
    write(
      read().copyWith(
        lastOutgoingEnd: OutgoingRingEnd(
          channelId: channelId,
          ringId: ringId,
          reason: reason,
        ),
      ),
    );
    hangUpIfStillOn(channelId);
  }

  /// A ring can end unanswered on a call that is live anyway, say one joined
  /// through a server older than the one that ends such a ring as answered.
  bool _someoneElseIsIn(String channelId) {
    final voice = _ref.read(voiceControllerProvider);
    return voice.channelId == channelId &&
        voice.participants.any((participant) => !participant.isLocal);
  }
}
