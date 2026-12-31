// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the caller is told of operator alerts, in their own notification
/// settings. Only for somebody who gets them.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/admin_alerts.dart';

class ServerAlertsRow extends ConsumerStatefulWidget {
  const ServerAlertsRow({super.key, required this.muted});

  final bool muted;

  @override
  ConsumerState<ServerAlertsRow> createState() => _ServerAlertsRowState();
}

class _ServerAlertsRowState extends ConsumerState<ServerAlertsRow>
    with GuardedActionState<ServerAlertsRow> {
  bool _lastMute = false;

  Future<void> _setMuted(bool muted) async {
    _lastMute = muted;
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: 'change server alerts',
      action: () => setAdminAlertsMuted(container, muted),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SettingsToggleRow(
        label: 'Server alerts',
        description: 'Pushes and banners when the server needs attention.',
        semanticLabel: 'Notify me of server alerts',
        value: !widget.muted,
        onChanged: (on) => _setMuted(!on),
      ),
      if (actionError case final error?)
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.s16,
            0,
            AppSpacing.s16,
            AppSpacing.s8,
          ),
          child: AppErrorState(
            key: const Key('server-alerts-error'),
            message: error,
            onRetry: () => _setMuted(_lastMute),
            onDismiss: clearActionError,
          ),
        ),
    ],
  );
}
