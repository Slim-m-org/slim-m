// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The numbers beside the entries of Space settings: what waits for an answer.
/// Each is null with nothing waiting, and for whoever may not answer it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../admin_alerts/providers/admin_alerts.dart';
import '../../join_wait/providers/join_requests.dart';
import '../../members/providers/reports_controller.dart';
import '../../move_server/providers/claim_requests.dart';
import 'dock_outdated.dart';

String? _count(int waiting, {bool more = false}) =>
    waiting == 0 ? null : '$waiting${more ? '+' : ''}';

/// Open reports. The server has no count, so the queue itself is loaded, a
/// page at a time: "50+" is as far as it goes until more of it is read.
final openReportsCountProvider = Provider.autoDispose<String?>((ref) {
  if (!ref.watch(myPermissionsProvider).hasPermission(Perm.manageMessages)) {
    return null;
  }
  final queue = ref.watch(reportsControllerProvider);
  return _count(queue.items.length, more: queue.more);
});

/// People who wait to be let in, and members who claim old messages.
final joiningCountProvider = Provider.autoDispose<String?>((ref) {
  final people = ref.watch(joinRequestCountProvider);
  if (!ref.watch(myPermissionsProvider).hasPermission(Perm.administrator)) {
    return _count(people);
  }
  final claims = ref.watch(waitingClaimRequestsProvider).valueOrNull;
  final asking = claims?.items.fold(0, (sum, person) => sum + person.waiting);
  return _count(people + (asking ?? 0), more: claims?.next != null);
});

/// Whether a list of people stands on Joining, or the word that it did not load.
final joiningHasListProvider = Provider.autoDispose<bool>((ref) {
  bool hasFailed(AsyncValue<Object?> list) => list.hasError && !list.hasValue;
  return ref.watch(joiningCountProvider) != null ||
      hasFailed(ref.watch(joinRequestsProvider)) ||
      (ref.watch(myPermissionsProvider).hasPermission(Perm.administrator) &&
          hasFailed(ref.watch(waitingClaimRequestsProvider)));
});

/// Open alerts, but the one about claims: [joiningCountProvider] has those.
/// Muted alerts are not sent on change, so their number could be old.
final openAlertsCountProvider = Provider.autoDispose<String?>((ref) {
  final alerts = ref.watch(adminAlertsProvider).valueOrNull;
  if (alerts == null || alerts.muted) return null;
  return _count(alerts.open.where((a) => a.kind != claimRequestsAlert).length);
});

final moduleUpdatesCountProvider = Provider.autoDispose<String?>(
  (ref) => _count(ref.watch(moduleUpdateCountProvider)),
);
