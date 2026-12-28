// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The engine every call runs on, covering what livekit_client 2.13.2 leaves
/// undone when the signal socket drops around a publish (see decision 0075)
/// or a leave closes the engine mid-connect.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/core/engine.dart' as lk_engine;
// ignore: implementation_imports
import 'package:livekit_client/src/internal/events.dart' as lk_events;
// ignore: implementation_imports
import 'package:livekit_client/src/proto/livekit_models.pb.dart' as lk_models;
// ignore: implementation_imports
import 'package:livekit_client/src/proto/livekit_rtc.pb.dart' as lk_rtc;
// ignore: implementation_imports
import 'package:livekit_client/src/support/region_url_provider.dart'
    as lk_region;
// ignore: implementation_imports
import 'package:livekit_client/src/types/internal.dart' as lk_internal;
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'call_seal.dart';
import 'guarded_connectivity.dart';
import 'owed_offer.dart';
import 'publish_withdrawal.dart';
import 'reach_return.dart';
import 'readable_failure.dart';
import 'sealed_codecs.dart';
import 'signal_route.dart';
import 'stereo_share_engine.dart';
import 'stuck_offer.dart';

class CallEngine extends lk_engine.Engine {
  CallEngine({
    required super.roomOptions,
    super.peerConnectionCreate,
    super.signalClient,
    super.connectOptions = const lk.ConnectOptions(),
    this.seal,
    Duration stuckOfferGrace = kStuckOfferGrace,
    @visibleForTesting bool Function()? signalLive,
    HostReach reach = quietReach,
  }) {
    final live = signalLive ?? _signalLive;
    _stuckOffer = StuckOfferWatch(
      pendingOffer: () => pendingOffer(publisher?.pc),
      signalLive: live,
      escalate: _restartForStuckOffer,
      grace: stuckOfferGrace,
    );
    _owedOffer = OwedOfferWatch(
      parked: () => publisher?.renegotiate ?? false,
      answered: () async => live() && await _publisherIsStable(),
      send: _sendOwedOffer,
    );
    events.on<lk_events.EngineResumedEvent>((_) => _stuckOffer.watch());
    _reachReturn = ReachReturn(
      () => attemptReconnect(lk_internal.ClientDisconnectReason.reconnectRetry),
      reach: reach,
    );
    events
      ..on<lk_events.EngineAttemptReconnectEvent>(_watchReach)
      ..on<lk_events.EngineResumingEvent>((_) => _reachReturn.cancel())
      ..on<lk_events.EngineFullRestartingEvent>((_) => _reachReturn.cancel())
      ..on<lk_events.EngineClosingEvent>((_) {
        _reachReturn.cancel();
        _endDial();
      });
    onDispose(() async {
      _endDial();
      _stuckOffer.cancel();
      _owedOffer.cancel();
      _reachReturn.cancel();
    });
  }

  /// What encrypts this call's media; null in a call that is not encrypted.
  final CallSeal? seal;

  /// LiveKit lets a dial run on after a leave, and it landed as somebody who had hung up.
  void _endDial() {
    if (signalClient case final RoutedSignalClient client) client.endDial();
  }

  bool _signalLive() =>
      !isClosed && signalClient.connectionState == lk.ConnectionState.connected;

  /// A closed engine reconnects no further, so the room must hear the disconnect that closed it.
  ///
  /// `Room` drops an engine disconnect while a full reconnect runs, so a leave closing the engine mid-restart left a dead call on screen.
  @override
  bool get isFullReconnectInProgress =>
      !isClosed && super.isFullReconnectInProgress;

  late final StuckOfferWatch _stuckOffer;
  late final OwedOfferWatch _owedOffer;
  late final ReachReturn _reachReturn;

  /// livekit pauses up to 8 s between two attempts, which is silence once the network is back.
  void _watchReach(lk_events.EngineAttemptReconnectEvent event) {
    final to = Uri.tryParse(url ?? '');
    if (to == null || event.nextRetryDelaysInMs < 1000) return;
    unawaited(_reachReturn.watch(to));
  }

  @override
  Future<void> negotiate({bool? iceRestart}) async {
    await super.negotiate(iceRestart: iceRestart);
    if (publisher != null) _owedOffer.watch();
  }

  Future<bool> _publisherIsStable() async {
    try {
      return await publisher?.pc.getSignalingState() ==
          rtc.RTCSignalingState.RTCSignalingStateStable;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Read no signaling state; the connection is likely closed',
        error,
        stack,
      );
      return false;
    }
  }

  /// Takes over the parked offer, so livekit cannot send it a second time.
  void _sendOwedOffer() {
    AppLog.warning(
      LogTag.voice,
      'An offer was left waiting for an answer that had arrived; sending it',
    );
    publisher!
      ..renegotiate = false
      ..negotiate(null);
  }

  /// Dials [url], ending at once in [CallClosedWhileConnecting] when the engine closes mid-connect, as a leave does.
  ///
  /// livekit's own connect waits out its timeouts, 10 s each, after the engine closed, and the next join queued behind it.
  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
    lk_region.RegionUrlProvider? regionUrlProvider,
  }) async {
    GuardedConnectivity.dialling(Uri.tryParse(url));
    final left = Completer<void>();
    final stopWatching = events.on<lk_events.EngineClosingEvent>((_) {
      if (!left.isCompleted) left.complete();
    });
    try {
      await Future.any([
        super.connect(
          url,
          token,
          connectOptions: connectOptions,
          roomOptions: roomOptions,
          fastConnectOptions: fastConnectOptions,
          regionUrlProvider: regionUrlProvider,
        ),
        left.future.then<void>((_) => throw const CallClosedWhileConnecting()),
      ]);
    } finally {
      await stopWatching();
    }
  }

  /// A publish whose answer never comes may already be sending: its sender is
  /// taken off the publisher, so nothing leaves that no publication can mute.
  @override
  Future<lk_models.TrackInfo> addTrack(lk_rtc.AddTrackRequest req) async {
    markShareAudioStereo(req);
    if (seal != null) {
      req.encryption = lk_models.Encryption_Type.GCM;
      refuseOpenCodecs([for (final codec in req.simulcastCodecs) codec.codec]);
    }
    try {
      final track = await super.addTrack(req);
      if (seal != null) {
        refuseOpenCodecs([for (final codec in track.codecs) codec.mimeType]);
      }
      return track;
    } catch (_) {
      await _withdraw(req.cid);
      rethrow;
    }
  }

  Future<void> _withdraw(String cid) async {
    final pc = publisher?.pc;
    if (pc == null) return;
    try {
      if (!await withdrawSender(pc, cid)) return;
      AppLog.warning(
        LogTag.voice,
        'A publish got no answer; took its track off the connection',
      );
      await negotiate();
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Could not take a failed publish off the connection',
        error,
        stack,
      );
    }
  }

  /// An offer still unanswered when a resume starts lost its answer with the
  /// socket, and the SDK's resume cannot recover from that: restart instead.
  @override
  Future<void> resumeConnection(
    lk_internal.ClientDisconnectReason reason, {
    lk_models.ReconnectReason? reconnectReason,
  }) async {
    if (await pendingOffer(publisher?.pc) != null) {
      fullReconnectOnNext = true;
      throw lk.NegotiationError(
        'an offer was unanswered when the signal connection dropped',
      );
    }
    await _untilSignalLost(
      () => super.resumeConnection(reason, reconnectReason: reconnectReason),
    );
  }

  /// Ends [resume] once the server sends it away or the new socket closes.
  ///
  /// A restarted server knows no call to resume and says so, which LiveKit
  /// ignores while an attempt runs: it sat out its full 10 s first.
  Future<void> _untilSignalLost(Future<void> Function() resume) async {
    final lost = Completer<void>();
    var dialled = false;
    void lose(Object _) {
      if (dialled && !lost.isCompleted) lost.complete();
    }

    final stop = [
      signalClient.events
          .on<lk_events.SignalConnectedEvent>((_) => dialled = true),
      signalClient.events.on<lk_events.SignalLeaveEvent>(lose),
      signalClient.events.on<lk_events.SignalDisconnectedEvent>(lose),
    ];
    try {
      await Future.any([
        resume(),
        lost.future.then<void>((_) {
          // The lost resume still runs; a restart clears it away, a second resume would run beside it.
          fullReconnectOnNext = true;
          throw lk.ConnectException(
            'the server ended the resume',
            reason: lk.ConnectionErrorReason.InternalError,
          );
        }),
      ]);
    } finally {
      for (final cancel in stop) {
        unawaited(cancel());
      }
    }
  }

  /// The offer out when a resume finished is still out: it went to the dead
  /// socket, and livekit waits on its answer before it negotiates again.
  void _restartForStuckOffer() {
    if (isClosed) return;
    AppLog.warning(
      LogTag.voice,
      'An offer sent before a resume was never answered; restarting the connection',
    );
    fullReconnectOnNext = true;
    unawaited(
      handleReconnect(
        lk_internal.ClientDisconnectReason.negotiationFailed,
        reconnectReason: lk_models.ReconnectReason.RR_UNKNOWN,
      ),
    );
  }
}

/// The engine closed while it was still connecting: a leave took its room, or the SFU sent this client away.
class CallClosedWhileConnecting implements Exception, ReadableFailure {
  const CallClosedWhileConnecting();

  @override
  String toString() => 'The call closed before it finished connecting.';
}
