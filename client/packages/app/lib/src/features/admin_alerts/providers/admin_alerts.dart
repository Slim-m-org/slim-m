// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Operator alerts for someone who can manage the server.
///
/// `null` for everyone else, so a member never calls the route. The server
/// sends `admin_alerts.changed` only to an unmuted holder, and each one
/// re-reads the list.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../permissions.dart';
import '../../../providers/live_events.dart';
import '../../../providers/providers.dart';
import '../../../routing/routes.dart';
import '../../../sync/providers/sync_settling.dart';
import '../../../sync/providers/sync_status.dart';

final adminAlertsProvider = FutureProvider.autoDispose<api.AdminAlerts?>((
  ref,
) async {
  ref.watch(syncResyncProvider);
  final me = await ref.watch(meProvider.future);
  if (!me.heldPermissions.hasPermission(Perm.manageServer)) return null;
  final subscription = ref.watch(liveEventsProvider).listen((event) {
    if (event is api.AdminAlertsChanged) ref.invalidateSelf();
  });
  ref.onDispose(() => unawaited(subscription.cancel()));
  final client = ref.watch(apiProvider);
  await syncSettled(ref);
  return client.fetchAdminAlerts();
});

/// The kind that is answered under Account recovery.
const claimRequestsAlert = 'claim_requests';

/// Alerts the admin hid from the banner this session, by kind and subject.
final dismissedAdminAlertsProvider = StateProvider<Set<String>>((ref) => {});

/// Where an alert is dealt with; the ones without a page of their own are listed in Storage.
String adminAlertPlace(api.AdminAlert alert) => alert.kind == claimRequestsAlert
    ? Routes.adminAccountRecovery
    : Routes.adminStorage;

String adminAlertKey(api.AdminAlert alert) => '${alert.kind}:${alert.subject}';

/// The open alerts the banner should show: unmuted and not dismissed.
final bannerAdminAlertsProvider = Provider.autoDispose<List<api.AdminAlert>>((
  ref,
) {
  final alerts = ref.watch(adminAlertsProvider).valueOrNull;
  if (alerts == null || alerts.muted) return const [];
  final dismissed = ref.watch(dismissedAdminAlertsProvider);
  return [
    for (final alert in alerts.open)
      if (!dismissed.contains('${adminAlertKey(alert)}@${alert.raisedAt}'))
        alert,
  ];
});

/// Saves the caller's mute, then re-reads the list so the switch shows what the server holds.
///
/// Takes a container because the pane can close before the server answers.
Future<void> setAdminAlertsMuted(
  ProviderContainer container,
  bool muted,
) async {
  try {
    await container.read(apiProvider).setAdminAlertsMuted(muted);
  } finally {
    container.invalidate(adminAlertsProvider);
  }
}

/// Confirms the exported data key, then re-reads the list the answer cleared.
///
/// Takes a container because the pane can close before the server answers.
Future<void> confirmDataKeyChecksum(
  ProviderContainer container,
  String checksum,
) async {
  await container.read(apiProvider).confirmDataKeyExport(checksum);
  container.invalidate(adminAlertsProvider);
}

/// Hides [alerts] until they recover and open again.
void dismissAdminAlerts(WidgetRef ref, List<api.AdminAlert> alerts) {
  ref.read(dismissedAdminAlertsProvider.notifier).state = {
    ...ref.read(dismissedAdminAlertsProvider),
    for (final alert in alerts) '${adminAlertKey(alert)}@${alert.raisedAt}',
  };
}
