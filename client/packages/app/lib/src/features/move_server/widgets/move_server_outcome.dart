// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the last copy ended, and what is not here as it was on Discord.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../format.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server_report.dart';
import '../providers/move_server_words.dart';

/// A server can lose thousands of files; the rest is only counted.
const _maxShown = 50;

class MoveServerOutcome extends StatelessWidget {
  const MoveServerOutcome(this.import, {super.key, this.newer});

  final api.DiscordImport import;

  /// One that ended since and brought nothing.
  final api.DiscordImport? newer;

  @override
  Widget build(BuildContext context) {
    final report = import.report;
    final groups = groupedReport(report?.differences ?? const []);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: import.guildName ?? 'The last copy',
          children: [
            _summary(report),
            if (newer case final newer?) MoveServerNothingCame(newer),
            if (import.problem case final problem?
                when import.state == api.DiscordImportState.failed)
              SettingsCardBlock(
                children: [AppErrorState(message: sentenceCase(problem))],
              ),
            const SettingsInfoLine(botAfterwards),
          ],
        ),
        if (groups.isNotEmpty)
          SettingsSectionCard(
            title: 'What is different',
            children: [
              for (final MapEntry(:key, :value) in groups.entries)
                _Group(key, value),
            ],
          ),
      ],
    );
  }

  Widget _summary(api.DiscordImportReport? report) {
    final (icon, title) = switch (import.state) {
      api.DiscordImportState.done => (AppIcons.allPassed, 'Copied'),
      api.DiscordImportState.cancelled => (
        AppIcons.notAllowed,
        'Stopped before the end',
      ),
      _ => (AppIcons.warning, 'The copy failed'),
    };
    final progress = import.progress;
    final channels = report?.channels ?? progress.channelsDone;
    final messages = report?.messages ?? progress.messages;
    return SettingsDetailRow(
      icon: icon,
      title: title,
      detail: [
        countOf(messages, 'message', 'messages'),
        countOf(channels, 'channel or thread', 'channels and threads'),
        if (report != null) ...[
          countOf(report.people, 'person', 'people'),
          'took ${roughTime(report.seconds)}',
        ],
      ].join(', '),
    );
  }
}

/// The one line a copy is worth that ended before any messages came.
class MoveServerNothingCame extends StatelessWidget {
  const MoveServerNothingCame(this.import, {super.key});

  final api.DiscordImport import;

  @override
  Widget build(BuildContext context) =>
      switch ((import.state, import.problem)) {
        (api.DiscordImportState.failed, final problem?) => SettingsCardBlock(
          children: [AppErrorState(message: sentenceCase(problem))],
        ),
        (api.DiscordImportState.failed, null) => const SettingsInfoLine(
          'The newest copy failed before any messages came.',
          warn: true,
        ),
        _ => const SettingsInfoLine(
          'The newest copy was cancelled before any messages came.',
        ),
      };
}

class _Group extends StatelessWidget {
  const _Group(this.group, this.differences);

  final ReportGroup group;
  final List<api.DiscordImportDifference> differences;

  @override
  Widget build(BuildContext context) {
    final more = differences.length - _maxShown;
    return SettingsDisclosure(
      title: group.title,
      summary: formatCount(differences.length),
      children: [
        SettingsInfoLine(group.hint, warn: group.warn),
        for (final difference in differences.take(_maxShown))
          _Difference(difference),
        if (more > 0) SettingsInfoLine('And ${formatCount(more)} more.'),
      ],
    );
  }
}

class _Difference extends StatelessWidget {
  const _Difference(this.difference);

  final api.DiscordImportDifference difference;

  @override
  Widget build(BuildContext context) {
    final line = reportLine(difference);
    return SettingsDetailRow(
      title: line.title,
      detail: line.detail,
      trailing: difference.count > 1
          ? Text(
              formatCount(difference.count),
              style: AppText.caption.copyWith(
                fontFamily: AppFonts.mono,
                color: Theme.of(context).extension<AppTokens>()!.textSecondary,
              ),
            )
          : null,
    );
  }
}
