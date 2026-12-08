// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Drives the one voice call this client can be in.
///
/// One call at a time, deliberately. Joining a second channel leaves the first
/// rather than holding two open microphones, which is what a user means by
/// "join" and is also the only behaviour the call controls can describe.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../../audio/call_start_yields.dart';
import '../../../audio/sound_session_release.dart';
import '../../../push/providers/push_channel_providers.dart';
import '../../../providers/sync_controller.dart';
import 'call_foreground_keeper.dart';
import 'dm_call.dart';
import 'call_owner.dart';
import '../../accounts/providers/account_providers.dart'
    show accountHostProvider;
import 'call_recap.dart';
import 'join_timings_provider.dart';
import 'level_display.dart';
import 'mic_failure_advice.dart';
import 'voice_audio_devices.dart';
import 'voice_auto_rejoin.dart';
import 'voice_call_clock.dart';
import 'voice_call_heartbeat.dart';
import 'voice_call_lifecycle_report.dart';
import 'voice_camera_failure.dart';
import 'voice_camera_hiding.dart';
import 'voice_server_presence.dart';
import 'voice_camera_preference.dart';
import 'voice_input_settings.dart';
import 'voice_join_muted.dart';
import 'voice_participant_volumes.dart';
import 'voice_rejoin.dart';
import 'voice_screen_share.dart';
import 'voice_settings_controller.dart'
    show loadCameraDeviceId, loadCameraOnJoinPreference;
import 'voice_reconnect_display.dart';
import 'voice_session_sync.dart';
import 'voice_speaking_report.dart';
import 'voice_share_resume.dart';
import 'voice_sfu_connect.dart';
import 'voice_state.dart';
import 'voice_state_access.dart';
import 'voice_video_controls.dart';

export 'voice_input_settings.dart'
    show kSpaceNoiseSuppressionRecheck, spaceNoiseSuppressionRecheck;
export 'voice_state.dart' show VoiceState;

class VoiceController extends StateNotifier<VoiceState> {
  VoiceController(
    this._ref, {
    VoiceSession? session,
    CallLifecycleChannel? callLifecycle,
    CallForegroundKeeper? foreground,
    Duration broadcastStartTimeout = const Duration(seconds: 30),
    Duration voiceHeartbeatInterval = const Duration(seconds: 15),
    List<Duration> autoRejoinDelays = VoiceAutoRejoin.defaultDelays,
    DateTime Function()? now,
  }) : _session = session ?? callSession(_ref),
       _callLifecycle = callLifecycle ?? CallLifecycleChannel(),
       _foreground =
           foreground ??
           CallForegroundKeeper(
             requestNotifications: () async {
               await _ref.read(localNotificationsProvider).requestPermission();
             },
             mayUpdate: () => !otherAccountInCall(_ref),
           ),
       _heartbeat = VoiceCallHeartbeat(
         _ref,
         interval: voiceHeartbeatInterval,
         now: now,
       ),
       _autoRejoin = VoiceAutoRejoin(delays: autoRejoinDelays),
       _callClock = VoiceCallClock(_ref, now: now),
       _now = now ?? DateTime.now,
       _activity = CallActivityTracker(now: now ?? DateTime.now),
       super(const VoiceState()) {
    final access = VoiceStateAccess(read: () => state, write: (s) => state = s);
    input = VoiceInputSettings(_session, _ref, access);
    devices = VoiceAudioDevices(_session, _ref, access);
    volumes = VoiceParticipantVolumes(_session, _ref, _log);
    cameras = VoiceCameraHiding(_session, _ref, access);
    serverPresence = VoiceServerPresence(_session, access);
    video = VoiceVideoControls(_session, access, () => _callGeneration);
    share = VoiceScreenShare(
      _session,
      _foreground,
      access,
      _log,
      broadcastStartTimeout: broadcastStartTimeout,
    );
    _shareResume = VoiceShareResume(
      ref: _ref,
      session: _session,
      share: share,
      access: access,
      callGeneration: () => _callGeneration,
    );
    _rejoin = VoiceRejoin(access, _autoRejoin, _callClock, _ref, join);
    _sfu = VoiceSfuConnect(_session, _ref, access, _joinMuted, input, _rejoin);
    _sync = VoiceSessionSync(
      session: _session,
      access: access,
      callLifecycle: _callLifecycle,
      isDirectCall: (id) => isDirectCall(_ref, id),
      foreground: _foreground,
      heartbeat: _heartbeat,
      autoRejoin: _autoRejoin,
      callClock: _callClock,
      rejoin: _rejoin,
      shareResume: _shareResume,
      input: input,
      cameras: cameras,
      republishDeafened: () => unawaited(devices.publishDeafenedState(true)),
      log: _log,
    );
    addListener((s) => _foreground.rejoining(s.rejoining));
    addListener(_speakingReport.onState);
    _watchCallOwnership();
    _endCallRequests = _callLifecycle.endCallRequests.listen((_) {
      if (state.channelId != null) unawaited(leave());
    });
    _muteBridge = CallMuteBridge(
      _callLifecycle,
      inCall: () => state.channelId != null,
      microphoneEnabled: () => state.microphoneEnabled,
      toggleMicrophone: toggleMicrophone,
    );
    addListener((s) => _muteBridge.reflect(s.microphoneEnabled));
    _session.audioSessionReader = _callLifecycle.audioSessionLine;
    _callSystemEvents = _callLifecycle.systemEvents.listen(
      _session.noteCallSystemEvent,
    );
    listenLevelDisplayed(_ref, _session.setLevelDisplayed);
    _reconnectDisplay = VoiceReconnectDisplay(
      _session.health.reconnect.active,
      access,
    );
    _states = _session.states.listen((s) {
      // A hang-up's own teardown states keep the hold, so its last roster cannot move the left screen.
      if (state.channelId != null) _rosterHeld = false;
      _sync.onSessionState(s);
    });
    _transportRestarts = _session.transportRestarts.listen(
      (_) => _sync.onTransportRestarted(),
    );
    _publishPermission = _sfu.watchPublishPermission();
    _shareSourceLost = _session.screenShareSourceLost.listen(
      (_) => share.reportShareSourceLost(),
    );
    _cameraJoinOpens = _session.cameraJoinOpens.listen(_onCameraJoinOpen);
    _participants = _session.participantChanges.listen((p) {
      if (_rosterHeld) return;
      _activity.observe(p);
      unawaited(_callClock.adoptServerStart(access));
      // Trust the session's view of the local participant over the local
      // toggle: the SFU is what actually decides whether a track is live.
      final sharing = p.any((x) => x.isLocal && x.isScreenSharing);
      final camera = p.any((x) => x.isLocal && x.isCameraOn);
      if (sharing) share.cancelBroadcastDeadline();
      _foreground.media(camera: camera, sharing: sharing);
      state = state.copyWith(
        participants: cameras.shownRoster(p),
        screenSharing: sharing,
        shareAudio: sharing ? share.shareAudioNow() : ShareAudio.none,
        cameraEnabled: camera,
        awaitingBroadcast: sharing ? false : state.awaitingBroadcast,
      );
    });
  }

  final Ref _ref;
  final VoiceSession _session;

  /// The microphone, noise suppression, input gate and video quality choices.
  late final VoiceInputSettings input;

  /// Microphone and speaker selection, and the microphone's own health.
  late final VoiceAudioDevices devices;

  /// Per-participant playback volume.
  late final VoiceParticipantVolumes volumes;

  /// Whose camera this listener chose not to watch.
  late final VoiceCameraHiding cameras;

  /// The server's joins and leaves for this call; see [voiceServerPresenceProvider].
  late final VoiceServerPresence serverPresence;

  /// Video tiles and camera selection.
  late final VoiceVideoControls video;

  /// Screen sharing and the broadcast deadline.
  late final VoiceScreenShare share;
  late final VoiceRejoin _rejoin;
  late final VoiceShareResume _shareResume;
  late final VoiceSfuConnect _sfu;
  late final VoiceSessionSync _sync;
  late final VoiceReconnectDisplay _reconnectDisplay;

  final CallLifecycleChannel _callLifecycle;
  void Function()? _stopWatchingOwnership;
  final CallForegroundKeeper _foreground;
  final VoiceCallHeartbeat _heartbeat;
  final VoiceAutoRejoin _autoRejoin;
  late final _speakingReport = VoiceSpeakingReport(_ref, now: _now);
  final VoiceCallClock _callClock;
  final VoiceJoinMuted _joinMuted = VoiceJoinMuted();
  final VoiceCameraPreference _cameraPreference = VoiceCameraPreference();
  final DateTime Function() _now;
  final CallActivityTracker _activity;
  late final StreamSubscription<VoiceSessionState> _states;
  late final StreamSubscription<void> _transportRestarts;
  late final StreamSubscription<bool> _publishPermission;
  late final StreamSubscription<List<VoiceParticipant>> _participants;
  late final StreamSubscription<String> _shareSourceLost;
  late final StreamSubscription<CameraJoinOpen> _cameraJoinOpens;
  late final StreamSubscription<void> _endCallRequests;
  late final CallMuteBridge _muteBridge;
  late final StreamSubscription<String> _callSystemEvents;

  /// Bumped by every [join] and [leave], so a stale call's continuation can tell it was superseded.
  int _callGeneration = 0;

  /// Set when a switch or a hang-up lets go of a room, so its roster cannot land on the next call; the session's next state in a call clears it.
  bool _rosterHeld = false;

  /// Changes whenever a call starts or ends, for work that must not outlive its call.
  int get callGeneration => _callGeneration;

  /// Sets the camera preference before joining; use [toggleCamera] in a call.
  void setCameraPreference(bool enabled) =>
      state = _cameraPreference.apply(state, enabled);

  /// Seeds [setCameraPreference] from the saved setting, awaited once from bootstrap.
  Future<void> restoreCameraPreference() async {
    setCameraPreference(await loadCameraOnJoinPreference(_ref));
    _session.setPreferredCameraId(await loadCameraDeviceId(_ref));
  }

  /// [join] with the mic off for this call, whatever the saved preference;
  /// the idle pane's "Join muted".
  Future<void> joinMuted(String channelId) => join(channelId, muted: true);

  /// Makes the next arrival on [channelId] a fresh one, for a press that asks for a new call.
  void forgetJustLeft(String channelId) {
    if (state.justLeftChannelId != channelId) return;
    state = state.copyWith(clearJustLeft: true);
  }

  /// Whether the latest [join] was a [joinMuted], so retrying it repeats that.
  bool get lastJoinMuted => _lastJoinMuted;
  bool _lastJoinMuted = false;

  /// [join] for a move somebody else made: it never opens a microphone that is closed in this call.
  Future<void> joinMoved(String channelId) {
    _sync.cancelHeldRemoval();
    _keepMicNextJoin = true;
    return join(channelId);
  }

  bool _keepMicNextJoin = false;

  /// The server ended this device's call in [channelId] for one on another device.
  void noteMovedAway(String channelId) => _rejoin.noteMovedAway(channelId);

  /// A channel switch (or a [leave]) mid-join starts or ends a newer call on
  /// this same instance, so every write below is guarded by [superseded]:
  /// reproduced without it, an abandoned join's belated failure landed as
  /// the *current* (different) channel's error, hiding a call that had
  /// actually connected - see `voice_controller_join_race_test.dart`.
  /// [muted] makes it a [joinMuted].
  Future<void> join(String channelId, {bool muted = false}) async {
    _lastJoinMuted = muted;
    // The same call coming back (a retry, a rejoin) or a move keeps the microphone as it is.
    final keepMic = _keepMicNextJoin || state.channelId == channelId;
    _keepMicNextJoin = false;
    final callStarts = state.channelId == null;
    if (callStarts && _ref.exists(syncControllerProvider)) {
      _ref.read(syncControllerProvider.notifier).callStarted();
    }
    final switching = !callStarts && state.channelId != channelId;
    // A recap belongs to the call that just ended, never to this new one.
    _activity.reset();
    if (state.channelId != channelId) _shareResume.forget();
    // A queued rejoin was about the call this one replaces; see VoiceAutoRejoin.cancelPending.
    _autoRejoin.cancelPending();
    unawaited(input.refreshSpaceNoiseSuppression());
    unawaited(input.refreshSpaceVideoLimits());
    // See this method's own doc comment for what generation/superseded guard.
    final generation = ++_callGeneration;
    bool superseded() => generation != _callGeneration;
    _ref.read(joinTimingsProvider).begin();
    // Set before the first await, so an arrival elsewhere reads this as busy (VoiceState.joining); clearJustLeft because any real join attempt is never a stale rejoin to suppress.
    state = state.copyWith(
      channelId: channelId,
      microphoneEnabled: keepMic
          ? state.microphoneEnabled
          : _joinMuted.preferenceAtJoin(state.microphoneEnabled),
      clearError: true,
      clearRecap: true,
      joining: true,
      rejoining: _rejoin.autoAttemptChannel == channelId,
      clearJustLeft: true,
    );
    // The old room stays connected until the session tears it down, which a stalled SFU can hold for seconds.
    if (switching) {
      _rosterHeld = true;
      state = state.copyWith(
        state: VoiceSessionState.idle,
        participants: const [],
        clearConnectedAt: true,
      );
    }
    // Before the token round trip, so a muted join that fails there is retried muted.
    if (muted) state = _joinMuted.showMuted(state);
    if (callStarts) {
      await leaveOtherAccountCalls(_ref);
      await _ref.read(callStartYieldsProvider).callStarting();
    }
    // Awaited before the connect, so no ring is still sounding when the call takes the audio session.
    await _ref.read(soundSessionReleaseProvider)();
    if (superseded()) return;
    await _sfu.run(channelId, muted, superseded);
    if (switching && await _sfu.endCallSwitchedFrom(superseded)) {
      unawaited(_heartbeat.forgetLast());
    }
  }

  /// Supersedes any in-flight [join], and is superseded the same way: a leave
  /// overtaken by a newer call writes nothing (see docs/internals.md, voice call generations).
  Future<void> leave() {
    if (!mounted) return Future.value();
    final pending = _leaving;
    // A second hang-up while nothing joined since is the same leave, so its recap and rejoin guard stay.
    if (pending != null && state.channelId == null) return pending;
    late final Future<void> run;
    run = _leave().whenComplete(() {
      if (identical(_leaving, run)) _leaving = null;
    });
    _leaving = run;
    return run;
  }

  /// The [leave] still tearing down, if any.
  Future<void>? _leaving;

  Future<void> _leave() async {
    final generation = ++_callGeneration;
    share.cancelBroadcastDeadline();
    _shareResume.forget();
    final channelId = state.channelId;
    final startedAt = state.connectedAt;
    final theirs = _rejoin.heldElsewhere(channelId);
    // Read before `_session.leave()`, so nobody still here misreads as having left when we did.
    final recap = channelId != null && startedAt != null
        ? _activity.summary(
            channelId: channelId,
            startedAt: startedAt,
            endedAt: _now(),
          )
        : null;
    _heartbeat.stop(disown: theirs);
    input.stopWatchingSpaceNoiseSuppression();
    _autoRejoin.reset();
    _callClock.forget();
    _ref.read(joinTimingsProvider).finish();
    // The mic/camera preference survives the reset (no lobby left to re-set them on); justLeftChannelId/justLeftAt are set only here, see VoiceState.rejoinGuardWindow.
    final left = VoiceState(
      microphoneEnabled: _joinMuted.preferenceAtLeave(state.microphoneEnabled),
      // A call never hands its live camera to the next one, only the saved preference.
      cameraEnabled: _cameraPreference.atLeave(),
      recap: recap,
      justLeftChannelId: channelId,
      justLeftAt: channelId == null ? null : _now(),
    );
    // Shown before the teardown, which a stalled SFU can hold for seconds.
    _rosterHeld = true;
    state = left;
    await _session.leave();
    if (generation != _callGeneration || !mounted) return;
    // Best-effort and fire-and-forget: this client already disconnected.
    if (!theirs) unawaited(_heartbeat.forgetLeft(channelId));
    // Only what the teardown itself could have moved, so a choice made on the left screen meanwhile stays.
    state = state.copyWith(
      state: VoiceSessionState.idle,
      participants: const [],
      clearConnectedAt: true,
    );
  }

  /// Guarded by the call generation like [join] and [leave]: the SFU round
  /// trip can outlive the call it was asked in, and its answer belongs to
  /// that call, not to whichever one is connected by the time it lands.
  Future<void> toggleMicrophone() async {
    final generation = _callGeneration;
    final want = !state.microphoneEnabled;
    final got = await _session.setMicrophoneEnabled(want);
    if (generation != _callGeneration) return;
    if (got) unawaited(devices.publishMutedState(!want));
    // Reflects what happened rather than what was asked for, so the button
    // never claims a microphone is open when the SFU refused the track.
    final error = got
        ? null
        : micRefusalError(_micVerb(want), devices.micFailure);
    state = state.copyWith(
      microphoneEnabled: got ? want : state.microphoneEnabled,
      error: error,
      clearError: error == null,
    );
  }

  static String _micVerb(bool want) => want ? 'unmute' : 'mute';

  static String _deafenVerb(bool want) => want ? 'deafen' : 'undeafen';

  /// Enables or disables the local camera mid-call, [toggleMicrophone]'s
  /// exact counterpart. The participant listener above corrects this from
  /// the session's own truth regardless, so a refusal here still repaints
  /// as off rather than lying that the toggle worked.
  ///
  /// The cause is included and logged rather than dropped, [setScreenShare]'s
  /// own reasoning: a bare "could not turn the camera on" gives whoever hits
  /// this nothing to act on. [cameraFailureMessage] says the specific thing
  /// where the platform actually distinguished it, and the raw cause
  /// otherwise, rather than inventing a distinction it did not give us.
  Future<void> toggleCamera() async {
    if (state.cameraPending) return;
    final generation = _callGeneration;
    final want = !state.cameraEnabled;
    state = state.copyWith(cameraPending: true);
    final (got, cause) = await setCameraWithin(_session, want);
    if (generation != _callGeneration) return;
    if (cause != null) {
      _log('Could not turn the camera ${want ? 'on' : 'off'}', detail: cause);
    }
    state = state.copyWith(
      cameraPending: false,
      cameraEnabled: got ? want : state.cameraEnabled,
      error: got ? null : cameraFailureMessage(want, cause),
      clearError: got,
    );
  }

  /// The camera a join asked for opens after connected: pending while it does, and a persistent error when it cannot.
  void _onCameraJoinOpen(CameraJoinOpen open) {
    final failure = open.failure;
    if (failure != null) _log('Could not turn the camera on', detail: failure);
    state = state.copyWith(
      cameraPending: open.pending,
      error: failure == null ? null : cameraFailureMessage(true, failure),
    );
  }

  /// Whether [identity] is silenced for this listener alone; see
  /// [VoiceSession.setLocallyMuted].
  bool isLocallyMuted(String identity) => _session.isLocallyMuted(identity);

  /// Silences (or restores) one participant locally. Rebuilds the state so a
  /// popover reading [isLocallyMuted] repaints with the new label.
  Future<void> setLocallyMuted(String identity, bool muted) async {
    await _session.setLocallyMuted(identity, muted);
    state = state.copyWith(
      participants: cameras.shownRoster(_session.participants),
    );
  }

  /// Per-person audio quality and the last call's summary.
  VoiceHealth get health => _session.health;

  /// Live per-track video numbers; sampled while something listens or we publish video.
  CallStatsSampler get callStats => _session.callStats;

  /// What a call report is built from; see [CallDiagnostics].
  CallDiagnostics get diagnostics => _session.diagnostics;

  /// Toggles local playback of everyone else's audio; independent of muting.
  Future<void> toggleDeafen() async {
    final generation = _callGeneration;
    final want = !state.deafened;
    final got = await _session.setDeafened(want);
    if (generation != _callGeneration) return;
    if (got) unawaited(devices.publishDeafenedState(want));
    state = state.copyWith(
      deafened: got ? want : state.deafened,
      error: got ? null : 'Could not ${_deafenVerb(want)}.',
      clearError: got,
    );
  }

  /// [identity]'s camera feed; the canvas draws it too, so it stays here.
  Widget cameraViewFor(String identity, {bool declaresInterest = true}) =>
      video.cameraViewFor(identity, declaresInterest: declaresInterest);

  /// [identity]'s shared screen; see [cameraViewFor].
  Widget screenShareViewFor(String identity, {bool declaresInterest = true}) =>
      video.screenShareViewFor(identity, declaresInterest: declaresInterest);

  void _log(
    String message, {
    Object? detail,
    api.LogLevel level = api.LogLevel.warning,
  }) => api.AppLog.at(level, api.LogTag.voice, message, error: detail);

  void _watchCallOwnership() {
    final host = _ref.read(accountHostProvider);
    if (host == null) return;
    var blocked = otherAccountInCall(_ref);
    void changed() {
      final was = blocked;
      blocked = otherAccountInCall(_ref);
      if (was && !blocked && state.channelId != null) _foreground.takeOver();
    }

    host.addListener(changed);
    _stopWatchingOwnership = () => host.removeListener(changed);
  }

  @override
  void dispose() {
    _stopWatchingOwnership?.call();
    share.cancelBroadcastDeadline();
    volumes.dispose();
    _heartbeat.stop();
    _speakingReport.dispose();
    input.stopWatchingSpaceNoiseSuppression();
    _autoRejoin.reset();
    _reconnectDisplay.dispose();
    _sync.cancelHeldRemoval();
    unawaited(_states.cancel());
    unawaited(_transportRestarts.cancel());
    unawaited(_publishPermission.cancel());
    unawaited(_participants.cancel());
    unawaited(_shareSourceLost.cancel());
    unawaited(_cameraJoinOpens.cancel());
    unawaited(_endCallRequests.cancel());
    _muteBridge.dispose();
    unawaited(_callSystemEvents.cancel());
    unawaited(_session.dispose());
    _callLifecycle.dispose();
    super.dispose();
  }
}

final voiceControllerProvider =
    StateNotifierProvider<VoiceController, VoiceState>(
      (ref) => VoiceController(ref),
    );
