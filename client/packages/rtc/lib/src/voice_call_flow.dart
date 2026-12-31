// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The lifecycle of a voice call: join, leave, the room's events and the
/// teardown every call-ending path runs.
library;

import 'dart:async';

import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_api/api.dart'
    show AppLog, LogLevel, LogTag, ignoreError, reportFailure;

import 'audio_event_scope.dart';
import 'audio_gain.dart' as rtc_gain;
import 'call_seal.dart';
import 'join_failure.dart';
import 'join_timings.dart';
import 'video_orphans.dart';
import 'voice_disconnect_reason.dart';
import 'voice_audio_session.dart';
import 'voice_first_audio.dart';
import 'voice_models.dart';
import 'voice_reconnect_tracker.dart';
import 'voice_roster_snapshot.dart';
import 'voice_session_core.dart';
import 'voice_teardown_step.dart';

/// How long a hang-up waits for the SFU to acknowledge the leave it was sent.
///
/// livekit waits 10 s for its engine to report the disconnect and misses the
/// report when a reconnect attempt is running, so without a bound of its own
/// a hang-up during an outage stayed on screen for those 10 s. The room is
/// disposed either way, which is what closes the connections.
const kLeaveGoodbyeWait = Duration(seconds: 2);

/// The longest a join waits for a leave still tearing down; see [VoiceCallFlow.join].
const kJoinWaitsForLeave = Duration(seconds: 5);

/// Owns the room, the call's state and its generation, and orders the
/// teardown; every other part of the call is reached through [VoiceSessionCore].
class VoiceCallFlow {
  VoiceCallFlow(this._core) {
    _core.healthWatch.health.reconnect
      ..log = _core.diag
      ..restarting.addListener(_onReconnectingChanged);
  }

  final VoiceSessionCore _core;
  final _states = StreamController<VoiceSessionState>.broadcast();
  final _restarts = StreamController<void>.broadcast();
  final _publishPermission = StreamController<bool>.broadcast();

  /// The room of the call in progress; cleared synchronously when one ends.
  lk.Room? room;
  lk.Room? _connectedRoom;
  VoiceSessionState state = VoiceSessionState.idle;

  /// Whether [room]'s connect has returned, so a microphone can be published into it.
  bool get roomConnected => room != null && identical(room, _connectedRoom);
  bool disposed = false;

  /// Why the last call ended, when the SFU ended it rather than this client.
  VoiceDisconnect? lastDisconnect;

  /// Whether the call the SFU just ended was sharing a screen, read before the roster emptied.
  bool droppedWhileSharing = false;

  // room.events.listen returns a canceller, not a StreamSubscription.
  lk.CancelListenFunc? _cancelEvents;
  void Function()? _stopArrivalWatch;

  /// The in-flight join, so a second call serializes behind it; see [join].
  Future<void>? _joining;

  /// The leave still tearing down, which the next join waits for; see [join].
  Future<void>? _leaving;

  /// Bumped by every join and every leave, so a teardown still unwinding can
  /// tell that a newer call has taken this session over; see [leave].
  int _generation = 0;

  /// Counts the calls begun; a teardown left running past the next join must not touch what that call owns.
  int _callEpoch = 0;

  /// Counts the hang-ups asked, so a join still queued can tell one came after it; see [join].
  int _leavesAsked = 0;

  Stream<VoiceSessionState> get states => _states.stream;

  /// A full restart the call came back from; see [VoiceSession.transportRestarts].
  Stream<void> get restarts => _restarts.stream;

  /// Whether the SFU lets this client publish, each time it changes mid-call.
  Stream<bool> get publishPermission => _publishPermission.stream;

  /// Joins a room with a server-minted token, encrypted with [seal] when there is one; [canPublish] only stops a listen-only join from opening the microphone, and rejoining leaves the old connection first.
  /// Overlapping calls serialize, so a second tap or a channel switch mid-connect waits and the state ends as the last caller asked.
  /// A join also waits, up to [kJoinWaitsForLeave], for a leave still tearing down: livekit's cleanup of that room stops the platform audio session.
  /// A leave asked after this join, while it still waits its turn, is the newer ask: the join then opens nothing.
  Future<void> join({
    required String url,
    required String token,
    bool microphoneEnabled = true,
    bool cameraEnabled = false,
    bool canPublish = true,
    CallAudioPlan audio = CallAudioPlan.standard,
    CallSeal? seal,
  }) {
    final leavesAtAsk = _leavesAsked;
    final previous = _joining ?? Future<void>.value();
    final current = previous
        .catchError(ignoreError(LogTag.voice,
            'An earlier call setup step failed; it was already reported'))
        .then(
          (_) => _join(
            url: url,
            token: token,
            microphoneEnabled: microphoneEnabled,
            cameraEnabled: cameraEnabled,
            canPublish: canPublish,
            audio: audio,
            seal: seal,
            leavesAtAsk: leavesAtAsk,
          ),
        );
    _joining = current.whenComplete(() {
      if (identical(_joining, current)) _joining = null;
    });
    return current;
  }

  /// Leaves the call and resets deafen and mutes with it. Safe to call when not in one.
  ///
  /// A leave a newer join took over, past [kJoinWaitsForLeave], resets nothing: that join made the resets.
  Future<void> leave() {
    _leavesAsked++;
    final ending = _end(replaced: false);
    final settled = ending.catchError(ignoreError(
        LogTag.voice, 'A leave failed; whoever asked for it has the error'));
    _leaving = settled;
    unawaited(settled.whenComplete(() {
      if (identical(_leaving, settled)) _leaving = null;
    }));
    return ending;
  }

  /// [replaced] is a join taking over a call nobody left, which keeps deafen and local mutes:
  /// a rejoin after a drop, or a switch, must not start playing a call its listener silenced.
  Future<void> _end({required bool replaced}) async {
    final generation = ++_generation;
    await _teardown();
    if (generation != _generation) return;
    _resetForNewCall(replaced: replaced);
  }

  void _resetForNewCall({required bool replaced}) {
    _core.roster.set(const []);
    _core.listener.resetForNewCall(replaced: replaced);
    // Gain deliberately survives: somebody you turned down stays turned down.
    lastDisconnect = null;
    droppedWhileSharing = false;
    _core.video.resetForNewCall();
    _setState(VoiceSessionState.idle);
  }

  /// Waits for a leave still tearing down; one that outlasts the wait is taken
  /// over, with the resets it would have made on reaching idle.
  Future<void> _afterLeave() async {
    final leaving = _leaving;
    if (leaving == null) return;
    try {
      await leaving.timeout(kJoinWaitsForLeave);
    } on TimeoutException {
      _core.diag('The last call was still closing; joining anyway',
          level: LogLevel.warning);
      if (identical(_leaving, leaving)) _leaving = null;
      _resetForNewCall(replaced: false);
    }
  }

  Future<void> dispose() async {
    if (disposed) return;
    disposed = true;
    _core.video.dispose();
    _core.share.dispose();
    await _core.stall.dispose();
    await _core.stats.sampler.dispose();
    _core.healthWatch.health.dispose();
    _core.joinTimings.finish();
    _core.joinProbe.dispose();
    // After `_teardown`, or its own `resetFacing()` writes past disposal.
    await _teardown();
    await _core.camera.dispose();
    await _core.micGate.dispose();
    await _core.micRecovery.dispose();
    _core.readiness.release.dispose();
    await _core.micGate.gate.dispose();
    await _core.roster.dispose();
    await _states.close();
    await _restarts.close();
    await _publishPermission.close();
  }

  Future<void> _join({
    required String url,
    required String token,
    required bool microphoneEnabled,
    required bool cameraEnabled,
    required bool canPublish,
    required CallAudioPlan audio,
    required CallSeal? seal,
    required int leavesAtAsk,
  }) async {
    // A leave asked while this queued behind another join is the newer ask.
    if (disposed || leavesAtAsk != _leavesAsked) return;
    await _afterLeave();
    if (disposed || leavesAtAsk != _leavesAsked) return;
    _core.readiness.mayPublish = canPublish;
    if (room != null) await _end(replaced: true);
    // Claims the session past the leave above, whose own guard has run by now.
    _generation++;
    _callEpoch++;
    // A leave this join superseded never reached idle, which is what ends the old call's health.
    _core.healthWatch.glitchWatch.finish();

    lastDisconnect = null;
    droppedWhileSharing = false;
    _setState(VoiceSessionState.connecting);
    final generation = _generation;
    await _core.devices.readyToJoin(opensMic: canPublish && microphoneEnabled);
    if (disposed || generation != _generation) return;
    final sessionTaken = _core.audioSession.begin(audio);
    final sessionOwner = _core.audioSession.epoch;
    await sessionTaken;
    if (disposed || generation != _generation) {
      // The leave ran before the session was taken; a stuck hand-back must not hold the next join.
      unawaited(_core.audioSession.end(owner: sessionOwner));
      return;
    }
    _core.returns.next();
    final joining =
        seal == null ? _core.createRoom() : _core.createSealedRoom(seal);
    room = joining;
    _listen(joining);
    _core.setupLog.start();
    try {
      if (seal != null) {
        await seal.ready();
        if (!identical(room, joining)) return;
      }
      _core.joinTimings.mark(JoinStage.connectStarted);
      _core.healthWatch.health.signalUrl = Uri.tryParse(url);
      _core.joinMic.begin(asked: microphoneEnabled);
      await joining.connect(url, token);
      // A leave or newer join took this room mid-connect and tore it down.
      if (!identical(room, joining)) return;
      _connectedRoom = joining;
      _core.joinTimings.mark(JoinStage.connected);
      // Apart from the connect: a muted preview or a token without SPEAK must not fail the join.
      final micOpened = await _core.joinMic.settled();
      if (!identical(room, joining)) return;
      _core.refresh();
      _setState(VoiceSessionState.connected);
      // A slow webcam must not hold "connected" back; see CameraJoin.
      if (_core.readiness.mayPublish &&
          _core.camera.wantedAtJoin(cameraEnabled)) {
        unawaited(
          _core.camera.openAfterJoin(
            joining,
            current: () =>
                !disposed &&
                identical(room, joining) &&
                generation == _generation,
            held: () => !disposed && identical(room, joining),
          ),
        );
      }
      // Read again: a mute asked while that open was failing must not be retried open.
      if (micOpened == false && _core.micRecovery.wantedAtJoin(true)) {
        _core.micRecovery.retryAfterJoin();
      }
      if (micOpened == null) await _core.readiness.primeMuted();
    } catch (e, stack) {
      if (!identical(room, joining)) {
        return AppLog.swallowed(LogTag.voice, 'A join taken over', e, stack);
      }
      reportFailure(LogTag.voice, 'join the call', e, stack);
      _core.lastError = joinFailureCause(e);
      _core.joinTimings.finish();
      await _teardown();
      // Left while the failed room was closing: that hang-up already reported idle.
      if (generation != _generation) return;
      _setState(VoiceSessionState.failed);
    }
  }

  /// One coarse listener rather than a subscription per event type. Every
  /// event this cares about ends in the same place, "recompute who is in the
  /// call and what they are doing", so an event LiveKit adds later is picked
  /// up rather than silently ignored.
  void _listen(lk.Room joining) {
    final audio = _core.listener.audio;
    _cancelEvents?.call();
    _stopArrivalWatch?.call();
    _stopArrivalWatch = rtc_gain.watchAudioArrivals(
      (trackId) => audio.holdArrival(
          audio.refsOf(joining), trackId, rtc_gain.holdArrivedAudio),
    );
    _cancelEvents = joining.events.listen((event) {
      // A ping changes nothing on the roster, so it rebuilds nothing.
      if (_core.healthWatch.heard(event)) return null;
      noteTransport(_core.healthWatch.health.reconnect, event);
      _core.mic.onRoomEvent(event);
      _core.micRecovery.onRoomEvent(event);
      _core.micSound.onRoomEvent(event);
      _core.videoOrphans.onRoomEvent(event);
      if (event is lk.RoomConnectedEvent && room == joining) _onAnswered();
      final replaced = audioReplacedBy(event);
      if (replaced != null) audio.trackReplaced(replaced);
      if (event is lk.TrackSubscribedEvent &&
          event.track is lk.RemoteAudioTrack &&
          event.publication.source == lk.TrackSource.microphone) {
        unawaited(_watchFirstRemoteAudio(event.track as lk.RemoteAudioTrack));
      }
      if (event is lk.LocalTrackPublishedEvent) {
        _onPublished(event.publication.source);
      }
      if (event is lk.LocalTrackUnpublishedEvent &&
          event.publication.source == lk.TrackSource.screenShareVideo &&
          !isSharingScreen(joining.localParticipant)) {
        unawaited(_core.share.ended());
        _core.freedMemory.giveBackSoon();
      }
      if (event is lk.RoomDisconnectedEvent) {
        return _onDisconnected(event.reason);
      }
      if (event is lk.ParticipantPermissionsUpdatedEvent &&
          event.participant is lk.LocalParticipant) {
        _onPublishPermission(event.permissions.canPublish);
      }
      _core.stats.syncHold();
      _core.refresh();
    });
  }

  /// The SFU answered; the media connection livekit's own connect waits for is still being made.
  void _onAnswered() {
    if (state != VoiceSessionState.connecting || !_core.joinMic.early) return;
    _connectedRoom = room;
    _core.joinMic.publish();
  }

  /// A full restart publishes again what the call had, so whatever was closed meanwhile lands open.
  void _onPublished(lk.TrackSource source) {
    switch (source) {
      case lk.TrackSource.microphone:
        _core.micRecovery.onPublished();
      case lk.TrackSource.camera:
        unawaited(teardownStep(_core.camera.onPublished));
      case lk.TrackSource.screenShareVideo:
        unawaited(teardownStep(_core.share.onPublished));
      default:
    }
  }

  /// A revoke closes what this client publishes for good, or a grant that follows would
  /// bring it back live under controls that show it off.
  void _onPublishPermission(bool canPublish) {
    final revoked = _core.readiness.mayPublish && !canPublish;
    _core.readiness.mayPublish = canPublish;
    if (revoked) {
      _core.diag('Speak was taken away; closing the microphone and video');
      unawaited(_core.micRecovery.revoke());
      unawaited(teardownStep(_core.camera.revoke));
      unawaited(teardownStep(_core.share.revoke));
    }
    if (!_publishPermission.isClosed) _publishPermission.add(canPublish);
  }

  /// Marks the first remote audio, once a subscribed track has delivered a packet.
  Future<void> _watchFirstRemoteAudio(lk.RemoteAudioTrack track) {
    final watched = room;
    return watchFirstAudio(
      joinOpen: () =>
          watched != null &&
          identical(room, watched) &&
          _core.joinTimings.isOpen,
      packetsReceived: () async =>
          (await track.getReceiverStats())?.packetsReceived,
      onAudio: () => _core.joinTimings.mark(JoinStage.firstRemoteAudio),
    );
  }

  /// Pauses what a half-repaired transport would only mislead, and rebuilds the roster from the live room once it is back.
  void _onReconnectingChanged() {
    if (disposed) return;
    final restarting = _core.healthWatch.health.reconnect.restarting.value;
    if (room != null) {
      _core.joinProbe.noteEvent(restarting ? 'Reconnecting' : 'Reconnected');
    }
    if (restarting) {
      _core.healthWatch.stop();
      // Tracks are forgotten so the grace period starts again once frames can flow.
      _core.stall.watchdog.observe(const []);
      return;
    }
    final live = room;
    if (live == null || state != VoiceSessionState.connected) return;
    _core.healthWatch.glitchWatch.start();
    _core.refresh();
    unawaited(_stopOrphanedVideo(live));
    if (!_restarts.isClosed) _restarts.add(null);
  }

  /// A restart whose republish failed leaves camera and screen capturing unpublished; see [VideoOrphans].
  Future<void> _stopOrphanedVideo(lk.Room live) async {
    final local = live.localParticipant;
    if (local == null) return;
    try {
      final stopped = await _core.videoOrphans.stopUnpublished(local);
      if (stopped.isEmpty || !identical(room, live)) return;
      if (stopped.contains(lk.TrackSource.screenShareVideo)) {
        await _core.share.control.stopActiveBroadcast();
        await _core.share.ended();
      }
      _core.refresh();
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not stop video left capturing after a restart', error, stack);
    }
  }

  /// A disconnect this client did not ask for: the SFU removed this
  /// participant, the room was deleted, or the connection was lost for good.
  /// `_teardown` cancels this listener before it disconnects, so a `leave()`
  /// never lands here.
  ///
  /// LiveKit's own engine already unpublishes and stops every local track for
  /// this case (`Room`'s internal cleanup runs on any engine disconnect, not
  /// only a client-initiated one), but that stops at the WebRTC track: it
  /// never asks iOS to end a running broadcast, which is a platform-level
  /// concept LiveKit has no reason to know about. By the time this fires the
  /// SFU has already disconnected, so this is the only remaining chance to
  /// tell iOS to stop, and it is awaited before anything else this handler
  /// does rather than fired into the background: a member removed or timed
  /// out mid-share must not keep recording with no call left to publish to.
  Future<void> _onDisconnected(lk.DisconnectReason? reason) async {
    if (disposed) return;
    if (reason == lk.DisconnectReason.clientInitiated) {
      _core.healthWatch.health.reconnect.ended('disconnected');
      return;
    }
    // The recording is over by now; a microphone preview may start one the moment this reads as failed.
    final freed = teardownStep(_core.replaced.free);
    final audioOwner = _core.audioSession.epoch;
    // Read from the last roster, before the empty one below erases it.
    droppedWhileSharing =
        _core.roster.participants.any((p) => p.isLocal && p.isScreenSharing);
    _core.listener.audio.cancelRetry();
    await _core.share.control.stopActiveBroadcast();
    lastDisconnect = mapDisconnectReason(reason);
    _core.roster.set(const []);
    await freed;
    // Ends any open blip through the health summary, with the state already failed.
    _setState(VoiceSessionState.failed);
    await _core.share.control.dispose();
    _core.camera.cancelJoin();
    _core.share.stopWatching();
    await _releaseCapture(_core.videoOrphans.takeAll());
    // Nothing else ends it: the call is failed, not left, so no teardown runs.
    await teardownStep(() => _core.audioSession.end(owner: audioOwner));
    _core.freedMemory.giveBackSoon();
  }

  /// Stops capture the room's own disconnect leaves running: the microphone and any video a failed republish orphaned.
  Future<void> _releaseCapture(List<lk.LocalTrack> videos) async {
    await teardownStep(_core.mic.stopUnpublished);
    await teardownStep(() => stopCapturing(videos));
  }

  /// Drops this session's room, and everything holding it open, in the order
  /// a call has to end in. Every path that ends a call runs this: [leave], a
  /// [join] replacing a room that is still up, and [dispose].
  ///
  /// `room` is cleared before anything else, and synchronously: a join
  /// racing this teardown reads it to tell whether it is still the current
  /// attempt, and that answer has to be final the instant a teardown starts.
  ///
  /// The room event listener's own cancellation is awaited before the room
  /// disconnects below: a straggling `RoomDisconnectedEvent` on an
  /// uncancelled listener would still reach `_onDisconnected` mid-teardown,
  /// which `_onDisconnected`'s own doc says a `leave()` must never do.
  Future<void> _teardown() async {
    _core.listener.audio.cancelRetry();
    _core.listener.audio.trackReplaced(everyone);
    _core.roster.cancelHold();
    final audioOwner = _core.audioSession.epoch;
    final callEpoch = _callEpoch;
    // Synchronously, and before anything else; see this method's own doc.
    final leaving = room;
    room = null;
    // Also before anything else, so no reconnect starts while the call ends.
    _core.returns.current.end();
    _core.joinMic.drop();
    final videos = _core.videoOrphans.takeAll();
    _core.healthWatch.health.reconnect.ended('left the call');
    _core.camera.cancelJoin();
    _core.stall.stop();
    _core.stats.release();
    _core.micRecovery.stopWatch();
    _core.mic.onRoomEvent(lk.RoomDisconnectedEvent());
    _core.readiness.release.reset();
    _core.healthWatch.stop();
    // A disposed session never reaches idle, which ends it otherwise.
    _core.healthWatch.audioFacts?.stop();
    _core.setupLog.stop();
    _core.micGate.strong.reset();
    _stopArrivalWatch?.call();
    _stopArrivalWatch = null;
    final cancelEvents = _cancelEvents;
    _cancelEvents = null;
    if (cancelEvents != null) await teardownStep(cancelEvents);
    // Not every call-ending path resets it; this one covers all of them.
    _core.camera.switching.resetFacing();
    _core.share.stopWatching();
    // Awaited before the room disconnects below: the SFU has no bearing on iOS.
    if (callEpoch == _callEpoch) {
      await teardownStep(_core.share.control.stopActiveBroadcast);
    }
    if (leaving != null) {
      await teardownStep(() => leaving.disconnect().timeout(kLeaveGoodbyeWait));
      await teardownStep(leaving.dispose);
      _core.freedMemory.giveBackSoon();
    }
    await teardownStep(() => _core.audioSession.end(owner: audioOwner));
    if (callEpoch != _callEpoch) return _releaseCapture(videos);
    // After the disconnect, so winding share audio down never keeps the microphone live.
    await teardownStep(_core.share.control.dispose);
    // The disconnect stops only published tracks.
    await _releaseCapture(videos);
    if (callEpoch == _callEpoch) await teardownStep(_core.replaced.free);
  }

  void _setState(VoiceSessionState next) {
    if (state == next || disposed) return;
    state = next;
    _core.micRecovery.syncWatch(next);
    _core.healthWatch.sync(next);
    _core.stats.syncDiagnostics(next);
    _core.joinProbe.sync(next);
    final gate = _core.micGate;
    if (next == VoiceSessionState.connected) {
      unawaited(gate.apply());
      gate.applyRate();
      gate.gate.start(_core.refresh);
    } else {
      gate.gate.stop();
    }
    if (!_states.isClosed) _states.add(next);
  }
}
