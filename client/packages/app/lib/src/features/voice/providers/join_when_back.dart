// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Makes a join that met an absent server once the server answers again.
library;

import 'dart:async';

import '../../../backoff.dart';

/// Why a join did not start: the transcription notice could not be checked, so nothing joins unannounced.
enum JoinHold {
  /// The server is away; the join may be made once it is back.
  serverAway("The server can't be reached."),
  noticeUnread('Could not check the transcription notice.');

  const JoinHold(this.message);

  final String message;
}

/// Keeps the [hold] of a screen's join and, when the server is only away, makes that join later.
class JoinWhenBack {
  JoinWhenBack({required this.isBack, required this.onGivenUp});

  /// Bounded, so that nobody's microphone opens long after they walked away.
  static const patience = Duration(minutes: 2);

  /// Spread, so that the callers of one server do not all ask at once.
  static const _asks = Backoff(
    base: Duration(seconds: 2),
    cap: Duration(seconds: 8),
    jitterFraction: 1,
  );

  /// Asks the server for something small.
  final Future<bool> Function() isBack;

  /// Called once [patience] is over; from then on only the person can try again.
  final void Function() onGivenUp;

  JoinHold? _hold;
  void Function()? _join;
  Timer? _next;
  Timer? _end;
  int _asked = 0;

  /// What the person reads, null while nothing holds the join.
  String? get message => switch (_hold) {
    final hold? when _join != null =>
      "${hold.message} You'll join when it's back.",
    final hold => hold?.message,
  };

  /// With a [join], it is made once the server answers.
  void set(JoinHold hold, {void Function()? join}) {
    clear();
    _hold = hold;
    if (join == null) return;
    _join = join;
    _end = Timer(patience, () {
      cancel();
      onGivenUp();
    });
    _schedule();
  }

  void _schedule() {
    _next?.cancel();
    _next = Timer(_asks.delay(_asked++), askNow);
  }

  /// Asks at once, for whoever learns that the server may be back.
  Future<void> askNow() async {
    final join = _join;
    if (join == null) return;
    final back = await isBack();
    if (!identical(join, _join)) return;
    if (!back) return _schedule();
    cancel();
    join();
  }

  /// Forgets the join; what the person reads says no more that it will come.
  void cancel() {
    _next?.cancel();
    _end?.cancel();
    _join = null;
    _asked = 0;
  }

  void clear() {
    cancel();
    _hold = null;
  }
}
