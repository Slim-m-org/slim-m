// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The system call screen's side of a DM ring: which call it shows, what
/// answering, declining or ending it there does, and which signed-in account
/// that belongs to.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_platform/platform.dart';

import '../../accounts/providers/account_providers.dart';
import '../../../providers/providers.dart';
import 'dm_call.dart';
import 'dm_call_ring_elsewhere.dart';
import 'dm_call_ring_state.dart';
import 'dm_call_ring_system_decline.dart';
import 'voice_controller.dart';

/// What [DmCallRingSystemCall] needs from the ring controller.
class DmCallRingSystemCallHost {
  const DmCallRingSystemCallHost({
    required this.ref,
    required this.read,
    required this.write,
    required this.isMounted,
    required this.decline,
    required this.ensureChannelLoaded,
    required this.hangUpIfStillOn,
    required this.otherAccounts,
    required this.systemCallOn,
  });

  final Ref ref;
  final DmCallRingState Function() read;
  final void Function(DmCallRingState) write;
  final bool Function() isMounted;
  final Future<void> Function(IncomingDmCallRing) decline;
  final Future<void> Function(String channelId) ensureChannelLoaded;
  final void Function(String channelId) hangUpIfStillOn;

  /// The other accounts' system calls, for those that have one already.
  final Iterable<DmCallRingSystemCall> Function() otherAccounts;
  final DmCallRingSystemCall Function(ProviderContainer) systemCallOn;
}

class DmCallRingSystemCall {
  DmCallRingSystemCall(this._host);

  final DmCallRingSystemCallHost _host;
  Ref get _ref => _host.ref;
  bool get _mounted => _host.isMounted();
  DmCallRingState get _state => _host.read();
  set _state(DmCallRingState next) => _host.write(next);

  StreamSubscription<CallKitIncomingEvent>? _events;
  DateTime? _answeredAt;
  String? _callId;
  CallKitIncomingEvent? _answeredEvent;
  Timer? _answerExpiry;
  String? _answeredRingId;
  String? _answeredChannelId;

  /// The ring answered on the system screen, until that call is over.
  String? get answeredRingId => _answeredRingId;

  /// Starts hearing the system screen, including what it did before the app ran.
  void listen() {
    final callKit = _ref.read(callKitIncomingChannelProvider);
    _events = callKit.events.listen(_onCallKit);
    // Pending events are consumed by whoever asks, so only the container they belong to may.
    if (_routesHere()) {
      unawaited(
        callKit.takePending().then((pending) => pending.forEach(_onCallKit)),
      );
    }
  }

  void dispose() {
    _answerExpiry?.cancel();
    unawaited(_events?.cancel());
  }

  /// The call this account was in is over.
  void onCallLeft() {
    if (_answeredRingId != null) end();
  }

  /// Asks again for the ring behind an answer no frame has arrived for, or
  /// null when no answer is waiting.
  Future<void>? retryAnswer() {
    final answered = _answeredEvent;
    final waiting =
        answered != null &&
        _state.callKit == CallKitPhase.answered &&
        _state.incoming == null &&
        answered.callId == _callId;
    return waiting ? _answerFromOutstandingRing(answered) : null;
  }

  /// How long an answer waits for its `call.ringing` frame: the server's own
  /// ring timeout, past which no frame for that call can still come.
  static const answerWindow = Duration(seconds: 30);

  bool get answerIsFresh {
    final at = _answeredAt;
    return _state.callKit == CallKitPhase.answered &&
        at != null &&
        DateTime.now().difference(at) < answerWindow;
  }

  /// CallKit knows no account: the call's own account, else the one holding the ring, else the one on screen.
  bool _routesHere() {
    final host = _ref.read(accountHostProvider);
    if (host == null) return true;
    final inCall = host.callRuntime?.container;
    if (inCall != null) return identical(inCall, _ref.container);
    if (_state.incoming != null) return true;
    final elsewhere = _host.otherAccounts().any(
      (c) => c._state.incoming != null,
    );
    return !elsewhere && identical(host.active?.container, _ref.container);
  }

  void _onCallKit(CallKitIncomingEvent event) {
    if (!_mounted) return;
    if (!_routesHere()) {
      _dropForeignCallKit(event);
      return;
    }
    switch (event.kind) {
      case CallKitIncomingKind.ringing:
        if (_state.incoming == null && _giveToAccountRinging(event)) return;
        _callId = event.callId;
        if (_state.callKit == CallKitPhase.none) {
          _state = _state.copyWith(callKit: CallKitPhase.ringing);
        }
      case CallKitIncomingKind.answered:
        _callId = event.callId;
        final held = _state.incoming;
        final ring = held != null && answersRing(event, held) ? held : null;
        _answeredAt = DateTime.now();
        _state = _state.copyWith(callKit: CallKitPhase.answered);
        if (ring != null) {
          unawaited(answer(ring));
        } else {
          _answeredEvent = event;
          _answerExpiry = Timer(answerWindow, _expireAnswer);
          unawaited(_answerFromOutstandingRing(event));
        }
      case CallKitIncomingKind.ended:
        _onCallKitEnded(event);
      case CallKitIncomingKind.unanswered:
        // Nobody pressed anything: the ring itself stays the server's to end.
        if (event.callId == _callId) _releaseSystemRing();
      case CallKitIncomingKind.declined:
        final held = _state.incoming;
        if (held == null || !answersRing(event, held)) {
          unawaited(_declineRingNotHeld(event));
          return;
        }
        unawaited(
          declineFromSystem(
            event.callId,
            held: _state.incoming,
            client: _ref.read(apiProvider),
            isMounted: _host.isMounted,
            decline: _host.decline,
            callIdIsRingId: event.callIdIsRingId,
          ),
        );
    }
  }

  void _dropForeignCallKit(CallKitIncomingEvent event) {
    if (event.kind == CallKitIncomingKind.ringing) return;
    if (event.callId != _callId) return;
    // Nobody else knows this id, so an end dropped here would be a decline lost.
    if (event.kind == CallKitIncomingKind.ended) return _onCallKitEnded(event);
    _releaseSystemRing();
  }

  /// The system call rang before its ring reached this account, so another one took its id then.
  void takeOverSystemRing() {
    if (_callId != null) return;
    for (final other in _host.otherAccounts()) {
      final held = other._state;
      if (held.callKit != CallKitPhase.ringing || held.incoming != null) {
        continue;
      }
      return _holdSystemRing(other._releaseSystemRing());
    }
  }

  /// The account in a call takes the event, but the ring may already be with another one.
  bool _giveToAccountRinging(CallKitIncomingEvent event) {
    for (final other in _host.otherAccounts()) {
      final ring = other._state.incoming;
      if (ring == null || !answersRing(event, ring)) continue;
      if (other._callId != null) continue;
      other._holdSystemRing(event.callId);
      return true;
    }
    return false;
  }

  void _holdSystemRing(String? id) {
    _callId = id;
    _state = _state.copyWith(callKit: CallKitPhase.ringing);
  }

  String? _releaseSystemRing() {
    final id = _callId;
    _forget();
    _state = _state.copyWith(callKit: CallKitPhase.none);
    return id;
  }

  void _onCallKitEnded(CallKitIncomingEvent event) {
    if (event.callId != _callId) return;
    final declined = _state.callKit == CallKitPhase.ringing;
    final ring = _state.incoming;
    final answeredChannel = _answeredChannelId;
    _forget();
    _state = _state.copyWith(callKit: CallKitPhase.none);
    if (declined && ring != null) unawaited(_host.decline(ring));
    if (declined && ring == null) unawaited(_declineRingNotHeld(event));
    if (!declined && answeredChannel != null) {
      _host.hangUpIfStillOn(answeredChannel);
    }
  }

  /// The system declined a ring this account holds nowhere in memory: an account that does decline it,
  /// else this account's lone ring on the server, else another account's.
  Future<void> _declineRingNotHeld(CallKitIncomingEvent event) async {
    for (final other in _host.otherAccounts()) {
      final ring = other._state.incoming;
      if (ring != null && answersRing(event, ring)) {
        return other._host.decline(ring);
      }
    }
    final host = _ref.read(accountHostProvider);
    final mine = await declineFromSystem(
      event.callId,
      held: null,
      client: _ref.read(apiProvider),
      isMounted: _host.isMounted,
      decline: _host.decline,
      callIdIsRingId: event.callIdIsRingId,
    );
    if (mine || !_mounted || host == null) return;
    final found = await findRingOnOtherAccount(
      host,
      _ref.container,
      ringId: event.callIdIsRingId ? event.callId : null,
    );
    if (found == null) return;
    await _host
        .systemCallOn(found.account.container)
        ._host
        .decline(
          IncomingDmCallRing(
            channelId: found.ring.channelId,
            ringId: found.ring.ringId,
            callerId: found.ring.callerId,
          ),
        );
  }

  /// A cold launch answers before the websocket connects, so the
  /// `call.ringing` frame is long gone: ask the server which ring is still
  /// outstanding. None means it timed out or was cancelled, and the system
  /// call is ended rather than left up with nothing behind it.
  Future<void> _answerFromOutstandingRing(CallKitIncomingEvent event) async {
    final callId = event.callId;
    final ringId = event.callIdIsRingId ? callId : null;
    final rings = await lookUpRingingCalls(_ref.read(apiProvider));
    // Unknown, not empty: the websocket frame can still answer it.
    if (rings == null) return;
    final stillWaiting =
        _mounted &&
        _callId == callId &&
        _state.callKit == CallKitPhase.answered;
    if (!stillWaiting) return;
    final target = ringForAnswer(rings, ringId);
    if (target == null) {
      if (await _handOffToAccountHoldingRing(callId, ringId)) return;
      _state = _state.copyWith(callKit: CallKitPhase.none);
      end();
      return;
    }
    await _answerOutstanding(target);
  }

  Future<void> _answerOutstanding(api.OutstandingDmCallRing ring) {
    final incoming = IncomingDmCallRing(
      channelId: ring.channelId,
      ringId: ring.ringId,
      callerId: ring.callerId,
    );
    _state = _state.copyWith(incoming: incoming);
    return answer(incoming);
  }

  /// CallKit names no account, so a ring this account does not hold may belong to another.
  Future<bool> _handOffToAccountHoldingRing(
    String callId,
    String? ringId,
  ) async {
    final host = _ref.read(accountHostProvider);
    final found = host == null
        ? null
        : await findRingOnOtherAccount(host, _ref.container, ringId: ringId);
    if (!_mounted || _callId != callId) return true;
    if (host == null || found == null) return false;
    _forget();
    _state = _state.copyWith(callKit: CallKitPhase.none);
    final there = found.account;
    await _host.systemCallOn(there.container)._adoptAnswer(callId, found.ring);
    await host.switchTo(there.account!.origin);
    return true;
  }

  /// Another account's controller took the system call's answer; this one holds the ring.
  Future<void> _adoptAnswer(String id, api.OutstandingDmCallRing ring) {
    _callId = id;
    _answeredAt = DateTime.now();
    _state = _state.copyWith(callKit: CallKitPhase.answered);
    return _answerOutstanding(ring);
  }

  /// The answer happened on the system call screen, so the ring is consumed
  /// here and the call joined without asking again.
  Future<void> answer(IncomingDmCallRing ring) async {
    _answeredRingId = ring.ringId;
    _answeredChannelId = ring.channelId;
    _host.write(
      _state.copyWith(callKit: CallKitPhase.none, clearIncoming: true),
    );
    await _host.ensureChannelLoaded(ring.channelId);
    // Hung up or cancelled on the system's screen meanwhile.
    if (!_mounted || _answeredRingId != ring.ringId) return;
    openDmCall(_ref, ring.channelId);
    await _ref.read(voiceControllerProvider.notifier).join(ring.channelId);
    if (!_mounted) return;
    final joined = _ref.read(voiceControllerProvider).channelId;
    if (joined != ring.channelId) end();
  }

  /// No ring ever came for the answer, so the system call is ended rather than left up silent.
  void _expireAnswer() {
    if (!_mounted || _state.callKit != CallKitPhase.answered) return;
    _state = _state.copyWith(callKit: CallKitPhase.none);
    end();
  }

  void _forget() {
    _answerExpiry?.cancel();
    _answerExpiry = null;
    _answeredEvent = null;
    _callId = null;
    _answeredRingId = null;
    _answeredChannelId = null;
  }

  void end() {
    final id = _callId;
    _forget();
    if (id != null) {
      unawaited(_ref.read(callKitIncomingChannelProvider).endCall(id));
    }
  }
}

/// The platform seam, overridable in tests.
final callKitIncomingChannelProvider = Provider<CallKitIncomingChannel>((ref) {
  final channel = CallKitIncomingChannel();
  ref.onDispose(channel.dispose);
  return channel;
});
