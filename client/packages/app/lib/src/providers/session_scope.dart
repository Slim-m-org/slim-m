// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one place that says a session here has ended or changed hands.
///
/// A provider that holds anything of the person signed in calls [followSession]
/// or [onSessionChange] from its build, and then nothing of theirs reaches the
/// next one, however the session ended. What belongs to the device (theme,
/// window size, chosen devices) does not. `session_follow_gate_test.dart`
/// keeps the list of the providers that call neither.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart';

/// Counts the changes of who is signed in, and of which server is asked. A token rotation is neither.
class SessionEpoch extends Notifier<int> {
  int _epoch = 0;
  (String?, Uri)? _seen;

  @override
  int build() {
    final session = ref.watch(sessionProvider);
    final server = ref.watch(serverUrlProvider);
    // A rebuild alone is no change: a late notice of the sign-in already counted must not empty anything.
    bool moved(String? person) {
      final now = (person, server);
      final changed = _seen != null && _seen != now;
      _seen = now;
      return changed;
    }

    if (moved(session.tokens?.userId)) _epoch++;
    final changes = session.changes.listen((tokens) {
      if (moved(tokens?.userId)) state = ++_epoch;
    });
    ref.onDispose(changes.cancel);
    return _epoch;
  }
}

final sessionEpochProvider = NotifierProvider<SessionEpoch, int>(
  SessionEpoch.new,
);

/// Rebuilds the provider behind [ref], so empty, when the session here changes.
void followSession(Ref ref) => ref.watch(sessionEpochProvider);

/// Runs [then] when the session here changes, for what must be stopped rather than rebuilt.
void onSessionChange(Ref ref, void Function() then) =>
    ref.listen(sessionEpochProvider, (_, _) => then());

/// Asked before a request, and then true while its answer is still for the same person.
/// It asks the session itself, as a provider's `ref` may not be read once the session changed under it.
bool Function() sameSessionCheck(Ref ref) {
  final session = ref.read(sessionProvider);
  final person = session.tokens?.userId;
  final signIns = session.signIns;
  return () => session.tokens?.userId == person && session.signIns == signIns;
}
