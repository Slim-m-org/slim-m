// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How long ago somebody asked for a call, for every join that waits on a read first.
library;

import 'package:clock/clock.dart';

/// The press or arrival a join answers.
///
/// Once it is no longer [isFresh], a join is made only where the person still has its page before them:
/// they may have left it, covered it or put the phone away while the reads were waited for.
class JoinPress {
  JoinPress() : _at = clock.now();

  /// For the join at the end of a wait, which nobody presses for then.
  JoinPress.none() : _at = null;

  static const _fresh = Duration(milliseconds: 500);

  /// By the wall clock: a computer's sleep stops every timer.
  DateTime? _at;

  bool get isFresh {
    final at = _at;
    return at != null && clock.now().difference(at) < _fresh;
  }

  /// The person pressed again, for the same join.
  void renew() => _at = clock.now();
}
