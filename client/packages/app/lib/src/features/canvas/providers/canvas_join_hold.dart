// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Why the board's last join did not start, and the join that waits for an
/// absent server, in the voice screen's way (`JoinWhenBack`).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../sync/providers/sync_status.dart';
import '../../voice/providers/join_when_back.dart';
import '../../voice/providers/transcription_notice.dart';
import '../../voice/providers/voice_flags.dart';

/// The sentence in the board's own notice, null while nothing holds its join.
/// Forgotten once this channel's call is joining or up, by whichever way.
class CanvasJoinHold extends AutoDisposeFamilyNotifier<String?, String> {
  late JoinWhenBack _wait;
  bool Function() _seen = () => false;

  @override
  String? build(String channelId) {
    _wait = JoinWhenBack(
      isBack: () =>
          answersForNotice(ref.read(transcriptionNoticeActionsProvider)),
      isLookedAt: () => _seen(),
      onGivenUp: _show,
    );
    ref.onDispose(_wait.cancel);
    ref.listen(
      voiceFlagsProvider.select(
        (voice) =>
            voice.inCallStageFor(channelId) ||
            (voice.channelId == channelId && voice.joining),
      ),
      (_, underWay) {
        if (underWay) clear();
      },
    );
    ref.listen(syncResyncProvider, (_, _) => _wait.askNow());
    return null;
  }

  /// With a [join], it is made once the server answers, while [seen] still says the board is looked at.
  void set(
    JoinHold hold, {
    required bool Function() seen,
    void Function(DateTime until)? join,
    DateTime? until,
  }) {
    _seen = seen;
    _wait.set(hold, join: join, until: until);
    _show();
  }

  void clear() {
    _wait.clear();
    _show();
  }

  void _show() => state = _wait.message;
}

final canvasJoinHoldProvider = NotifierProvider.autoDispose
    .family<CanvasJoinHold, String?, String>(CanvasJoinHold.new);
