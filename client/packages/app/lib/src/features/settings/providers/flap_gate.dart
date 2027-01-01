// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps one person's unstable connection from announcing them over and over.
library;

import 'package:clock/clock.dart';

/// How long someone must stay in, or out, before their comings and goings are announced again.
const kFlapQuiet = Duration(seconds: 30);

/// Asked at every join and leave; the answer is whether to announce that one.
class FlapGate {
  /// When each person who has left last changed.
  final _changed = <String, DateTime>{};

  bool left(String id) {
    final unsettled = _unsettled(id);
    _changed[id] = clock.now();
    return !unsettled;
  }

  bool joined(String id) {
    if (!_unsettled(id)) {
      _changed.remove(id);
      return true;
    }
    _changed[id] = clock.now();
    return false;
  }

  void clear() => _changed.clear();

  bool _unsettled(String id) {
    final last = _changed[id];
    return last != null && clock.now().difference(last) < kFlapQuiet;
  }
}
