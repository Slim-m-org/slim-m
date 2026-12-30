// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Ringing the other side of a DM call, and reacting to an incoming ring,
/// an answer, a decline, or a timeout.
///
/// Three choices this feature makes, stated here rather than left implicit:
///
/// - **The ring timeout is entirely server-owned** (`voice::ring::RING_TIMEOUT`
///   in `crates/slimm-server`, 30 seconds today). This controller never runs
///   its own client-side timer; it only reacts to the `call.ring_ended` frame
///   the server publishes once its own timeout fires, so the caller's own
///   call is torn down by the same authority that decided the ring was over,
///   never by a client clock that could drift from it.
/// - **A missed or declined call leaves no trace in the conversation.**
///   No system message is written, so this feature needed no migration and
///   adds no new moderation surface; a transcript of who called whom is a
///   deliberate absence, not an oversight.
/// - **Do not disturb blocks a ring outright**, on the server, so it never
///   reaches this controller. Quiet hours do not narrow a ring. "Nothing" for
///   the conversation or the account does, by `MessageAlertPolicy.callRings`,
///   since the live frame still arrives. See `push::call_ring`'s own module
///   doc on the server for why the schedule is not consulted.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

import '../../../routing/router.dart';
import '../../../routing/router_position.dart';
import '../../accounts/providers/account_providers.dart';
import '../../messages/providers/message_alert_policy.dart';
import 'dm_call.dart';
import '../../channels/providers/ensure_dm_channel.dart';
import '../../../providers/app_lifecycle.dart' show phonePutAwayProvider;
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import 'dm_call_ring_blocks.dart';
import 'dm_call_ring_outgoing.dart';
import 'dm_call_ring_reconnect.dart';
import 'dm_call_ring_state.dart';
import 'dm_call_ring_system_call.dart';
import 'join_press.dart';
import 'voice_controller.dart';
import 'voice_flags.dart';

export 'dm_call_ring_state.dart';
export 'dm_call_ring_system_call.dart' show callKitIncomingChannelProvider;

class DmCallRingController extends StateNotifier<DmCallRingState> {
  DmCallRingController(this._ref) : super(const DmCallRingState()) {
    _sub = _ref.read(liveEventsProvider).listen(_onEvent);
    systemCall.listen();
    _ref.listen<String?>(voiceControllerProvider.select((s) => s.channelId), (
      previous,
      next,
    ) {
      if (previous != null && next == null) systemCall.onCallLeft();
      if (next != null) _forgetLastOutgoingEnd(next);
    });
    // Only a join that connected answers the ring; one that fails leaves it to answer.
    _ref.listen<String?>(
      voiceControllerProvider.select(
        (s) => s.state == VoiceSessionState.connected ? s.channelId : null,
      ),
      (_, next) {
        if (next != null) _joinedCall(next);
      },
    );
    _ref.listen<VoiceState>(voiceControllerProvider, (_, _) {
      _reconnect.settleOutgoing(stillCalling: _outgoing.stillCalling);
    });
  }

  final Ref _ref;
  late final StreamSubscription<api.ServerEvent> _sub;
  late final _outgoing = DmCallRingOutgoing(
    _ref,
    read: () => state,
    write: (next) => state = next,
    isMounted: () => mounted,
  );

  /// Starts ringing the other side of [channelId]'s call.
  Future<void> startOutgoingRing(String channelId) =>
      _outgoing.start(channelId);

  late final DmCallRingSystemCall systemCall = DmCallRingSystemCall(
    DmCallRingSystemCallHost(
      ref: _ref,
      read: () => state,
      write: (next) => state = next,
      isMounted: () => mounted,
      decline: decline,
      ensureChannelLoaded: (channelId) => ensureChannelLoaded(channelId),
      hangUpIfStillOn: _outgoing.hangUpIfStillOn,
      otherAccounts: () => _onOtherAccounts.map((c) => c.systemCall),
      systemCallOn: (container) =>
          container.read(dmCallRingControllerProvider.notifier).systemCall,
    ),
  );

  late final _reconnect = DmCallRingReconnect(
    DmCallRingReconnectHost(
      read: () => state,
      write: (next) => state = next,
      isMounted: () => mounted,
      listIncoming: _outstandingThatRing,
      restorable: _restorable,
      dropIncoming: _dropIncoming,
      onRestored: (channelId) {
        systemCall.takeOverSystemRing();
        unawaited(ensureChannelLoaded(channelId));
      },
    ),
    ringTimeout: DmCallRingSystemCall.answerWindow,
  );

  /// The other accounts' controllers, those that exist already.
  Iterable<DmCallRingController> get _onOtherAccounts sync* {
    final host = _ref.read(accountHostProvider);
    if (host == null) return;
    for (final other in host.accounts) {
      final there = other.container;
      if (identical(there, _ref.container)) continue;
      if (!there.exists(dmCallRingControllerProvider)) continue;
      yield there.read(dmCallRingControllerProvider.notifier);
    }
  }

  /// This device is in [channelId]'s call now: a ring for it is answered here,
  /// on the system call screen too, and an earlier unanswered ring is old news.
  void _joinedCall(String channelId) {
    if (state.incoming?.channelId == channelId) _dropIncoming();
  }

  void _forgetLastOutgoingEnd(String channelId) {
    if (state.lastOutgoingEnd?.channelId == channelId) {
      state = state.copyWith(clearLastOutgoingEnd: true);
    }
  }

  void _onEvent(api.ServerEvent event) {
    switch (event) {
      case api.CallRinging(:final channelId, :final ringId, :final callerId):
        unawaited(
          _onRinging(
            IncomingDmCallRing(
              channelId: channelId,
              ringId: ringId,
              callerId: callerId,
            ),
          ),
        );
      case api.CallRingEnded(:final channelId, :final ringId, :final outcome):
        _onRingEnded(channelId, ringId, outcome);
      default:
        break;
    }
  }

  /// `call.ringing` reaches only the callees, but a server older than that
  /// also sent it to the caller, so this still skips its own ring.
  ///
  /// A silenced conversation's ring is not held at all: the call shows on its
  /// row and button, where it can be joined. An answer already given on the
  /// system call screen is not asked about.
  Future<void> _onRinging(IncomingDmCallRing ring) async {
    final selfId = _ref.read(apiProvider).session.tokens?.userId;
    if (ring.callerId == selfId || ring.ringId == systemCall.answeredRingId) {
      return;
    }
    if (_blocks.isBlocked(ring.callerId)) return;
    if (!systemCall.answerIsFresh) {
      final rings = await _rings(ring.channelId);
      if (!mounted || !rings || _outgoing.hasEnded(ring.ringId)) return;
      if (ring.ringId == systemCall.answeredRingId) return;
    }
    final inThatCall =
        _ref.read(voiceControllerProvider).channelId == ring.channelId;
    if (inThatCall && !systemCall.answerIsFresh) return;
    final stale =
        state.callKit == CallKitPhase.answered && !systemCall.answerIsFresh;
    state = state.copyWith(
      incoming: ring,
      callKit: stale ? CallKitPhase.none : null,
    );
    if (systemCall.answerIsFresh) {
      unawaited(systemCall.answer(ring));
    } else {
      systemCall.takeOverSystemRing();
      unawaited(ensureChannelLoaded(ring.channelId));
    }
  }

  Future<bool> _rings(String channelId) =>
      _ref.read(messageAlertPolicyProvider).callRings(channelId);

  Future<List<api.OutstandingDmCallRing>> _outstandingThatRing() async {
    final rings = await _ref.read(apiProvider).listIncomingDmCallRings();
    return [
      for (final ring in rings)
        if (await _rings(ring.channelId)) ring,
    ];
  }

  /// Clears whichever local ring state [ringId] belongs to. For an outgoing
  /// ring that ended in [api.CallOutcome.declined] or
  /// [api.CallOutcome.timedOut] - the two outcomes where the callee
  /// never joins - this also hangs up the caller's own call, already
  /// connected while it rang (`dm_call_button.dart`), rather than leaving it
  /// running alone: exactly the resource-waste problem this feature exists
  /// to close. [api.CallOutcome.answered] and
  /// [api.CallOutcome.canceled] need nothing further here.
  void _onRingEnded(String channelId, String ringId, api.CallOutcome outcome) {
    _outgoing.remember(ringId, outcome);
    final lastEnd = state.lastOutgoingEnd;
    if (outcome == api.CallOutcome.answered &&
        lastEnd?.channelId == channelId &&
        lastEnd?.ringId != ringId) {
      state = state.copyWith(clearLastOutgoingEnd: true);
    }
    if (state.incoming?.ringId == ringId) {
      state = state.copyWith(clearIncoming: true, callKit: CallKitPhase.none);
      systemCall.end();
    } else if (ringId == systemCall.answeredRingId &&
        outcome != api.CallOutcome.answered) {
      systemCall.end();
    }
    _outgoing.settle(ringId, outcome);
  }

  /// Clears the incoming ring without declining it: the accept path, where the
  /// join's first heartbeat is what the server treats as answering.
  void dismissIncoming() {
    if (mounted) state = state.copyWith(clearIncoming: true);
  }

  /// The DM must be in the local store before anything routes to it.
  @visibleForTesting
  Future<void> ensureChannelLoaded(String channelId) =>
      ensureDmChannelLoaded(_ref, channelId);

  /// Accepts an incoming ring and opens its call. In another call it switches at once, as the system call screen does.
  /// Somebody who went elsewhere while the DM was still loading is rung again instead.
  Future<void> accept(IncomingDmCallRing ring) async {
    final (press, router) = (JoinPress(), _ref.read(routerProvider));
    final from = routerPosition(router);
    final voice = VoiceFlags.from(_ref.read(voiceControllerProvider));
    final switching = callBusyElsewhere(voice, ring.channelId);
    dismissIncoming();
    await ensureChannelLoaded(ring.channelId);
    if (!mounted) return;
    final here =
        routerPosition(router) == from ||
        channelOnTop(router) == ring.channelId;
    if (!press.isFresh && (!here || _ref.read(phonePutAwayProvider))) {
      if (!_outgoing.hasEnded(ring.ringId)) {
        state = state.copyWith(incoming: ring);
      }
      return;
    }
    // Started right before the page changes, so it finds this call under way instead of asking to switch.
    if (switching) {
      unawaited(
        _ref.read(voiceControllerProvider.notifier).join(ring.channelId),
      );
    }
    openDmCall(_ref, ring.channelId);
  }

  /// Declines an incoming ring.
  Future<void> decline(IncomingDmCallRing ring) async {
    dismissIncoming();
    try {
      await _ref.read(apiProvider).declineDmCallRing(ring.channelId);
    } on api.ApiException catch (error, stack) {
      api.reportFailure(api.LogTag.voice, 'decline the call', error, stack);
      // Best-effort: this ring times out on the caller's own side regardless.
    }
  }

  /// Forgets every ring, for a session that ended.
  void clear() {
    if (!mounted) return;
    _reconnect.forget();
    state = DmCallRingState(
      callKit: state.callKit,
      lastOutgoingEnd: state.lastOutgoingEnd,
    );
  }

  /// Keeps both rings across a reconnect; see [DmCallRingReconnect].
  /// [SyncController.start] calls this on every (re)connect.
  void holdForReconnect() {
    if (mounted) _reconnect.hold();
  }

  /// Reads back the rings still waiting on this account once the socket is
  /// live: a `call.ringing` frame sent while it was down is never replayed.
  Future<void> restoreAfterLive() {
    return systemCall.retryAnswer() ?? _reconnect.settleIncoming();
  }

  bool _restorable(api.OutstandingDmCallRing ring) {
    final selfId = _ref.read(apiProvider).session.tokens?.userId;
    final inThatCall =
        _ref.read(voiceControllerProvider).channelId == ring.channelId;
    return ring.callerId != selfId &&
        ring.ringId != systemCall.answeredRingId &&
        !_outgoing.hasEnded(ring.ringId) &&
        !_blocks.isBlocked(ring.callerId) &&
        !inThatCall &&
        !systemCall.answerIsFresh;
  }

  late final _blocks = DmCallRingBlocks(
    _ref,
    incomingCaller: () => state.incoming?.callerId,
    dropIncoming: _dropIncoming,
  );

  void _dropIncoming() {
    final callKitRinging = state.callKit == CallKitPhase.ringing;
    state = state.copyWith(
      clearIncoming: true,
      callKit: callKitRinging ? CallKitPhase.none : null,
    );
    if (callKitRinging) systemCall.end();
  }

  @override
  void dispose() {
    _reconnect.forget();
    systemCall.dispose();
    unawaited(_sub.cancel());
    super.dispose();
  }
}

final dmCallRingControllerProvider =
    StateNotifierProvider<DmCallRingController, DmCallRingState>(
      (ref) => DmCallRingController(ref),
    );
