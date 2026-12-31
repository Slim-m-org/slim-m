// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_rtc/rtc.dart';

import 'call_restore.dart' show forgetCallToRestore;
import 'join_ask.dart';
import 'voice_auto_rejoin.dart';
import 'voice_call_clock.dart';
import 'voice_elsewhere.dart';
import 'voice_state.dart';
import 'voice_state_access.dart';

/// Deciding whether a drop is worth rejoining, and driving the attempts.
///
/// The timer itself lives in [VoiceAutoRejoin]; this is the part that knows
/// what a drop meant and what to do about it.
class VoiceRejoin {
  VoiceRejoin(
    this._access,
    this._attempts,
    this._callClock,
    this._ref,
    this._join,
  );

  final VoiceStateAccess _access;
  final VoiceAutoRejoin _attempts;
  final VoiceCallClock _callClock;
  final Ref _ref;
  final Future<void> Function(String channelId, JoinAsk ask) _join;

  /// Whether a timeout of this account is on, so a removal is read as that timeout. A connected
  /// call ends it, since the server lets nobody timed out connect; the device's clock has no say.
  bool get timedOut => _timedOut;
  bool _timedOut = false;

  /// The server's word on this account's timeout; it can land after the drop is already shown.
  void noteTimeout(int? until) {
    _timedOut = until != null;
    final shown = _current.error;
    final bare =
        shown == VoiceDisconnect.removed.message || shown == _checkingMessage;
    final over = _current.state == VoiceSessionState.failed;
    if (!timedOut || !bare || !over || _current.joining) return;
    _attempts.cancelPending();
    _forgetCallToRestore();
    _access.state = _current.copyWith(
      error: VoiceDisconnect.timedOut.message,
      rejoining: false,
    );
  }

  void _forgetCallToRestore() => unawaited(forgetCallToRestore(_ref));

  /// The channel whose drop the SFU blamed on another device, until the room confirms or clears it.
  String? _blamedOnOtherDevice;

  /// The channel whose call another device of this account is known to hold.
  String? _heldElsewhere;

  /// The channel the server said it took this account out of for a call on another device.
  String? _movedAway;

  /// What the ended call says instead of "moved", when the server had another reason.
  String? _movedWhy;

  /// Set once the SFU blamed another device, until a call connects here again.
  bool _wasBlamed = false;

  /// Told when a call stops being this device's to end on record, so nothing forgets it later either.
  void Function()? onHeldElsewhere;

  /// Shown when this device stayed out of a call because its person took one elsewhere, over by now or not.
  static const onCallElsewhere =
      'You joined a call on another device, so this one did not rejoin.';

  /// Shown when this device stayed out of a call a moderator had removed its person from.
  static const removedFromCall = 'You were removed from this call.';

  /// Shown when this device stayed out of a call that had ended without it hearing.
  static const callEnded = 'This call has ended.';

  /// What to say when the server let this device not come back by itself, or null when [error]
  /// is about something else.
  static String? whyStaysOut(api.ConflictException error) =>
      switch (error.code) {
        api.ConflictException.onCallElsewhereCode => onCallElsewhere,
        api.ConflictException.removedFromCallCode => removedFromCall,
        api.ConflictException.callEndedCode => callEnded,
        _ => null,
      };

  /// Whether [channelId]'s place on record is not this device's to end: another device holds
  /// the call, or the SFU blamed one for the drop and nothing has cleared it yet.
  bool heldElsewhere(String? channelId) =>
      channelId != null &&
      (_heldElsewhere == channelId || _blamedOnOtherDevice == channelId);

  /// A call that connected here is this device's again.
  void connected() {
    _blamedOnOtherDevice = null;
    _heldElsewhere = null;
    _movedAway = null;
    _wasBlamed = false;
    _timedOut = false;
  }

  /// The server refused this device's own comeback to [channelId]: the account's call is elsewhere by now.
  void noteOnCallElsewhere(
    String channelId, [
    String message = onCallElsewhere,
  ]) {
    if (_current.channelId != channelId) return;
    _holdElsewhere(channelId, message);
  }

  /// Whether the server said it ended [channelId]'s call here for one on another device.
  bool movedAway(String? channelId) =>
      channelId != null && _movedAway == channelId;

  /// The server ended this device's call in [channelId] because the account joined one on another device.
  ///
  /// The frame and the SFU's drop race: a drop already shown gets its reason now, and one still to come reads it from [movedAway].
  void noteMovedAway(String channelId, {String? because}) {
    if (_current.channelId != channelId) return;
    _movedAway = channelId;
    _movedWhy = because;
    if (_current.state != VoiceSessionState.failed || _current.joining) return;
    _attempts.cancelPending();
    _holdElsewhere(
      channelId,
      because ?? VoiceDisconnect.movedToOtherDevice.message,
    );
  }

  void _holdElsewhere(String channelId, String message) {
    _forgetCallToRestore();
    _blamedOnOtherDevice = null;
    _heldElsewhere = channelId;
    onHeldElsewhere?.call();
    _callClock.forget();
    _access.state = _current.copyWith(
      error: message,
      rejoining: false,
      endedElsewhere: true,
    );
  }

  VoiceState get _current => _access.state;

  /// The channel of the automatic attempt in flight, so [join] keeps
  /// [VoiceState.rejoining] up for it instead of clearing it as it does for
  /// a person's own join, including one into another channel.
  String? autoAttemptChannel;

  /// Which SFU-decided drops are an accident rather than a decision.
  ///
  /// A lost connection, or a `removed` that the controller has already
  /// reclassified as [VoiceDisconnect.heartbeatLagEviction] because this
  /// client's own heartbeat was failing when it arrived - that is the
  /// server's stale-call sweep, not somebody's choice, and is exactly the
  /// case this project's own stale-heartbeat sweep is known to reach when a
  /// transport blip crosses `STALE_AFTER` before it clears.
  /// [VoiceDisconnect.replacedByOtherDevice] means this same account
  /// answered somewhere else, and rejoining would have two devices of one
  /// person fighting over the room. A plain [VoiceDisconnect.removed] means
  /// the server took this participant out for some other reason, which is an
  /// answer, not a question. Rejoining either would be overriding somebody.
  static bool rejoinableDrop(VoiceDisconnect dropped) =>
      dropped == VoiceDisconnect.connectionLost ||
      dropped == VoiceDisconnect.heartbeatLagEviction;

  /// Marks the call failed for an SFU-decided drop, and queues a rejoin when the drop was an accident.
  ///
  /// The SFU reports [VoiceDisconnect.replacedByOtherDevice] for this client's own reconnect
  /// overtaking its old connection as well, so that drop is rejoined unless the room lists another device.
  void endCallForDrop(VoiceDisconnect dropped) {
    final channelId = _current.channelId;
    // Read before the copyWith clears it: only a connected call is one to put back.
    final blamed =
        dropped == VoiceDisconnect.replacedByOtherDevice &&
        _current.connectedAt != null;
    final rejoinable = rejoinableDrop(dropped) || blamed;
    final wasConnected = _callClock.hold(
      _current.connectedAt,
      rejoinable: rejoinable,
    );
    final moved = dropped == VoiceDisconnect.movedToOtherDevice;
    // A decision ended these, so the next start has no call to offer back.
    if (dropped == VoiceDisconnect.removed ||
        dropped == VoiceDisconnect.timedOut ||
        moved ||
        dropped == VoiceDisconnect.replacedByOtherDevice && !blamed) {
      _forgetCallToRestore();
    }
    _blamedOnOtherDevice = blamed ? channelId : null;
    _wasBlamed = _wasBlamed || blamed;
    _heldElsewhere = moved ? channelId : null;
    if (blamed || moved) onHeldElsewhere?.call();
    _access.state = _current.copyWith(
      state: VoiceSessionState.failed,
      error: blamed
          ? _checkingMessage
          : (moved ? _movedWhy : null) ?? dropped.message,
      endedElsewhere:
          moved || dropped == VoiceDisconnect.replacedByOtherDevice && !blamed,
      clearConnectedAt: true,
    );
    if (wasConnected && rejoinable && channelId != null) {
      _scheduleAutoRejoin(channelId);
    }
  }

  /// Shown under the reconnecting banner while the room is asked who holds the call.
  static final _checkingMessage = VoiceDisconnect.heartbeatLagEviction.message;

  /// Asks the room whether another device took the call in [channelId], and ends the comeback when one did.
  ///
  /// A room that could not be read keeps the blame, and the next attempt asks again instead of joining.
  Future<bool> _replaced(String channelId) async {
    if (_blamedOnOtherDevice != channelId) return false;
    final replaced = await _ref.read(voiceReplacedCheckProvider)(channelId);
    // A newer drop while asking queued an attempt of its own.
    if (_blamedOnOtherDevice != channelId) return true;
    if (replaced == null) {
      _askAgain(channelId);
      return true;
    }
    _blamedOnOtherDevice = null;
    if (!replaced || _current.channelId != channelId) return false;
    _heldElsewhere = channelId;
    _callClock.forget();
    _forgetCallToRestore();
    _access.state = _current.copyWith(
      error: VoiceDisconnect.replacedByOtherDevice.message,
      rejoining: false,
      endedElsewhere: true,
    );
    return true;
  }

  void _askAgain(String channelId) {
    // A hang-up or a join made by hand while the room was asked is the newer word.
    if (_current.channelId != channelId || _current.joining) return;
    _scheduleAutoRejoin(channelId);
    if (_current.rejoining) return;
    _access.state = _current.copyWith(
      error: VoiceDisconnect.connectionLost.message,
    );
  }

  /// Queues the next attempt and records whether there was one to queue, so
  /// [VoiceState.rejoining] is true exactly while an attempt is pending or in
  /// flight and false the moment the budget runs out - which is when the
  /// manual "Try again" becomes the honest thing to show.
  void _scheduleAutoRejoin(String channelId) {
    _watchSyncForRejoin();
    final queued = _attempts.schedule(
      () => unawaited(_attemptAutoRejoin(channelId)),
    );
    _access.state = _current.copyWith(rejoining: queued);
  }

  /// Retries at once when the websocket comes back, keeping the timer as the
  /// fallback: the socket returning is the first sign the network is usable,
  /// and waiting out a 30s tail after that strands the call.
  void _watchSyncForRejoin() {
    _attempts.watchSync(_ref, () {
      final channelId = _current.channelId;
      if (channelId != null) unawaited(_attemptAutoRejoin(channelId));
    });
  }

  /// Joins the call in [channelId] again now, as after a drop, because it cannot go on as it is.
  Future<void> joinAgain(String channelId) => _attemptAutoRejoin(channelId);

  /// One attempt, and the decision about the next one.
  ///
  /// Chained from its own outcome rather than from the session's state
  /// stream, because the common failure here never reaches that stream: with
  /// the network still down, [join] fails on the `/voice/token` request and
  /// sets [VoiceSessionState.failed] itself, without the SFU ever having been
  /// contacted to drop us.
  Future<void> _attemptAutoRejoin(String channelId) async {
    // A hang-up or another channel already moved on; this attempt is not about that call.
    if (_current.channelId != channelId) return;
    // Another device's call by now, or one the server ended here.
    if (_heldElsewhere == channelId || movedAway(channelId)) return;
    if (await _replaced(channelId)) return;
    // A join made by hand while the room was asked is the call now.
    if (_current.channelId != channelId || _current.joining) return;
    autoAttemptChannel = channelId;
    try {
      await _join(
        channelId,
        JoinAsk.comeback(
          uncheckedMessage: _wasBlamed
              ? VoiceDisconnect.replacedByOtherDevice.message
              : VoiceDisconnect.connectionLost.message,
        ),
      );
    } finally {
      autoAttemptChannel = null;
    }
    if (_current.channelId != channelId) return;
    if (_current.state == VoiceSessionState.connected) return;
    if (_heldElsewhere == channelId) return;
    // A refusal that cannot change (forbidden, no voice, insecure SFU) is the person's to act on.
    if (!_current.retryable) {
      _forgetCallToRestore();
      _access.state = _current.copyWith(rejoining: false);
      return;
    }
    _scheduleAutoRejoin(channelId);
  }
}
