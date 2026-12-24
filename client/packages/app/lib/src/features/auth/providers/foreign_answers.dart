// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The addresses something other than their server answers at, shared by
/// sign-in and the signed-in recheck (decision 0036). Kept for this run only.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// How long something else may answer before the app says so and offers to carry on.
final foreignAnswerPatienceProvider = Provider<Duration>(
  (ref) => const Duration(minutes: 3),
);

final foreignAnswersProvider = Provider<ForeignAnswers>(
  (ref) => ForeignAnswers(ref.watch(foreignAnswerPatienceProvider)),
);

class ForeignAnswers {
  ForeignAnswers(this.patience, {Duration Function()? clock})
    : _clock = clock ?? _running();

  final Duration patience;
  final Duration Function() _clock;
  final _stretches = <String, ({Duration first, Duration last})>{};
  final _accepted = <String>{};

  static Duration Function() _running() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The longest silence between wrong answers that still counts as one stretch.
  static const quiet = Duration(minutes: 10);

  /// A wrong answer more than [quiet] after the one before starts a new stretch.
  void seen(Uri server) {
    final now = _clock();
    final stretch = _stretches[server.origin];
    final unbroken = stretch != null && now - stretch.last <= quiet;
    _stretches[server.origin] = (
      first: unbroken ? stretch.first : now,
      last: now,
    );
  }

  void gone(Uri server) => _stretches.remove(server.origin);

  /// Whether [server] has been answered wrongly for [patience] without a break.
  bool longFor(Uri server) {
    final stretch = _stretches[server.origin];
    return stretch != null && stretch.last - stretch.first >= patience;
  }

  /// The person chose to use [server] although something else answers there.
  void accept(Uri server) => _accepted.add(server.origin);

  bool accepted(Uri server) => _accepted.contains(server.origin);
}
