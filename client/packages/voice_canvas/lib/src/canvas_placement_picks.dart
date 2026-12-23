// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a placement that has been answered may still take the selection.
library;

import 'package:flutter/foundation.dart';

/// Remembers what was selected when each object was asked for, so a late reply never replaces something picked since.
class PlacementPicks {
  PlacementPicks(this._selected, this._group);

  final ValueNotifier<String?> _selected;

  /// The objects picked together, which leave [_selected] empty.
  final ValueNotifier<Set<String>> _group;
  final _atRequest = <String, (String?, Set<String>)>{};

  /// What the last reply selected, which is not a pick: of two quick placements the second still takes over.
  String? _taken;

  /// [id] is being asked for now; a retry under the same id keeps the first answer.
  void requested(String id) =>
      _atRequest.putIfAbsent(id, () => (_selected.value, _group.value));

  /// Selects [id] unless something else was picked since it was asked for.
  bool take(String id) {
    final (before, group) = _atRequest.remove(id) ?? (null, const <String>{});
    final now = _selected.value;
    if (now != null && now != before && now != _taken && now != id) {
      return false;
    }
    if (_group.value.isNotEmpty && !setEquals(_group.value, group)) {
      return false;
    }
    _selected.value = _taken = id;
    return true;
  }
}
