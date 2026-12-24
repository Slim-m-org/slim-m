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
  ForeignAnswers(this.patience);

  final Duration patience;
  final _since = <String, Stopwatch>{};
  final _accepted = <String>{};

  void seen(Uri server) =>
      _since.putIfAbsent(server.origin, () => Stopwatch()..start());

  void gone(Uri server) => _since.remove(server.origin);

  /// Whether [server] has been answered for longer than [patience].
  bool longFor(Uri server) {
    final since = _since[server.origin];
    return since != null && since.elapsed >= patience;
  }

  /// The person chose to use [server] although something else answers there.
  void accept(Uri server) => _accepted.add(server.origin);

  bool accepted(Uri server) => _accepted.contains(server.origin);
}
