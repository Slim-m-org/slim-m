// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// This device's own raised hand: putting it up and down, taking its place back after the connection
/// dropped, and lowering it once its owner has been talking for a while.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart';

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import 'voice_controller.dart';
import 'voice_health.dart';

/// How long its owner talks before a hand counts as answered.
const kHandAnsweredAfter = Duration(seconds: 10);

/// A breath this short is still talking.
const kHandPause = Duration(seconds: 2);

/// How long "Keep it up" is offered before the hand goes down.
const kHandKeepOffered = Duration(seconds: 5);

/// A hand gone for this long while the call is up was lowered; before that the connection may just be coming back.
const kHandLostAfter = Duration(seconds: 3);

/// The wait before the one retry of taking a place back.
const kHandRetryAfter = Duration(seconds: 2);

typedef OwnHand = ({
  /// The hand is about to go down because its owner is talking.
  bool lowering,

  /// Why the last press did nothing, as a sentence.
  String? failure,
});

const OwnHand _quiet = (lowering: false, failure: null);

typedef _Seen = ({String? channelId, bool live, bool up, bool speaking});

_Seen _seenIn(VoiceState call) {
  final me = call.participants.where((p) => p.isLocal).firstOrNull;
  return (
    channelId: call.channelId,
    live:
        call.state == VoiceSessionState.connected &&
        !call.rejoining &&
        !call.reconnecting,
    up: me?.handRaised ?? false,
    // A shared screen's sound also reads as speaking, so only an open mic counts.
    speaking: call.microphoneEnabled && (me?.isSpeaking ?? false),
  );
}

final ownHandProvider = NotifierProvider<OwnHandController, OwnHand>(
  OwnHandController.new,
);

class OwnHandController extends Notifier<OwnHand> {
  /// The call this hand is up in, kept through a dropped connection.
  String? _upIn;
  bool _kept = false;
  bool _takingBack = false;
  Timer? _lost;
  Timer? _answered;
  Timer? _pause;
  Timer? _down;

  @override
  OwnHand build() {
    followSession(ref);
    _kept = _takingBack = false;
    ref.onDispose(_cancelAll);
    final now = _seenIn(ref.read(voiceControllerProvider));
    _upIn = now.up ? now.channelId : null;
    ref.listen(voiceControllerProvider.select(_seenIn), _observe);
    // The session rebuilt its connection without leaving the call: a new participant, with no hand.
    ref.listen(voiceRestartingProvider, (was, isRestarting) {
      if ((was ?? false) && !isRestarting) unawaited(_takeBack());
    });
    return _quiet;
  }

  Future<void> set(String channelId, {required bool raised}) async {
    if (!raised) _forget();
    state = _quiet;
    try {
      await ref.read(apiProvider).setHandRaised(channelId, raised: raised);
    } catch (error, stack) {
      final said = reportFailureSentence(
        api.LogTag.voice,
        raised ? _raising : _lowering,
        error,
        stack,
      );
      // The answer can come after the call it was asked in.
      if (ref.read(voiceControllerProvider).channelId != channelId) return;
      state = (lowering: false, failure: said);
    }
  }

  void dismissFailure() => state = (lowering: state.lowering, failure: null);

  /// Its owner has more to say, so this hand no longer goes down by itself.
  void keepUp() {
    _kept = true;
    _stopListening();
    state = _quiet;
  }

  void _observe(_Seen? before, _Seen now) {
    if (before?.channelId != now.channelId) {
      if (_upIn != now.channelId) _forget();
      state = _quiet;
    }
    if (!now.live || !now.up) _hush();
    if (now.up) {
      _upIn = now.channelId;
      _lost?.cancel();
      if (now.live) _listen(now.speaking);
      return;
    }
    if (_upIn == null || !now.live) return;
    if (before?.live ?? false) {
      if (before!.up) _lost = Timer(kHandLostAfter, _forget);
    } else {
      unawaited(_takeBack());
    }
  }

  /// Nobody hears its owner, or the hand is not up: what they said so far no longer counts.
  void _hush() {
    _stopListening();
    if (state.lowering) state = (lowering: false, failure: state.failure);
  }

  void _listen(bool speaking) {
    if (_kept || state.lowering) return;
    if (speaking) {
      _pause?.cancel();
      _pause = null;
      _answered ??= Timer(kHandAnsweredAfter, _offerToKeep);
    } else if (_answered != null) {
      _pause ??= Timer(kHandPause, _stopListening);
    }
  }

  void _offerToKeep() {
    _stopListening();
    state = (lowering: true, failure: null);
    _down = Timer(kHandKeepOffered, () {
      if (_upIn case final channelId?) {
        unawaited(set(channelId, raised: false));
      }
    });
  }

  /// The server keeps the place for a minute; after that the hand goes up at the end.
  Future<void> _takeBack({bool isRetry = false}) async {
    final channelId = _upIn;
    if (channelId == null || _takingBack) return;
    _takingBack = true;
    _lost?.cancel();
    try {
      await ref.read(apiProvider).setHandRaised(channelId, raised: true);
    } catch (error, stack) {
      // Everybody's hand went down for good while this device was away.
      if (error case api.ForbiddenException(
        code: api.ForbiddenException.raisedHandsOffCode,
      )) {
        _forget();
        return;
      }
      if (!isRetry) {
        _lost = Timer(
          kHandRetryAfter,
          () => unawaited(_takeBack(isRetry: true)),
        );
        api.AppLog.swallowed(
          api.LogTag.voice,
          'Could not raise the hand again after coming back; trying once more',
          error,
          stack,
        );
        return;
      }
      _forget();
      state = (
        lowering: false,
        failure: reportFailureSentence(
          api.LogTag.voice,
          _raising,
          error,
          stack,
        ),
      );
    } finally {
      _takingBack = false;
    }
  }

  void _forget() {
    _upIn = null;
    _kept = false;
    _cancelAll();
  }

  void _stopListening() {
    for (final timer in [_answered, _pause, _down]) {
      timer?.cancel();
    }
    _answered = _pause = _down = null;
  }

  void _cancelAll() {
    _stopListening();
    _lost?.cancel();
    _lost = null;
  }
}

const _raising = 'raise your hand';
const _lowering = 'lower your hand';
