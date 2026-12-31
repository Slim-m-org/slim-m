// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The engine every call runs on, covering what livekit_client 2.13.2 leaves
/// undone when the signal socket drops around a publish (see decision 0075)
/// or a leave closes the engine mid-connect.
library;

// ignore_for_file: invalid_use_of_internal_member

import 'dart:async';
import 'dart:math' show Random;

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

import 'call_return.dart';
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
    CallReturn? comeback,
    this.askLimit = const Duration(seconds: 10),
    this.askPauses = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 7),
    ],
    Duration stuckOfferGrace = kStuckOfferGrace,
    @visibleForTesting bool Function()? signalLive,
    HostReach reach = quietReach,
  }) : comeback = comeback ?? CallReturn() {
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
      () {
        if (this.comeback.over) return;
        unawaited(attemptReconnect(
          lk_internal.ClientDisconnectReason.reconnectRetry,
        ));
      },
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

  /// Ended by a hang-up, and asked before this engine joins the call again from the start.
  final CallReturn comeback;

  /// How long one question may take before it counts as unanswered.
  final Duration askLimit;

  /// The pauses between questions while the call still runs; the last one repeats.
  final List<Duration> askPauses;

  bool _restarting = false;

  /// The answer of the attempt under way, so a region failover does not ask twice.
  String? _answer;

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
        _dial(
          token,
          (answer) => super.connect(
            url,
            answer,
            connectOptions: connectOptions,
            roomOptions: roomOptions,
            fastConnectOptions: fastConnectOptions,
            regionUrlProvider: regionUrlProvider,
          ),
        ),
        left.future.then<void>((_) => throw const CallClosedWhileConnecting()),
      ]);
    } finally {
      await stopWatching();
    }
  }

  /// livekit reconnects with the token it holds and the server never hears of it: somebody who
  /// hung up, or took the call on another device, would walk back in. The SFU resumes by identity
  /// alone, so even a resume can take the other device's connection.
  ///
  /// False once nothing may be dialled; throws while nobody can say and the media is gone too.
  Future<bool> _mayReturn() async {
    final ask = comeback.ask;
    if (ask == null) return true;
    final answer = _answer ??= await _answerTo(ask);
    if (comeback.over || isClosed) return false;
    if (answer == null) {
      await _stayOut();
      return false;
    }
    token = answer;
    return true;
  }

  /// Media flows on without the signal socket, so a server that restarts costs nobody the call:
  /// it is asked for as long as that lasts, and only then do livekit's own ten attempts count.
  Future<String?> _answerTo(AskBeforeRestart ask) async {
    for (var asked = 0;; asked++) {
      try {
        return await ask(token!).timeout(askLimit);
      } on Object {
        if (comeback.over || isClosed) return null;
        if (!await _mediaFlows()) rethrow;
      }
      final pause = askPauses[asked.clamp(0, askPauses.length - 1)];
      // Spread out, so a whole Space does not ask a server that just came back at once.
      await Future<void>.delayed(pause * (1 + Random().nextDouble() / 4));
      if (comeback.over || isClosed) return null;
    }
  }

  Future<bool> _mediaFlows() async {
    try {
      return await primary?.pc.getConnectionState() ==
          rtc.RTCPeerConnectionState.RTCPeerConnectionStateConnected;
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'Read no connection state; the connection is likely closed',
        error,
        stack,
      );
      return false;
    }
  }

  /// Ends the call here, which the room reports as a disconnect.
  Future<void> _stayOut() async {
    if (signalClient.connectionState == lk.ConnectionState.connected) {
      await signalClient.sendLeave();
    }
    await signalClient.cleanUp();
    await disconnect(reason: lk.DisconnectReason.disconnected);
  }

  /// A first connect dials the token it was given; a restart asks first.
  Future<void> _dial(
    String given,
    Future<void> Function(String token) dial,
  ) async {
    if (!_restarting) return dial(given);
    if (!await _mayReturn()) throw const CallClosedWhileConnecting();
    await dial(token!);
  }

  @override
  Future<void> restartConnection({String? regionUrl}) async {
    if (comeback.over) return;
    if (regionUrl == null) {
      _answer = null;
      // Asked before livekit takes down media that still flows.
      if (await _mediaFlows() && !await _mayReturn()) return;
    }
    _restarting = true;
    try {
      await super.restartConnection(regionUrl: regionUrl);
    } finally {
      _restarting = false;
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
    if (comeback.over) return;
    if (await pendingOffer(publisher?.pc) != null) {
      fullReconnectOnNext = true;
      throw lk.NegotiationError(
        'an offer was unanswered when the signal connection dropped',
      );
    }
    _answer = null;
    if (!await _mayReturn()) return;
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
