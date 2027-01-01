// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the screens show of a call's encryption: [callEncryptionProvider] without what comes and goes in seconds.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show NormalCallReason;
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../../providers/session_scope.dart';
import 'call_encryption.dart';
import 'call_encryption_state.dart';
import 'voice_flags.dart';

@immutable
class CallPrivacy {
  const CallPrivacy({
    this.channelId,
    this.isEncrypted = false,
    this.isWaiting = false,
    this.isDeaf = false,
    this.connecting = const {},
    this.unheard = const {},
    this.seeOthers = const {},
    this.turnedAway = const {},
    this.people = const {},
    this.normalBecause,
  });

  final String? channelId;

  /// Whether to show the lock: this app encrypts what it sends and opens nothing that is not.
  final bool isEncrypted;

  /// Nobody can be heard yet, for long enough to say so.
  final bool isWaiting;

  /// Nobody could be heard after a second try either.
  final bool isDeaf;

  /// Members who are not heard yet, for long enough to say so.
  final Set<String> connecting;

  /// Members who cannot be heard or seen here.
  final Set<String> unheard;

  /// Members who see other people in this call than this app does.
  final Set<String> seeOthers;

  /// Members whose app could not join, and who are still not here.
  final Set<String> turnedAway;

  /// The other members of the call as this app encrypts for them.
  final Set<String> people;

  /// Why the call is a normal one; null for an encrypted one, and where the server has none.
  final NormalCallReason? normalBecause;

  bool get hasListWarning => seeOthers.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is CallPrivacy &&
      other.channelId == channelId &&
      other.isEncrypted == isEncrypted &&
      other.isWaiting == isWaiting &&
      other.isDeaf == isDeaf &&
      other.normalBecause == normalBecause &&
      setEquals(other.connecting, connecting) &&
      setEquals(other.unheard, unheard) &&
      setEquals(other.seeOthers, seeOthers) &&
      setEquals(other.turnedAway, turnedAway) &&
      setEquals(other.people, people);

  @override
  int get hashCode => Object.hash(
    channelId,
    isEncrypted,
    isWaiting,
    isDeaf,
    normalBecause,
    Object.hashAllUnordered(connecting),
    Object.hashAllUnordered(unheard),
    Object.hashAllUnordered(seeOthers),
    Object.hashAllUnordered(turnedAway),
    Object.hashAllUnordered(people),
  );
}

/// How long nobody may be heard before the screen says so.
const callWaitingShownAfter = Duration(seconds: 5);

/// How long one member may not be heard before their tile says so; an ordinary join is faster.
const callMemberWaitingShownAfter = Duration(seconds: 2);

/// How long a warning stays after its cause is gone, so one that comes back does not blink.
const callWarningLingers = Duration(seconds: 3);

/// One fact that shows after it held for [after] and goes [callWarningLingers] after it ended.
class _Steady {
  _Steady(this._onChange, {this.after = Duration.zero});

  final VoidCallback _onChange;
  final Duration after;
  bool _holds = false;
  bool isShown = false;
  Timer? _timer;

  bool get isIdle => !_holds && !isShown;

  void take(bool holds) {
    if (holds == _holds) return;
    _holds = holds;
    _timer?.cancel();
    if (holds == isShown) return;
    if (holds && after == Duration.zero) {
      isShown = true;
      return;
    }
    _timer = Timer(holds ? after : callWarningLingers, () {
      isShown = holds;
      _onChange();
    });
  }

  void cancel() => _timer?.cancel();
}

/// [_Steady] for each member.
class _SteadyPeople {
  _SteadyPeople(this._onChange, {this.after = Duration.zero});

  final VoidCallback _onChange;
  final Duration after;
  final _facts = <String, _Steady>{};

  void take(Set<String> now) {
    for (final id in {..._facts.keys, ...now}) {
      _facts
          .putIfAbsent(id, () => _Steady(_onChange, after: after))
          .take(now.contains(id));
    }
  }

  Set<String> get shown {
    _facts.removeWhere((_, fact) => fact.isIdle);
    return {
      for (final MapEntry(:key, :value) in _facts.entries)
        if (value.isShown) key,
    };
  }

  void clear() {
    for (final fact in _facts.values) {
      fact.cancel();
    }
    _facts.clear();
  }
}

class CallPrivacyController extends Notifier<CallPrivacy> {
  late CallEncryptionState _raw;
  late _Steady _waiting = _newWaiting();
  late final _connecting = _SteadyPeople(
    _show,
    after: callMemberWaitingShownAfter,
  );
  late final _unheard = _SteadyPeople(_show);
  late final _seeOthers = _SteadyPeople(_show);

  /// The call that was encrypted once and has not ended since.
  String? _lockedIn;

  _Steady _newWaiting() => _Steady(_show, after: callWaitingShownAfter);

  @override
  CallPrivacy build() {
    followSession(ref);
    ref
      ..onDispose(_reset)
      ..listen(callEncryptionProvider, (_, next) {
        _take(next);
        _show();
      });
    _take(ref.read(callEncryptionProvider));
    return _now();
  }

  void _reset() {
    _waiting.cancel();
    _waiting = _newWaiting();
    _connecting.clear();
    _unheard.clear();
    _seeOthers.clear();
    _lockedIn = null;
  }

  void _take(CallEncryptionState next) {
    _raw = next;
    final isRunning =
        next.phase == CallEncryptionPhase.encrypted ||
        next.phase == CallEncryptionPhase.waitingForKeys;
    if (!isRunning) return _reset();
    if (_lockedIn != null && _lockedIn != next.channelId) _reset();
    if (next.phase == CallEncryptionPhase.encrypted) _lockedIn = next.channelId;
    _waiting.take(
      next.phase == CallEncryptionPhase.waitingForKeys &&
          next.people.isNotEmpty,
    );
    _connecting.take(next.waiting);
    _unheard.take(next.cannotDecrypt);
    _seeOthers.take(next.listsDiffer);
  }

  void _show() => state = _now();

  CallPrivacy _now() => CallPrivacy(
    channelId: _raw.channelId,
    isEncrypted: _lockedIn != null,
    isWaiting: _waiting.isShown,
    isDeaf: _raw.isDeaf,
    connecting: _connecting.shown,
    unheard: _unheard.shown,
    seeOthers: _seeOthers.shown,
    turnedAway: _raw.keptOut.difference(_raw.people),
    people: _raw.people,
    normalBecause: _raw.normalBecause,
  );
}

final callPrivacyProvider =
    NotifierProvider<CallPrivacyController, CallPrivacy>(
      CallPrivacyController.new,
    );

/// [callPrivacyProvider] for the call in one channel; nothing at all elsewhere.
final channelCallPrivacyProvider = Provider.autoDispose
    .family<CallPrivacy, String>((ref, channelId) {
      final privacy = ref.watch(callPrivacyProvider);
      return privacy.channelId == channelId ? privacy : const CallPrivacy();
    });

/// Whether the join of one channel stopped because its person has to agree to a normal call first.
final callAsksFirstProvider = Provider.autoDispose.family<bool, String>((
  ref,
  channelId,
) {
  final call = ref.watch(callEncryptionProvider);
  if (call.phase != CallEncryptionPhase.askFirst) return false;
  return call.channelId == channelId &&
      ref.watch(
        voiceFlagsProvider.select(
          (voice) =>
              voice.channelId == channelId &&
              voice.state == VoiceSessionState.failed,
        ),
      );
});
