// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Makes a join that met an absent server once the server answers again.
library;

import 'dart:async';

import 'package:clock/clock.dart';

import '../../../backoff.dart';

/// Why a join did not start: nothing joins unannounced, nor behind anybody's back.
enum JoinHold {
  /// The server was away when the join was tried.
  serverAway("The server couldn't be reached."),
  noticeUnread("Couldn't check whether this call is written down."),

  /// The checks took a while, and by then the person no longer had the page before them.
  leftPage('You left this page before the call started.');

  const JoinHold(this.message);

  final String message;
}

/// Keeps the [JoinHold] of a screen's join and, when the server is only away, makes that join later.
class JoinWhenBack {
  JoinWhenBack({
    required this.isBack,
    required this.isLookedAt,
    required this.onGivenUp,
  });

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

  /// Whether the person still has the waiting page before them; without that nothing joins.
  final bool Function() isLookedAt;

  /// Called when the wait ends without a join; from then on only the person can try again.
  final void Function() onGivenUp;

  JoinHold? _hold;
  void Function(DateTime until)? _join;

  /// By the wall clock: a computer's sleep stops every timer.
  DateTime? _until;
  Timer? _next;
  Timer? _end;
  int _asked = 0;

  bool get waiting => _join != null;

  /// What the person reads, null while nothing holds the join.
  String? get message => waiting
      ? "The server can't be reached. You'll join when it's back."
      : _hold?.message;

  /// With a [join], it is made once the server answers.
  /// It is handed the end of the wait, which it gives back as [until] when it fails too, so that a server that comes and goes does not prolong it.
  void set(
    JoinHold hold, {
    void Function(DateTime until)? join,
    DateTime? until,
  }) {
    clear();
    _hold = hold;
    if (join == null) return;
    final end = until ?? clock.now().add(patience);
    final left = end.difference(clock.now());
    if (left <= Duration.zero) return;
    _join = join;
    _until = end;
    _end = Timer(left, _giveUp);
    _schedule();
  }

  void _schedule() {
    _next?.cancel();
    _next = Timer(_asks.delay(_asked++), askNow);
  }

  /// Asks at once, for whoever learns that the server may be back.
  Future<void> askNow() async {
    final (join, until) = (_join, _until);
    if (join == null || until == null) return;
    final back = await isBack();
    if (!identical(join, _join)) return;
    if (!clock.now().isBefore(until)) return _giveUp();
    if (!back) return _schedule();
    if (!isLookedAt()) return _giveUp();
    cancel();
    join(until);
  }

  void _giveUp() {
    cancel();
    onGivenUp();
  }

  /// Forgets the join; what the person reads says no more that it will come.
  void cancel() {
    _next?.cancel();
    _end?.cancel();
    _join = null;
    _until = null;
    _asked = 0;
  }

  void clear() {
    cancel();
    _hold = null;
  }
}
