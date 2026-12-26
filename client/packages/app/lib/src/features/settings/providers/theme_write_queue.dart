// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Changes to what every account on this device shares, one after another: the
/// accounts restore side by side, and each has its own controllers.
library;

import 'package:shared_preferences/shared_preferences.dart';

import '../../../providers/space_scoped_preferences.dart';

/// The last change waiting on a store; none while nothing runs.
final _last = Expando<Future<void>>();

/// Runs [change] once every earlier one on the same store has ended. A change
/// must not queue another and wait for it.
Future<T> oneAtATime<T>(
  SharedPreferences prefs,
  Future<T> Function() change,
) async {
  final store = prefs is SpaceScopedPreferences ? prefs.device : prefs;
  final before = _last[store];
  final run = before == null ? change() : before.then((_) => change());
  final ended = run.then<void>((_) {}, onError: (_, _) {});
  _last[store] = ended;
  try {
    return await run;
  } finally {
    if (identical(_last[store], ended)) _last[store] = null;
  }
}
