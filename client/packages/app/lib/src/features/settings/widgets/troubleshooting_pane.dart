// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Troubleshooting pane: the device check, connection test, call stats, a setup replay and,
/// beside a nav, the debug log as an inner page of the same pane.
///
/// A phone has no room for a second level inside a pane, so the row pushes the
/// standalone debug log route there instead. Which one happens follows the
/// window width, never the platform.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' show LogTag;
import 'package:slimm_design_system/design_system.dart';

import '../../../diagnostics/debug_log.dart';
import '../../../diagnostics/debug_log_filter.dart';
import '../../../routing/breakpoints.dart';
import '../../../routing/routes.dart';
import 'call_diagnostics_row.dart';
import 'call_health_row.dart';
import 'connection_route_row.dart';
import 'connection_test_row.dart';
import 'debug_log_page.dart';
import 'debug_log_send_sheet.dart';
import 'mic_sample_row.dart';
import '../../voice/widgets/media_capability_section.dart';
import 'notification_troubleshooting_card.dart';
import 'settings_detail_row.dart';
import 'troubleshooting_rows.dart';
import 'settings_panes_chrome.dart';

/// Whether the debug log is showing inside the pane; dropped with the pane.
final debugLogOpenProvider = StateProvider.autoDispose<bool>((ref) => false);

bool _isWide(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= kSettingsTwoPaneWidth;

class TroubleshootingPane extends ConsumerWidget {
  const TroubleshootingPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(debugLogOpenProvider) && _isWide(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Offstage keeps the check's result while the log is open.
        Offstage(
          offstage: open,
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              MediaCapabilitySection(
                extraRows: [
                  ConnectionRouteRow(),
                  ConnectionTestRow(),
                  CallHealthRow(),
                  CallDiagnosticsRow(),
                  MicSampleRow(),
                  _DebugLogRow(),
                  _SendDebugLogRow(),
                  CallStatsRow(),
                  RunSetupAgainRow(),
                  RunAdminSetupRow(),
                ],
              ),
              NotificationTroubleshootingCard(),
            ],
          ),
        ),
        if (open) const DebugLogPage(),
      ],
    );
  }
}

class _DebugLogRow extends ConsumerWidget {
  const _DebugLogRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref
        .watch(debugLogProvider)
        .where((e) => e.source != LogTag.step)
        .length;
    return SettingsDetailRow(
      icon: AppIcons.debugLog,
      title: 'Debug log',
      detail: count == 0 ? 'Nothing caught this session.' : '$count caught.',
      trailing: const Icon(AppIcons.chevronRight, size: AppSizes.icon16),
      onTap: () {
        if (_isWide(context)) {
          ref.read(debugLogOpenProvider.notifier).state = true;
        } else {
          unawaited(context.push(Routes.debugLog));
        }
      },
    );
  }
}

class _SendDebugLogRow extends ConsumerWidget {
  const _SendDebugLogRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final empty = ref.watch(debugLogProvider).isEmpty;
    return SettingsDetailRow(
      icon: AppIcons.send,
      title: 'Send debug log',
      detail: empty ? 'Nothing to send yet.' : 'Share it with the admins.',
      trailing: const Icon(AppIcons.chevronRight, size: AppSizes.icon16),
      onTap: empty ? null : () => unawaited(showDebugLogSendSheet(context)),
    );
  }
}

/// The pane heading: plain while the log is closed, a breadcrumb with the
/// log's actions while it is open.
class TroubleshootingHeading extends ConsumerWidget {
  const TroubleshootingHeading({super.key, this.onClose});

  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!(ref.watch(debugLogOpenProvider) && _isWide(context))) {
      return SettingsPaneHeading('Troubleshooting', onClose: onClose);
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final empty = ref.watch(debugLogProvider).isEmpty;
    void back() => ref.read(debugLogOpenProvider.notifier).state = false;
    final copyLabel = ref.watch(debugLogFilterProvider).isActive
        ? 'Copy shown'
        : 'Copy all';

    return SizedBox(
      height: AppSizes.controlLg,
      child: Row(
        spacing: AppSpacing.s8,
        children: [
          AppIconButton(
            icon: AppIcons.back,
            semanticLabel: 'Back to troubleshooting',
            tooltip: 'Back to troubleshooting',
            iconSize: AppSizes.icon16,
            onPressed: back,
          ),
          Expanded(
            child: Row(
              spacing: AppSpacing.s8,
              children: [
                Flexible(
                  child: GestureDetector(
                    onTap: back,
                    child: Text(
                      'Troubleshooting',
                      overflow: TextOverflow.ellipsis,
                      style: AppText.body.copyWith(color: tokens.textSecondary),
                    ),
                  ),
                ),
                Text(
                  '/',
                  style: AppText.heading.copyWith(color: tokens.textSecondary),
                ),
                Flexible(
                  child: Semantics(
                    header: true,
                    child: Text(
                      'Debug log',
                      overflow: TextOverflow.ellipsis,
                      style: AppText.heading.copyWith(
                        color: tokens.textPrimary,
                        fontWeight: AppWeights.semi,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          AppIconButton(
            icon: AppIcons.copy,
            semanticLabel: copyLabel,
            tooltip: copyLabel,
            iconSize: AppSizes.icon16,
            onPressed: empty
                ? null
                : () => unawaited(copyDebugLog(context, ref)),
          ),
          AppIconButton(
            icon: AppIcons.send,
            semanticLabel: 'Send to admins',
            tooltip: 'Send to admins',
            iconSize: AppSizes.icon16,
            onPressed: empty
                ? null
                : () => unawaited(showDebugLogSendSheet(context)),
          ),
          AppIconButton(
            icon: AppIcons.delete,
            semanticLabel: 'Clear',
            tooltip: 'Clear',
            iconSize: AppSizes.icon16,
            onPressed: empty ? null : ref.read(debugLogProvider.notifier).clear,
          ),
          if (onClose != null)
            AppIconButton(
              icon: AppIcons.dismiss,
              semanticLabel: 'Close settings',
              tooltip: 'Close settings',
              onPressed: onClose,
            ),
        ],
      ),
    );
  }
}
