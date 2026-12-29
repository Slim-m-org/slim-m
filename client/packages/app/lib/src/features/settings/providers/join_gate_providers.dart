// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The join gate: the rules every member reads, and the admin's settings.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/live_events.dart';

/// The rules and whether this account still has to accept them. Null from a
/// server too old to have a gate, so nobody is ever shown a gate it lacks.
final spaceRulesProvider = FutureProvider.autoDispose<api.SpaceRules?>((
  ref,
) async {
  rereadFailedOnLive(ref);
  try {
    return await ref.watch(apiProvider).spaceRules();
  } on api.NotFoundException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'This server has no join rules to show',
      error,
      stack,
    );
    return null;
  }
});

/// The admin's view of the gate; requires MANAGE_SERVER.
final joinGateProvider = FutureProvider.autoDispose<api.JoinGate>(
  (ref) => rereadFailedOnLive(ref).watch(apiProvider).joinGate(),
);
