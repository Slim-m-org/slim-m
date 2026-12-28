// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The offer a spoken "kick" or "timeout" makes (decision 0113): who the
/// heard name could mean, held until the person picks one and presses the
/// button. The frame changes nothing; the ordinary kick or timeout route does.
///
/// The clocks only run while the card is drawn with the app focused, so a
/// prompt that arrived while someone was away is still there when they look.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/app_lifecycle.dart';
import '../../../providers/live_events.dart';
import '../../../providers/app_lock_controller.dart';
import '../../../api_failure.dart';
import '../../accounts/providers/account_slot.dart';
import '../../members/providers/member_actions.dart';
import '../../members/providers/member_presence.dart';
import '../../modules/providers/running_game.dart';
import 'call_audio_ask.dart';
import 'dm_call_ring_controller.dart';
import 'picture_in_picture.dart';
import 'voice_flags.dart';

/// Time on screen, with the app focused, before a prompt gives up.
const spokenConfirmSeenFor = 60;

/// Time on screen before a "nobody matched" notice goes.
const spokenNoticeSeenFor = 5;

/// How long after it arrived a prompt can still be answered, whatever else.
const spokenConfirmTotalFor = Duration(minutes: 5);

/// How long the card must be seen, unpressed, before a press counts.
const spokenConfirmReadyAfter = Duration(seconds: 1);

class SpokenConfirmState {
  const SpokenConfirmState({
    this.request,
    this.chosen,
    this.busy = false,
    this.error,
    this.ready = false,
    this.serial = 0,
  });

  final api.VoiceCommandConfirm? request;

  /// The row picked; null until the person picks one.
  final String? chosen;
  final bool busy;
  final String? error;

  /// Whether a press is taken yet.
  final bool ready;

  /// Counts the prompts opened, so a repeat of the same words is told apart.
  final int serial;

  SpokenConfirmState copyWith({
    String? chosen,
    bool clearChosen = false,
    bool? busy,
    String? error,
    bool clearError = false,
    bool? ready,
  }) => SpokenConfirmState(
    request: request,
    chosen: clearChosen ? null : (chosen ?? this.chosen),
    busy: busy ?? this.busy,
    error: clearError ? null : (error ?? this.error),
    ready: ready ?? this.ready,
    serial: serial,
  );
}

/// Whether something that needs an answer sooner has the screen.
final spokenConfirmHeldProvider = Provider<bool>((ref) {
  if (!ref.watch(accountActiveProvider)) return true;
  if (ref.watch(runningGameProvider.select((g) => g?.size == GameSize.full))) {
    return true;
  }
  final ringing = ref.watch(
    dmCallRingControllerProvider.select((s) => s.visibleIncoming != null),
  );
  return ringing ||
      ref.watch(pendingCallAudioAskProvider) != null ||
      ref.watch(pictureInPictureFeedProvider) != null ||
      ref.watch(appLockControllerProvider);
});

bool _same(api.VoiceCommandConfirm a, api.VoiceCommandConfirm b) =>
    a.action == b.action &&
    a.duration == b.duration &&
    a.candidates.map((c) => c.userId).join(',') ==
        b.candidates.map((c) => c.userId).join(',');

class SpokenConfirmController extends Notifier<SpokenConfirmState> {
  Timer? _tick;
  Timer? _ready;
  Timer? _total;
  int _seen = 0;
  bool _alive = true;
  bool _engaged = false;
  bool _accessible = false;

  @override
  SpokenConfirmState build() {
    final events = ref.read(liveEventsProvider).listen((event) {
      if (event is api.VoiceCommandConfirm) _arrived(event);
    });
    ref.onDispose(() {
      _alive = false;
      _stopClocks();
      _total?.cancel();
      unawaited(events.cancel());
    });
    ref.listen(voiceChannelAtOnce, (_, channel) {
      final open = state.request;
      if (open != null && open.channelId != channel) close();
    });
    ref.listen(spokenConfirmHeldProvider, (_, _) => _sync());
    ref.listen(appFocusedProvider, (_, _) => _sync());
    return const SpokenConfirmState();
  }

  bool get _drawn =>
      state.request != null && !ref.read(spokenConfirmHeldProvider);

  void _arrived(api.VoiceCommandConfirm frame) {
    if (ref.read(voiceChannelAtOnce) != frame.channelId) return;
    final open = state.request;
    if (state.busy || state.error != null) return;
    if (frame.candidates.isEmpty) {
      if (open != null || ref.read(spokenConfirmHeldProvider)) return;
    } else if (open != null && _same(open, frame)) {
      return;
    }
    _total?.cancel();
    _total = Timer(spokenConfirmTotalFor, _expireTotal);
    _seen = 0;
    state = SpokenConfirmState(request: frame, serial: state.serial + 1);
    _stopClocks();
    _sync();
  }

  void _expireTotal() {
    if (state.busy) {
      _total = Timer(const Duration(seconds: 5), _expireTotal);
      return;
    }
    close();
  }

  void _stopClocks() {
    _tick?.cancel();
    _tick = null;
    _ready?.cancel();
    _ready = null;
  }

  void _sync() {
    if (!_alive) return;
    final running = _drawn && ref.read(appFocusedProvider);
    if (!running) {
      _stopClocks();
      if (state.ready) state = state.copyWith(ready: false);
      return;
    }
    if (!state.ready) _ready ??= Timer(spokenConfirmReadyAfter, _becomeReady);
    _tick ??= Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  void _becomeReady() {
    _ready = null;
    if (_alive && state.request != null) state = state.copyWith(ready: true);
  }

  void _onTick() {
    if (state.busy || state.error != null) return;
    final asking = !(state.request?.candidates.isEmpty ?? true);
    if (asking && (_engaged || _accessible)) return;
    _seen += 1;
    final limit = asking ? spokenConfirmSeenFor : spokenNoticeSeenFor;
    if (_seen >= limit) close();
  }

  /// Keyboard focus or the pointer is inside the card, so the clock waits.
  void setEngaged(bool engaged) => _engaged = engaged;

  /// A screen reader is in use, so the prompt never runs out on its own.
  void setAccessible(bool accessible) => _accessible = accessible;

  bool _pressTaken() {
    if (state.ready) return true;
    _ready?.cancel();
    if (_drawn && ref.read(appFocusedProvider)) {
      _ready = Timer(spokenConfirmReadyAfter, _becomeReady);
    }
    return false;
  }

  void close() {
    if (!_alive || state.request == null) return;
    _stopClocks();
    _total?.cancel();
    _total = null;
    _engaged = false;
    state = SpokenConfirmState(serial: state.serial);
  }

  void choose(String userId) {
    if (state.busy || !_pressTaken()) return;
    state = state.copyWith(chosen: userId, clearError: userId != state.chosen);
  }

  void clearChoice() {
    if (state.chosen == null || state.busy) return;
    state = state.copyWith(clearChosen: true, clearError: true);
  }

  Future<void> submit() async {
    final request = state.request;
    final chosen = state.chosen;
    if (request == null || chosen == null || state.busy) return;
    if (!_pressTaken()) return;
    final person = request.candidates.where((c) => c.userId == chosen);
    if (person.isEmpty) return;
    final actions = ref.read(memberActionsProvider);
    final container = ref.container;
    final eject = request.action == api.VoiceCommandAction.eject;
    final serial = state.serial;
    state = state.copyWith(busy: true, clearError: true);
    String? failure;
    try {
      if (eject) {
        await actions.kickVoiceParticipant(request.channelId, chosen);
      } else {
        await actions.timeOutMember(
          userId: chosen,
          duration: request.duration ?? const Duration(minutes: 5),
          onlyIfNone: true,
        );
        refreshRostersAfterModeration(container);
      }
    } on Object catch (error, stack) {
      failure = reportFailureSentence(
        api.LogTag.ui,
        eject
            ? 'eject ${api.notForLog(person.first.displayName)} from the call'
            : 'time this member out',
        error,
        stack,
      );
    }
    if (!_alive || state.request != request || state.serial != serial) return;
    if (failure == null) {
      close();
    } else {
      state = state.copyWith(busy: false, error: failure);
    }
  }

  /// Runs the same press again after a failure.
  Future<void> retry() => submit();
}

final spokenConfirmProvider =
    NotifierProvider<SpokenConfirmController, SpokenConfirmState>(
      SpokenConfirmController.new,
    );
