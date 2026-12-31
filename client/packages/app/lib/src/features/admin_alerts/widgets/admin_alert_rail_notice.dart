// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The operator alert, at the foot of the channel rail while one is open.
///
/// It arrives and leaves on its own, so it takes its room from the bottom of
/// the list: no row, header or open page moves under a pointer. Mounts nothing
/// when there is nothing to show.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/admin_alerts.dart';

class AdminAlertRailNotice extends ConsumerWidget {
  const AdminAlertRailNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final alerts = ref.watch(bannerAdminAlertsProvider);
    if (alerts.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s8),
      child: Semantics(
        liveRegion: true,
        child: _AdminAlertCallout(alerts: alerts),
      ),
    );
  }
}

/// The newest open alert in a sentence, a count of the rest, and the two answers.
class _AdminAlertCallout extends ConsumerWidget {
  const _AdminAlertCallout({required this.alerts});

  final List<api.AdminAlert> alerts;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final more = alerts.length - 1;
    final message = Text.rich(
      // Bounded, so a long detail never crowds the list out of a short window; View has all of it.
      maxLines: 4,
      overflow: TextOverflow.ellipsis,
      TextSpan(
        children: [
          const TextSpan(
            text: 'Server alert: ',
            style: TextStyle(fontWeight: AppWeights.semi),
          ),
          TextSpan(
            text: more > 0
                ? '${alerts.first.detail} (+$more more)'
                : alerts.first.detail,
            style: TextStyle(color: tokens.textPrimary),
          ),
        ],
      ),
    );
    final actions = Wrap(
      spacing: AppSpacing.s8,
      children: [
        AppButton(
          key: const Key('admin-alert-view'),
          label: 'View',
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.sm,
          onPressed: () => context.push(adminAlertPlace(alerts.first)),
        ),
        AppButton(
          key: const Key('admin-alert-dismiss'),
          label: 'Dismiss',
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.sm,
          onPressed: () => dismissAdminAlerts(ref, alerts),
        ),
      ],
    );
    return AppCallout(
      key: const Key('admin-alert-banner'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          message,
          const SizedBox(height: AppSpacing.s8),
          actions,
        ],
      ),
    );
  }
}
