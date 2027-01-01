// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The chart cards of the analytics numbers: messages by day and active hours
/// on Analytics, this server's own memory on Technical details.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../widgets/analytics_bar_chart.dart';
import '../../../../format.dart' show formatByteSize;
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_section_header.dart';

/// Every sixth hour: the landmarks a reader navigates a day by, rather than
/// twenty-four labels no width could carry.
Map<int, String> _hourTicks(int count) => {
  for (var hour = 0; hour < count; hour += 6)
    hour: hour.toString().padLeft(2, '0'),
};

/// First, middle and last day. Bounding the series is what lets a reader
/// place any bar; the middle is a convenience the axis drops first when the
/// width cannot hold it.
Map<int, String> _dateTicks(List<api.AnalyticsDayCount> days) {
  if (days.isEmpty) return const {};
  if (days.length < 3) return {0: _shortDate(days.first.date)};
  return {
    0: _shortDate(days.first.date),
    days.length ~/ 2: _shortDate(days[days.length ~/ 2].date),
    days.length - 1: _shortDate(days.last.date),
  };
}

/// `2026-07-24` as `07-24`. The year is the same on every bar of a thirty-day
/// window, so printing it thirty times would only cost width.
String _shortDate(String isoDate) =>
    isoDate.length >= 10 ? isoDate.substring(5) : isoDate;

class MessagesByDayCard extends StatelessWidget {
  const MessagesByDayCard({super.key, required this.stats});

  final api.AnalyticsStats stats;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final days = stats.messagesByDay;
    final total = days.fold<int>(0, (sum, d) => sum + d.count);
    final busiest = days.isEmpty
        ? null
        : days.reduce((a, b) => b.count > a.count ? b : a);
    final summaryLabel = days.map((d) => '${d.date}: ${d.count}').join(', ');

    return SettingsSectionCard(
      title: 'Messages, last 30 days',
      children: [
        SettingsCardBlock(
          gap: AppSpacing.s8,
          children: [
            AnalyticsBarChart(
              values: days.map((d) => d.count.toDouble()).toList(),
              semanticsLabel: 'Messages per day: $summaryLabel',
              ticks: _dateTicks(days),
              maxLabel: busiest == null || busiest.count == 0
                  ? null
                  : '${busiest.count}',
            ),
            Text(
              busiest == null || busiest.count == 0
                  ? 'Total: $total'
                  : 'Total: $total · busiest day: ${busiest.date} '
                        '(${busiest.count})',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
        ),
      ],
    );
  }
}

class ActiveHoursCard extends StatelessWidget {
  const ActiveHoursCard({super.key, required this.stats});

  final api.AnalyticsStats stats;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final hours = stats.activeHours;
    final total = hours.fold<int>(0, (sum, c) => sum + c);
    var peakHour = 0;
    for (var i = 1; i < hours.length; i++) {
      if (hours[i] > hours[peakHour]) peakHour = i;
    }
    final summaryLabel = [
      for (var i = 0; i < hours.length; i++)
        '${i.toString().padLeft(2, '0')}:00 UTC: ${hours[i]}',
    ].join(', ');

    return SettingsSectionCard(
      title: 'Active hours, last 30 days (UTC)',
      children: [
        SettingsCardBlock(
          gap: AppSpacing.s8,
          children: [
            AnalyticsBarChart(
              values: hours.map((c) => c.toDouble()).toList(),
              semanticsLabel: 'Messages per UTC hour of day: $summaryLabel',
              ticks: _hourTicks(hours.length),
              maxLabel: total == 0 ? null : '${hours[peakHour]}',
            ),
            Text(
              total == 0
                  ? 'No messages in this window.'
                  : 'Busiest hour: ${peakHour.toString().padLeft(2, '0')}:00 '
                        'UTC (${hours[peakHour]} messages)',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
        ),
      ],
    );
  }
}

class MemoryCard extends StatelessWidget {
  const MemoryCard({
    super.key,
    required this.stats,
    this.title = 'Server memory use',
  });

  final api.AnalyticsStats stats;
  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final samples = stats.memorySamples;
    if (samples.isEmpty) {
      return SettingsSectionCard(
        title: title,
        children: const [
          SettingsEmptyState(
            icon: AppIcons.analytics,
            title: 'Not enough data yet; check back shortly.',
          ),
        ],
      );
    }
    final latest = samples.last.rssBytes;
    final peak = samples.map((s) => s.rssBytes).reduce((a, b) => a > b ? a : b);
    final summaryLabel = samples
        .map((s) => formatByteSize(s.rssBytes))
        .join(', ');

    return SettingsSectionCard(
      title: title,
      children: [
        SettingsCardBlock(
          gap: AppSpacing.s8,
          children: [
            AnalyticsBarChart(
              values: samples.map((s) => s.rssBytes.toDouble()).toList(),
              semanticsLabel:
                  'Server memory readings, oldest first: $summaryLabel',
              ticks: samples.length < 2
                  ? const {}
                  : {0: 'oldest', samples.length - 1: 'newest'},
              maxLabel: formatByteSize(peak),
            ),
            Text(
              'Latest: ${formatByteSize(latest)} · peak: ${formatByteSize(peak)}',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
        ),
      ],
    );
  }
}
