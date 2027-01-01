// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The members who have another Space on their screen, as this connection is
/// told. Kept apart from [PresenceController]'s status map, like the devices,
/// so a member who switches Spaces rebuilds only their own dot.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

class PresenceElsewhereController extends Notifier<Set<String>> {
  @override
  Set<String> build() => const {};

  /// Sets or clears one member. `PresenceController` feeds this from the live
  /// socket, so this holds no subscription of its own.
  void apply(String userId, {required bool elsewhere}) =>
      _apply({userId: elsewhere});

  /// Applies a batch lookup: every id it names is now exactly as told.
  void applyBatch(Iterable<api.PresenceStatus> statuses) =>
      _apply({for (final status in statuses) status.userId: status.elsewhere});

  void _apply(Map<String, bool> told) {
    final changed = {
      for (final entry in told.entries)
        if (entry.value != state.contains(entry.key)) entry.key,
    };
    if (changed.isEmpty) return;
    state = {...state.difference(changed), ...changed.where((id) => told[id]!)};
  }

  /// Forgets everything, for a session ending.
  void clear() => state = const {};
}

final presenceElsewhereProvider =
    NotifierProvider<PresenceElsewhereController, Set<String>>(
      PresenceElsewhereController.new,
    );
