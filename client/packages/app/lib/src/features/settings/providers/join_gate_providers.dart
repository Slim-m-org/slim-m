// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The join gate: the rules every member reads, and the admin's settings.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/live_events.dart';

/// Waits between tries of a failed rules read; the last one repeats.
const rulesRetryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 15),
  Duration(seconds: 30),
];

/// Watched by [spaceRulesProvider], so the count outlives the reads it spaces out.
final _rulesFailuresProvider = Provider.autoDispose((ref) => _Failures());

class _Failures {
  int count = 0;

  Duration next() {
    final last = rulesRetryDelays.length - 1;
    return rulesRetryDelays[count < last ? count++ : last];
  }
}

/// The rules and whether this account still has to accept them. Null from a
/// server too old to have a gate, so nobody is ever shown a gate it lacks.
final spaceRulesProvider = FutureProvider.autoDispose<api.SpaceRules?>((
  ref,
) async {
  rereadFailedOnLive(ref);
  final failures = ref.watch(_rulesFailuresProvider);
  Timer? retry;
  Duration? owed;
  var isGone = false;
  void ask() {
    final wait = owed;
    if (wait != null) retry = Timer(wait, ref.invalidateSelf);
  }

  // Only while somebody looks: onCancel runs as the last screen goes, ahead of the disposal.
  ref.onCancel(() => retry?.cancel());
  ref.onResume(ask);
  ref.onDispose(() {
    isGone = true;
    retry?.cancel();
  });
  try {
    final rules = await ref.watch(apiProvider).spaceRules();
    failures.count = 0;
    return rules;
  } on api.NotFoundException catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'This server has no join rules to show',
      error,
      stack,
    );
    return null;
  } catch (error, stack) {
    api.AppLog.swallowed(
      api.LogTag.ui,
      'Could not read the rules, asking again',
      error,
      stack,
    );
    // Nobody else asks once sync is live, and a missed answer hides the way in.
    if (!isGone) {
      owed = failures.next();
      ask();
    }
    rethrow;
  }
});

/// Whether this account still has the rules to accept; false until the server said so.
///
/// A select and not a provider of its own, which would keep the retry timer alive after the last screen.
final rulesPending = spaceRulesProvider.select(
  (rules) => rules.valueOrNull?.pending ?? false,
);

/// How many open screens say it themselves, so the banner can stay out of their way.
final rulesBarsShownProvider = StateProvider.autoDispose<int>((ref) => 0);

/// The admin's view of the gate; requires MANAGE_SERVER.
final joinGateProvider = FutureProvider.autoDispose<api.JoinGate>(
  (ref) => rereadFailedOnLive(ref).watch(apiProvider).joinGate(),
);
