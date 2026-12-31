// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one [VoiceController] test double: pin a state, or script the calls.
library;

import 'package:slimm_app/src/features/voice/providers/call_recap.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_rtc/rtc.dart';

import 'dead_voice_session.dart';

/// Writing `state` is only possible from inside a [VoiceController], so every
/// suite that renders against a known call goes through this class.
///
/// With [recording] false it keeps the real join, leave and toggles and only
/// exposes the state setters. With it true those four are replaced by
/// stubs that append to [calls] and never touch a session.
class FakeVoiceController extends VoiceController {
  FakeVoiceController(
    super.ref, {
    VoiceState? initial,
    VoiceSession? session,
    this.recording = false,
    this.clearsOnLeave = true,
    this.joinOutcome,
    this.callLength,
    this.yourLength,
    this.othersStay = false,
  }) : super(session: session ?? DeadVoiceSession()) {
    if (initial != null) state = initial;
  }

  final bool recording;

  /// Puts the controller in [next], as a call changing would.
  void show(VoiceState next) => state = next;

  /// Whether a recorded leave drops the call; a counting test keeps it up.
  final bool clearsOnLeave;

  /// The state a recorded join lands in; connected to the channel when null.
  final VoiceState? joinOutcome;

  /// When set, a recorded leave ends in a recap of a call this long.
  Duration? callLength;

  /// With [callLength], how much of it this device was in; all of it when null.
  Duration? yourLength;

  /// With [callLength], whether someone is still in the call at hang-up.
  bool othersStay;

  /// Every recorded call, in order: `mute`, `deafen`, `leave` or `join:<id>`, after a `waited`
  /// when it was made for an earlier press.
  final calls = <String>[];

  List<String> get joins => [
    for (final c in calls)
      if (c.startsWith('join:')) c.substring(5),
  ];

  int get leaves => calls.where((c) => c == 'leave').length;

  /// Moves the call to [next], the way a join or a hang-up would.
  void replace(VoiceState next) => state = next;

  /// [replace] under the name several suites already use.
  void set(VoiceState next) => state = next;

  void update(VoiceState Function(VoiceState) change) => state = change(state);

  void connect({String channelId = 'c1'}) => state = VoiceState(
    state: VoiceSessionState.connected,
    channelId: channelId,
  );

  void hangUp() => state = const VoiceState();

  /// The call dies on its own, as a lost connection would.
  void drop(String channelId) => state = VoiceState(
    state: VoiceSessionState.failed,
    channelId: channelId,
    error: 'Connection lost.',
  );

  @override
  Future<void> join(String channelId, {bool muted = false}) {
    if (!recording) return super.join(channelId, muted: muted);
    calls.add('join:$channelId');
    state =
        joinOutcome ??
        VoiceState(state: VoiceSessionState.connected, channelId: channelId);
    return Future.value();
  }

  @override
  Future<void> joinWaited(DateTime until, Future<void> Function() join) {
    if (recording) calls.add('waited');
    return super.joinWaited(until, join);
  }

  @override
  Future<void> leave() {
    if (!recording) return super.leave();
    calls.add('leave');
    final length = callLength;
    final channelId = state.channelId;
    if (length != null && channelId != null) {
      final now = DateTime.now();
      state = VoiceState(
        recap: CallRecap(
          channelId: channelId,
          startedAt: now.subtract(length),
          joinedAt: yourLength == null ? null : now.subtract(yourLength!),
          endedAt: now,
          others: [
            if (othersStay)
              CallParticipantActivity(
                identity: 'kiki',
                name: 'Kiki',
                joinedAt: now.subtract(length),
              ),
          ],
          sharedScreen: false,
        ),
        justLeftChannelId: channelId,
        justLeftAt: now,
      );
    } else if (clearsOnLeave) {
      state = const VoiceState();
    }
    return Future.value();
  }

  @override
  Future<void> toggleMicrophone() {
    if (!recording) return super.toggleMicrophone();
    calls.add('mute');
    return Future.value();
  }

  @override
  Future<void> toggleDeafen() {
    if (!recording) return super.toggleDeafen();
    calls.add('deafen');
    return Future.value();
  }
}
