// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The seek a viewer has asked for and the room has not reported yet.
///
/// Presses add up here and one seek goes out a moment after the last, so ten
/// quick presses are one request. The bar shows the target until the session
/// reports a newer epoch, or falls back after [seekHoldTimeout], so a seek the
/// bot never carried out does not leave the bar lying.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../members/providers/bot_ui_uses.dart';
import 'watch_room.dart';

/// How long after the last press the one seek is sent.
const Duration seekSendDelay = Duration(milliseconds: 350);

/// How long a sent seek holds the bar before the session's own position returns.
const Duration seekHoldTimeout = Duration(seconds: 6);

/// How close the room has to be to the target for a newer epoch to be this
/// seek's answer rather than an earlier one's.
const Duration seekAnswerSlack = Duration(seconds: 5);

/// How far the back and forward buttons and the arrow keys move.
const Duration seekStep = Duration(seconds: 10);

class PlayerSeekState {
  const PlayerSeekState({this.target, this.sentAtEpoch, this.sentAt});

  /// Where the viewer wants the film, or null when the session's own position shows.
  final Duration? target;

  /// The session's epoch when [target] went out; null while it is still being aimed.
  final int? sentAtEpoch;
  final DateTime? sentAt;

  /// Whether a sent seek has been answered, by a newer epoch that stands at the
  /// [target], or has held long enough. The answer to an earlier seek can come in
  /// after a later one went out, and must not pull the bar back.
  bool settledAt({
    required int epoch,
    required DateTime now,
    required Duration position,
  }) {
    final at = sentAt;
    final sentEpoch = sentAtEpoch;
    if (at == null || sentEpoch == null) return false;
    if (now.difference(at) > seekHoldTimeout) return true;
    return epoch > sentEpoch && (position - target!).abs() <= seekAnswerSlack;
  }
}

/// What a seek needs to know about the session it aims at.
typedef SeekAim = ({
  String botId,
  String seekControlId,
  Duration duration,
  Duration position,
  int epoch,
});

class PlayerSeekController
    extends AutoDisposeFamilyNotifier<PlayerSeekState, String> {
  Timer? _timer;
  SeekAim? _aim;

  @override
  PlayerSeekState build(String channelId) {
    ref.onDispose(() => _timer?.cancel());
    return const PlayerSeekState();
  }

  /// Moves the target by [delta] from where it already is, or from the room's position.
  void nudge(SeekAim aim, Duration delta) =>
      aimAt(aim, (state.target ?? aim.position) + delta);

  /// Aims at [at], clamped to the film, and schedules the one seek.
  void aimAt(SeekAim aim, Duration at) {
    _aim = aim;
    final clamped = at < Duration.zero
        ? Duration.zero
        : (at > aim.duration ? aim.duration : at);
    state = PlayerSeekState(target: clamped);
    _timer?.cancel();
    _timer = Timer(seekSendDelay, _send);
  }

  void _send() {
    final aim = _aim;
    final target = state.target;
    if (aim == null || target == null) return;
    state = PlayerSeekState(
      target: target,
      sentAtEpoch: aim.epoch,
      sentAt: ref.read(watchClockProvider)(),
    );
    unawaited(
      ref
          .read(botUiUsesProvider.notifier)
          .useCallControl(
            channelId: arg,
            botId: aim.botId,
            entryId: aim.seekControlId,
            optionId: target.inMilliseconds.toString(),
            latestWins: true,
          ),
    );
  }

  /// Lets the session's position back once [PlayerSeekState.settledAt] says so.
  void settle({
    required int epoch,
    required DateTime now,
    required Duration position,
  }) {
    if (state.settledAt(epoch: epoch, now: now, position: position)) {
      state = const PlayerSeekState();
    }
  }
}

final playerSeekProvider = NotifierProvider.autoDispose
    .family<PlayerSeekController, PlayerSeekState, String>(
      PlayerSeekController.new,
    );
