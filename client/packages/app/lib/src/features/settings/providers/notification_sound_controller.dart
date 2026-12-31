// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Plays a notification chime for the three kinds of event this client can
/// already see live: an incoming message, a voice roster changing while
/// connected, and an incoming DM call ring.
///
/// A message (or mention, or DM) and a call ring also fire a matching
/// [AppHaptics] cue on mobile - the platform's own real-time notification
/// moments, per the owner's own list - gated by the identical conditions the
/// sound itself already reads, since they ride the same call site rather
/// than a second copy of the rule.
///
/// The ring rides [dmCallRingControllerProvider]'s own `incoming` field
/// (the same one `IncomingCallOverlay` shows), not `dmCallActivityProvider`
/// - that provider answers a different question, "does this DM currently
/// have a call in progress" for `DmRow`'s own indicator, learned from
/// `Event::VoiceActivityChanged` (somebody's heartbeat), and a heartbeat is
/// not a ring: it fires the same way whether or not the callee was ever
/// notified, and stays set for as long as the call runs rather than for the
/// 30-second window a ring actually rings. Driving the chime from it meant a
/// call joined with no ring at all still played one, silently, with no
/// overlay to explain it, and a ring that reached the callee before the
/// caller's own room registered played nothing.
///
/// Wired at `HomeShell` (`ref.watch`, the same forced-instantiation shape
/// [blocksProvider] already uses) so it is created once for the signed-in
/// session rather than only while some particular screen happens to be
/// mounted, and torn down with the container rather than with any one route.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart' show AppHaptics;
import 'package:slimm_rtc/rtc.dart';

import '../../../audio/after_frame_shown.dart';
import '../../../audio/call_start_yields.dart';
import '../../../audio/notification_sound.dart';
import '../../../audio/sound_output_router.dart';
import '../../voice/providers/dm_call_ring_controller.dart';
import '../../../providers/live_events.dart';
import '../../messages/providers/message_alert_policy.dart';
import '../../messages/providers/new_conversation_bundler.dart';
import 'flap_gate.dart';
import 'notification_sound_rules.dart';
import 'notification_sound_settings.dart';
import 'ui_sound_settings.dart';
import '../../channels/providers/mounted_channels.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/providers.dart';
import '../../../audio/call_holds_audio_session.dart';
import '../../voice/providers/voice_controller.dart';
import '../../voice/providers/voice_settings_controller.dart'
    show voiceSettingsControllerProvider;

/// One of [AppHaptics]'s own static cues, injectable so a test can record a
/// call without a real haptic engine or platform channel - the same seam
/// [SoundPlayer] already gives this controller for the audio half.
typedef HapticsCue = void Function();

class NotificationSoundController {
  NotificationSoundController(
    this._ref, {
    SoundPlayer? player,
    HapticsCue? messageHaptic,
    HapticsCue? callRingHaptic,
    HapticsCue? mentionHaptic,
    HapticsCue? toggleHaptic,
    Future<void> Function()? callShown,
  }) : _callShown = callShown ?? afterNextFrameShown,
       _player =
           player ??
           AudioPlayersSoundPlayer(
             afterPlay: _ref.read(soundOutputRouterProvider).followChosenOutput,
             inCall: _ref.read(callHoldsAudioSessionProvider),
           ),
       _messageHaptic = messageHaptic ?? AppHaptics.selection,
       _callRingHaptic = callRingHaptic ?? AppHaptics.impact,
       _mentionHaptic = mentionHaptic ?? AppHaptics.warning,
       _toggleHaptic = toggleHaptic ?? AppHaptics.impact {
    _messages = _ref.read(liveEventsProvider).listen(_onServerEvent);
    _voiceSub = _ref.listen<VoiceState>(
      voiceControllerProvider,
      _onVoiceStateChanged,
    );
    _ringSub = _ref.listen<IncomingDmCallRing?>(
      dmCallRingControllerProvider.select((s) => s.visibleIncoming),
      _onIncomingRingChanged,
    );
    _outgoingSub = _ref.listen<OutgoingDmCallRing?>(
      dmCallRingControllerProvider.select((s) => s.outgoing),
      _onOutgoingRingChanged,
    );
    _sentSub = _ref.listen<int>(
      messageSentSignalProvider,
      (_, _) => _playUi(NotificationSound.messageSent),
    );
    _ref.read(hapticsSettingsProvider);
    // The registry is shared by every account, so another account's call also silences this one's ring.
    if (_ref.read(soundYieldsToCallProvider)) {
      _removeCallYield = _ref.read(callStartYieldsProvider).add(stopAllForCall);
    }
  }

  final Ref _ref;
  final SoundPlayer _player;
  void Function()? _removeCallYield;

  /// Resolves once the call stage is on screen; the join cue waits for it.
  final Future<void> Function() _callShown;
  bool _disposed = false;
  final HapticsCue _messageHaptic;
  final HapticsCue _callRingHaptic;
  final HapticsCue _mentionHaptic;
  final HapticsCue _toggleHaptic;
  late final StreamSubscription<api.ServerEvent> _messages;
  late final ProviderSubscription<VoiceState> _voiceSub;
  late final ProviderSubscription<IncomingDmCallRing?> _ringSub;
  late final ProviderSubscription<OutgoingDmCallRing?> _outgoingSub;
  late final ProviderSubscription<int> _sentSub;
  bool _ringbackPlaying = false;

  bool get _uiSounds => _ref.read(uiSoundSettingsProvider);

  void _haptic(HapticsCue cue) {
    if (_ref.read(hapticsSettingsProvider)) cue();
  }

  /// Plays a short chime for the Test speaker button, whatever the sound toggles say.
  Future<void> playSpeakerTest() => _player.play(NotificationSound.selfJoin);

  void _playUi(NotificationSound sound) {
    if (_uiSounds) unawaited(_player.play(sound));
  }

  /// Who was already in the call the moment [voiceControllerProvider] last
  /// read [VoiceSessionState.connected], excluding this device's own
  /// identity - null whenever not connected. See [diffRoster]'s own doc
  /// comment for why null is what keeps the room's existing occupants from
  /// reading as a burst of live joins the moment this device arrives.
  Set<String>? _rosterBaseline;

  final _flaps = FlapGate();

  // --- Messages ---

  void _onServerEvent(api.ServerEvent event) {
    if (event case api.MessageCreated(:final message)) {
      unawaited(_onMessageCreated(message));
    }
  }

  Future<void> _onMessageCreated(api.Message message) async {
    final alert = await _ref.read(messageAlertPolicyProvider).evaluate(message);
    if (alert == null) return;
    if (alert.isDm) {
      final shared = await _ref
          .read(newConversationBundlerProvider)
          .alertFor(message);
      // A wave of new people sounds once for all past the first few.
      if (shared is NoAlert || (shared is SharedAlert && !shared.opens)) return;
    }
    if (_isInView(message.channelId) && !alert.mentionsSelf && _uiSounds) {
      await _player.play(NotificationSound.messageReceivedInView);
      return;
    }
    if (_ref.read(messageSoundSettingsProvider)) {
      await _player.play(
        messageSoundKind(isDm: alert.isDm, mentionsSelf: alert.mentionsSelf),
      );
    }
    _haptic(alert.mentionsSelf ? _mentionHaptic : _messageHaptic);
  }

  /// The channel is on screen in a focused window, so the message needs a
  /// nudge rather than a notification.
  bool _isInView(String channelId) =>
      _ref.read(appFocusedProvider) &&
      _ref.read(mountedChannelsProvider).openChannelIds.contains(channelId);

  // --- Voice roster (member join/leave) and call failures (error) ---

  void _onVoiceStateChanged(VoiceState? previous, VoiceState next) {
    _handleVoiceError(previous, next);
    _handleRosterChange(previous, next);
    _handleOwnCallCues(previous, next);
  }

  /// Only this device's own actions: joining, leaving, muting and deafening.
  /// A mic change while push-to-talk is on is the key being held, not a toggle.
  void _handleOwnCallCues(VoiceState? previous, VoiceState next) {
    if (previous == null) return;
    final wasIn = previous.state == VoiceSessionState.connected;
    final isIn = next.state == VoiceSessionState.connected;
    if (!wasIn && isIn && !previous.rejoining) {
      unawaited(_joinCueOnceShown());
    } else if (wasIn && !isIn && !next.rejoining) {
      _stopRingback();
      _playUi(NotificationSound.selfLeave);
    }
    if (!wasIn || !isIn) return;
    if (previous.deafened != next.deafened) {
      _toggleCue(
        next.deafened
            ? NotificationSound.deafenOn
            : NotificationSound.deafenOff,
      );
    } else if (previous.microphoneEnabled != next.microphoneEnabled &&
        !_ref.read(voiceSettingsControllerProvider).pushToTalkEnabled) {
      _toggleCue(
        next.microphoneEnabled
            ? NotificationSound.muteOff
            : NotificationSound.muteOn,
      );
    }
  }

  /// The player's setup blocks the UI thread on Linux, so the call stage is drawn first.
  Future<void> _joinCueOnceShown() async {
    await _callShown();
    if (_disposed) return;
    final voice = _ref.read(voiceControllerProvider);
    if (voice.state == VoiceSessionState.connected) {
      _playUi(NotificationSound.selfJoin);
    }
  }

  void _toggleCue(NotificationSound sound) {
    _playUi(sound);
    _haptic(_toggleHaptic);
  }

  // --- An outgoing DM call (ringback) ---

  void _onOutgoingRingChanged(
    OutgoingDmCallRing? previous,
    OutgoingDmCallRing? next,
  ) {
    if (next == null) {
      _stopRingback();
      return;
    }
    if (!_uiSounds) return;
    _ringbackPlaying = true;
    unawaited(_player.loop(NotificationSound.ringback));
  }

  void _stopRingback() {
    if (!_ringbackPlaying) return;
    _ringbackPlaying = false;
    unawaited(_player.stopLoop());
  }

  /// Set once a call that is not up has sounded its failure; comeback attempts reword it.
  bool _failureSounded = false;

  void _handleVoiceError(VoiceState? previous, VoiceState next) {
    final up = next.state == VoiceSessionState.connected;
    final asked = previous?.joining != true && next.joining && !next.rejoining;
    if (up || asked || next.channelId != previous?.channelId) {
      _failureSounded = false;
    }
    if (next.error == null || next.error == previous?.error) return;
    if (!_ref.read(messageSoundSettingsProvider)) return;
    if (!up) {
      if (_failureSounded) return;
      _failureSounded = true;
    }
    unawaited(_player.play(NotificationSound.error));
  }

  /// [VoiceController] fans `states` and `participantChanges` in from two
  /// independent streams, so the event that flips [VoiceState.state] to
  /// [VoiceSessionState.connected] carries whatever stale `participants`
  /// list preceded it - the real roster arrives moments later on the other
  /// stream. Treating that first, empty-or-stale reading as the baseline
  /// would let the real roster, arriving right after it, read as a burst of
  /// live joins for everyone already in the room. [identical] below is what
  /// tells the two apart: the stale reading carries the exact same list
  /// instance, since nothing copied a new one into it.
  void _handleRosterChange(VoiceState? previous, VoiceState next) {
    final over = next.state == VoiceSessionState.idle && !next.rejoining;
    if (over || next.channelId != previous?.channelId) _flaps.clear();
    if (next.state != VoiceSessionState.connected) {
      _rosterBaseline = null;
      return;
    }
    if (identical(next.participants, previous?.participants)) return;
    final selfId = _ref.read(apiProvider).session.tokens?.userId;
    final current = {
      for (final p in next.participants)
        if (p.identity != selfId) p.identity,
    };
    final diff = diffRoster(_rosterBaseline, current);
    _rosterBaseline = diff.baseline;
    if (diff.joined.isNotEmpty) _stopRingback();
    // Asked before the toggles below, so the gate sees every change.
    final arrived = diff.joined.where(_flaps.joined).toList();
    final gone = diff.left.where(_flaps.left).toList();
    if (arrived.isEmpty && gone.isEmpty) return;
    if (!_ref.read(voiceSettingsControllerProvider).joinLeaveSoundsEnabled) {
      return;
    }
    // +1 for this device's own presence, excluded from `current` above.
    if (current.length + 1 > soundsDisabledAboveParticipants) return;
    if (arrived.isNotEmpty) {
      unawaited(_player.play(NotificationSound.memberJoin));
    }
    if (gone.isNotEmpty) {
      unawaited(_player.play(NotificationSound.memberLeave));
    }
  }

  // --- An incoming DM call ---

  /// [DmCallRingController] already excludes this device's own outgoing
  /// ring (`callerId == selfId`) from ever becoming `incoming`, so the only
  /// guard left here is the same one the old activity-based version kept:
  /// never ring for a channel this device is already on.
  void _onIncomingRingChanged(
    IncomingDmCallRing? previous,
    IncomingDmCallRing? next,
  ) {
    if (next != null) {
      _startRinging(next);
    } else if (previous != null) {
      unawaited(_player.stopLoop());
    }
  }

  void _startRinging(IncomingDmCallRing ring) {
    if (!_ref.read(voiceSettingsControllerProvider).callRingSoundEnabled) {
      return;
    }
    if (ring.channelId == _ref.read(voiceControllerProvider).channelId) return;
    unawaited(_player.loop(NotificationSound.callRing));
    _haptic(_callRingHaptic);
  }

  /// Silences every sound before a call connects, so none plays over the call.
  Future<void> stopAllForCall() {
    _ringbackPlaying = false;
    return _player.stopAll();
  }

  void dispose() {
    _disposed = true;
    _removeCallYield?.call();
    unawaited(_messages.cancel());
    _voiceSub.close();
    _ringSub.close();
    _outgoingSub.close();
    _sentSub.close();
    unawaited(_player.dispose());
  }
}

final notificationSoundControllerProvider =
    Provider<NotificationSoundController>((ref) {
      final controller = NotificationSoundController(ref);
      ref.onDispose(controller.dispose);
      return controller;
    });
