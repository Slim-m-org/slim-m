// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The server's own numbers, a page inside Server health: what it holds right
/// now, how its routes answer, and its memory over time while Space analytics
/// records it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../routing/space_panes.dart';
import '../../../../widgets/load_error_block.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_sub_pages.dart';
import 'analytics_charts.dart';
import 'server_metrics_screen.dart';

const _memoryTitle = 'Memory over time';

class TechnicalDetailsPane extends StatelessWidget {
  const TechnicalDetailsPane({super.key});

  @override
  Widget build(BuildContext context) => ListView(
    padding: EdgeInsets.only(bottom: SettingsSubPages.bottomInsetOf(context)),
    children: const [ServerMetricsPane(), _MemoryOverTime()],
  );
}

class _MemoryOverTime extends ConsumerWidget {
  const _MemoryOverTime();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final analytics = ref.watch(spaceAnalyticsProvider);
    final loaded = analytics.valueOrNull;
    if (loaded == null) {
      if (!analytics.hasError) return const SizedBox.shrink();
      return SettingsSectionCard(
        title: _memoryTitle,
        children: [
          LoadErrorBlock(
            message: 'Could not load the memory readings.',
            onRetry: () => ref.invalidate(spaceAnalyticsProvider),
          ),
        ],
      );
    }
    if (loaded.stats case final stats?) {
      return MemoryCard(title: _memoryTitle, stats: stats);
    }
    return SettingsSectionCard(
      children: [
        SettingsLinkRow(
          title: _memoryTitle,
          detail: 'Recorded while Space analytics is on.',
          onTap: () => openSpacePane(context, SpacePane.analytics),
        ),
      ],
    );
  }
}
