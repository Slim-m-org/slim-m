// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The route latency table on [ServerMetricsPane]. Split out of
/// `server_metrics_screen.dart` to keep that file to the system and
/// request-volume cards.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../widgets/settings_detail_row.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_section_header.dart';

/// Every observed route, slowest p95 first - the order that puts a
/// bottleneck at the top rather than making an admin scan for it.
class SlowestRoutesCard extends StatelessWidget {
  const SlowestRoutesCard({super.key, required this.routes});

  final List<api.RouteMetric> routes;

  @override
  Widget build(BuildContext context) {
    if (routes.isEmpty) {
      return const SettingsSectionCard(
        title: 'Slowest routes',
        children: [
          SettingsEmptyState(
            icon: AppIcons.requestLatency,
            title: 'No requests recorded since this server process started.',
          ),
        ],
      );
    }
    final sorted = [...routes]..sort(_byP95Descending);
    return LayoutBuilder(
      builder: (context, box) {
        final size = AppText.caption.fontSize!;
        final factor = MediaQuery.textScalerOf(context).scale(size) / size;
        final columns = box.maxWidth >= _columnsFrom * factor;
        return SettingsSectionCard(
          title: 'Slowest routes',
          description: 'Slowest first, by p95 latency.',
          children: [
            if (columns) const _HeaderRow(),
            for (final route in sorted)
              columns ? _RouteRow(route: route) : _StackedRoute(route: route),
          ],
        );
      },
    );
  }
}

/// The narrowest card, at text scale 1, that keeps three numbers beside a readable path.
const double _columnsFrom = 520;

/// Unobserved routes sort last rather than first: a route with no p95 has
/// not been called, not answered instantly.
int _byP95Descending(api.RouteMetric a, api.RouteMetric b) {
  final aP95 = a.p95Seconds;
  final bP95 = b.p95Seconds;
  if (aP95 == null && bP95 == null) return 0;
  if (aP95 == null) return 1;
  if (bP95 == null) return -1;
  return bP95.compareTo(aP95);
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.caption.copyWith(color: tokens.textSecondary);
    return Container(
      color: Color.lerp(tokens.surfaceBase, tokens.surfaceRaised, 0.5),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s16,
        vertical: AppSpacing.s8,
      ),
      child: Row(
        spacing: AppSpacing.s8,
        children: [
          Expanded(flex: 3, child: Text('Route', style: style)),
          Expanded(child: Text('Requests', style: style)),
          Expanded(child: Text('Avg', style: style)),
          Expanded(child: Text('p95', style: style)),
        ],
      ),
    );
  }
}

class _RouteRow extends StatelessWidget {
  const _RouteRow({required this.route});

  final api.RouteMetric route;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final numbers = AppText.caption.copyWith(
      color: tokens.textSecondary,
      fontFamily: AppFonts.mono,
    );
    return Container(
      constraints: const BoxConstraints(minHeight: 44),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s16,
        vertical: AppSpacing.s8,
      ),
      child: Row(
        spacing: AppSpacing.s8,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              '${route.method} ${route.route}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.ui.copyWith(color: tokens.textPrimary),
            ),
          ),
          Expanded(child: Text('${route.count}', style: numbers)),
          Expanded(
            child: Text(formatLatency(route.avgSeconds), style: numbers),
          ),
          Expanded(
            child: Text(
              route.p95Seconds == null ? '-' : formatLatency(route.p95Seconds!),
              style: numbers,
            ),
          ),
        ],
      ),
    );
  }
}

/// On a narrow card: the path at full width, its numbers named under it.
class _StackedRoute extends StatelessWidget {
  const _StackedRoute({required this.route});

  final api.RouteMetric route;

  @override
  Widget build(BuildContext context) {
    final p95 = route.p95Seconds;
    return SettingsDetailRow(
      title: '${route.method} ${route.route}',
      detail: [
        route.count == 1 ? '1 request' : '${route.count} requests',
        'avg ${formatLatency(route.avgSeconds)}',
        'p95 ${p95 == null ? '-' : formatLatency(p95)}',
      ].join(', '),
    );
  }
}

/// "3 ms", "42 ms", "1.2 s" - the two units a request latency ever falls
/// into on this server, given the 30-second request timeout as a ceiling.
String formatLatency(double seconds) {
  final ms = seconds * 1000;
  if (ms < 1000) return '${ms.round()} ms';
  return '${(ms / 1000).toStringAsFixed(1)} s';
}
