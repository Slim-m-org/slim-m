// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Fetching a call token and opening the SFU session for it.
library;

import 'dart:async';
import 'dart:math' show max;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart' show WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_api/api.dart';
import 'package:slimm_platform/platform.dart' show isSystemCall;
import 'package:slimm_rtc/rtc.dart';

import '../../../api_failure.dart';
import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import 'bluetooth_permission_provider.dart';
import 'call_connect_failure.dart';
import 'call_encryption.dart';
import 'call_refusal.dart';
import 'call_owner.dart';
import 'dm_call.dart';
import 'join_ask.dart';
import 'join_timings_provider.dart';
import 'other_audio_setting.dart';
import 'voice_input_settings.dart';
import 'voice_join_muted.dart';
import 'voice_rejoin.dart';
import 'voice_restart.dart';
import 'voice_sfu_security.dart';
import 'voice_state.dart';
import 'voice_state_access.dart';

const _joinCallTask = 'join the call';

/// On a native build the call's signalling may take the server's own network
/// as requests do; see [SlimmApiDirectRoute.connectSiblingDirect]. The browser
/// picks its own route, so the web build leaves it to LiveKit.
SignalSocketOpen? callSignalOpen(Ref ref) => kIsWeb
    ? null
    : (url, headers) =>
          ref.read(apiProvider).connectSiblingDirect(url, headers: headers);

/// How [callSession] makes the session; [VoiceSession.new] outside tests.
typedef CallSessionBuild =
    VoiceSession Function({
      JoinTimings? joinTimings,
      SignalSocketOpen? signalOpen,
      void Function(String message, {LogLevel level})? audioLog,
      bool Function()? mayConfigureInputGate,
    });

/// The session a call runs on when the controller is handed none.
VoiceSession callSession(
  Ref ref, {
  CallSessionBuild build = VoiceSession.new,
}) => build(
  joinTimings: ref.read(joinTimingsProvider),
  signalOpen: callSignalOpen(ref),
  audioLog: (line, {level = LogLevel.info}) =>
      AppLog.at(level, LogTag.voice, line),
  mayConfigureInputGate: () => !otherAccountInCall(ref),
);

/// The channel of the call this device joined last if that is the Space's AFK channel, as its join token said.
final afkCallProvider = StateProvider<String?>((ref) {
  followSession(ref);
  return null;
});

class VoiceSfuConnect {
  VoiceSfuConnect(
    this._session,
    this._ref,
    this._access,
    this._joinMuted,
    this._input,
    this._rejoin, {
    required this.onSpeakLost,
    required this.forgetCall,
  });

  final VoiceSession _session;
  final Ref _ref;
  final VoiceStateAccess _access;
  final VoiceJoinMuted _joinMuted;
  final VoiceInputSettings _input;
  final VoiceRejoin _rejoin;

  /// Told of a revoke mid-call, so a camera or share between two steps does not go on.
  final void Function() onSpeakLost;

  /// Tells the server this device is out of its call.
  final Future<void> Function() forgetCall;

  VoiceState get _current => _access.state;

  late final CallEncryptionController _encryption =
      _ref.read(callEncryptionProvider.notifier)
        ..host = CallEncryptionHost(
          end: _endCall,
          joinAgain: _joinAgain,
          movedAway: _rejoin.noteMovedAway,
        );

  /// Leaves a call whose encryption is over, and shows why in its place.
  Future<void> _endCall(String channelId, String message) async {
    if (_current.channelId != channelId) return;
    await _session.leave();
    if (_current.channelId != channelId || _current.joining) return;
    unawaited(forgetCall());
    failJoin(() => false, message);
  }

  /// Joins again in place of a call that went deaf; a refused join must not leave the old room open.
  Future<void> _joinAgain(String channelId) async {
    await _rejoin.joinAgain(channelId);
    bool superseded() => _current.channelId != channelId || _current.joining;
    if (await endCallSwitchedFrom(superseded)) unawaited(forgetCall());
  }

  /// Follows a Speak grant or revoke the server pushes to a call in progress.
  StreamSubscription<bool> watchPublishPermission() =>
      _session.publishPermission.listen(_onPublishPermission);

  void _onPublishPermission(bool canPublish) {
    if (_current.channelId == null || _current.canPublish == canPublish) return;
    if (!canPublish) onSpeakLost();
    _applyPublishRight(canPublish);
  }

  /// Without Speak nothing is published, so nothing may show as on: a grant that follows would leave it shown on and closed.
  void _applyPublishRight(bool canPublish) {
    if (canPublish) {
      _access.state = _current.copyWith(canPublish: true);
      return;
    }
    _joinMuted.keepForNextCall(_current);
    _access.state = _current.copyWith(
      canPublish: false,
      microphoneEnabled: false,
      cameraEnabled: false,
      screenSharing: false,
      awaitingBroadcast: false,
      shareAudio: ShareAudio.none,
    );
  }

  /// Connects, turns a refusal into the failure the call shows, and clears `joining` unless a newer call took over.
  Future<void> run(
    String channelId,
    bool mutedByCaller,
    bool Function() superseded,
    JoinAsk ask,
  ) async {
    try {
      await connect(channelId, mutedByCaller, superseded, ask);
    } on api.NotConfiguredException catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.voice,
        'This server has no voice set up',
        error,
        stack,
      );
      failJoin(superseded, 'This Space has no voice configured.');
    } on api.ForbiddenException catch (error, stack) {
      api.reportFailure(api.LogTag.voice, _joinCallTask, error, stack);
      // An older server sends a bare refusal here; a newer one says why.
      final unsaid = error.reason == null && error.code == null;
      failJoin(
        superseded,
        unsaid
            ? 'You do not have permission to join this channel.'
            : describeApiFailure(_joinCallTask, error),
      );
    } on CallNotJoined catch (refused) {
      failJoin(superseded, refused.message);
    } on api.ApiException catch (e, stack) {
      final staysOut = e is api.ConflictException
          ? VoiceRejoin.whyStaysOut(e)
          : null;
      if (staysOut != null) {
        return _yieldComeback(channelId, superseded, staysOut);
      }
      if (e is api.ConflictException) {
        final canEncrypt = _encryption.version != null;
        final refusal = callRefusalMessage(e, canEncrypt: canEncrypt);
        // Somebody may leave a full call, but no second try makes this app encrypt.
        final retryable = e.code == api.CallRefusal.isFull;
        if (refusal != null) {
          return failJoin(superseded, refusal, retryable: retryable);
        }
      }
      api.reportFailure(api.LogTag.voice, _joinCallTask, e, stack);
      failJoin(
        superseded,
        describeApiFailure(_joinCallTask, e),
        retryable: true,
      );
    } catch (e) {
      // Joining is automatic now, so nothing asks first; an exception no other clause names must still fail cleanly.
      if (!superseded()) {
        api.AppLog.at(
          api.LogLevel.error,
          api.LogTag.voice,
          'Could not join the call',
          error: e,
        );
      }
      failJoin(superseded, 'Could not join the call.', retryable: true);
    } finally {
      if (!superseded()) {
        _access.state = _current.copyWith(joining: false);
      }
    }
  }

  /// A join nobody pressed for that may not be made; bringing the call here stays the person's choice.
  void _yieldComeback(
    String channelId,
    bool Function() superseded,
    String why,
  ) {
    failJoin(superseded, why, retryable: true);
    if (!superseded()) _rejoin.noteOnCallElsewhere(channelId, why);
  }

  /// Asks for a token and opens the session; every write is dropped once [superseded] says a newer call took over.
  Future<void> connect(
    String channelId,
    bool mutedByCaller,
    bool Function() superseded,
    JoinAsk ask,
  ) async {
    final hasAgreed = _encryption.takeAgreement(channelId);
    final timings = _ref.read(joinTimingsProvider)
      ..mark(JoinStage.tokenRequested);
    _session.prepareJoin();
    // A refused token ends the join before this is awaited.
    final asksMuted = _joinMuted.asksFor(_ref, channelId)..ignore();
    final server = _ref.read(apiProvider);
    final token = await server.voiceToken(
      channelId,
      automatic: ask.automatic,
      moved: ask.moved,
      waitedMs: switch (ask.pressedAt) {
        // A clock set back meanwhile must not make a number the server refuses.
        final at? => max(0, clock.now().difference(at).inMilliseconds),
        null => null,
      },
      encryption: _encryption.version,
      agreesToNormal: hasAgreed,
    );
    timings.mark(JoinStage.tokenReceived);
    final mutedByChannel = await asksMuted;
    if (superseded()) return;
    if (ask.uncheckedMessage case final why? when !token.comebackChecked) {
      return _yieldComeback(channelId, superseded, why);
    }
    final insecureReason = insecureSfuReason(token.url);
    if (insecureReason != null) {
      _access.state = _current.copyWith(
        state: VoiceSessionState.failed,
        error: insecureReason,
        retryable: false,
      );
      return;
    }
    _applyPublishRight(token.canPublish);
    _ref.read(afkCallProvider.notifier).state = token.isAfkChannel
        ? channelId
        : null;
    if (mutedByChannel || mutedByCaller) {
      _access.state = _joinMuted.showMuted(_current);
    }
    // Push-to-talk joins closed: it opens only while the key is held; see setPushToTalkPreference.
    final microphoneAtJoin =
        _current.microphoneEnabled &&
        token.canPublish &&
        !_input.pushToTalkEnabled;
    // Before the session starts routing audio, which reads the grant once; a denial, a hung dialog or a backgrounded app leaves the call on the speaker.
    await askBluetoothBeforeJoin(
      _ref.read(bluetoothPermissionProvider),
      lifecycle: WidgetsBinding.instance.lifecycleState,
    );
    if (superseded()) return;
    final audio = CallAudioPlan(
      systemCall: isSystemCall(direct: isDirectCall(_ref, channelId)),
      letOthersPlay: await loadLetOtherAudioPlay(_ref),
    );
    if (superseded()) return;
    final seal = _encryption.concerns(channelId, token)
        ? await _encryption.prepare(
            channelId,
            token,
            hasAgreed: hasAgreed,
            isRejoin: _rejoin.autoAttemptChannel == channelId,
          )
        : null;
    _session.returns.ask = voiceRestartAsk(
      server: server,
      access: _access,
      rejoin: _rejoin,
      channelId: channelId,
      joined: token,
      encryption: _encryption.version,
      agreesToNormal: hasAgreed,
    );
    // A token that cannot publish gets no mic or camera request, which would only fail.
    final cameraAtJoin = _current.cameraEnabled && token.canPublish;
    if (seal == null) {
      if (superseded()) return;
      await _session.join(
        url: token.url,
        token: token.token,
        audio: audio,
        microphoneEnabled: microphoneAtJoin,
        cameraEnabled: cameraAtJoin,
        canPublish: token.canPublish,
      );
    } else {
      if (!superseded()) {
        await _session.joinSealed(
          seal,
          url: token.url,
          token: token.token,
          audio: audio,
          microphoneEnabled: microphoneAtJoin,
          cameraEnabled: cameraAtJoin,
          canPublish: token.canPublish,
        );
      }
      if (superseded() || _session.state != VoiceSessionState.connected) {
        _encryption.abandon(seal);
      } else {
        _encryption.connected(
          seal,
          until: _session.states.firstWhere(
            (s) => s != VoiceSessionState.connected,
            orElse: () => VoiceSessionState.idle,
          ),
        );
      }
    }
    if (superseded()) return;
    // Show the push-to-talk-closed mic in the button; scoped to PTT so the canPublish path is untouched.
    if (_input.pushToTalkEnabled && _current.microphoneEnabled) {
      _access.state = _current.copyWith(microphoneEnabled: false);
    }
    if (_session.state == VoiceSessionState.failed) {
      _access.state = _current.copyWith(
        error: callConnectFailure(_session.lastError),
      );
    }
  }

  /// Whether a switch failed, ending the call switched from if the session is still in it.
  ///
  /// A switch refused before the session is asked (a full room, no permission, the server unreachable)
  /// leaves the session in the old room, its microphone live, behind a screen that shows no call.
  /// One that fails at the SFU has left the old room already, and the server was never told.
  Future<bool> endCallSwitchedFrom(bool Function() superseded) async {
    // The session's own word too: its failure can still be on its way to the call state.
    final failed =
        _current.state == VoiceSessionState.failed ||
        _session.state == VoiceSessionState.failed;
    if (superseded() || !failed) return false;
    if (_session.state == VoiceSessionState.connected) await _session.leave();
    return true;
  }

  void failJoin(
    bool Function() superseded,
    String error, {
    bool retryable = false,
  }) {
    if (superseded()) return;
    _ref.read(joinTimingsProvider).finish();
    _access.state = _current.copyWith(
      state: VoiceSessionState.failed,
      error: error,
      retryable: retryable,
    );
  }
}
