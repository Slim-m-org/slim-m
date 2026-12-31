// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How the last copy ended, and what is not here as it was on Discord.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../format.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../discord_sync/providers/discord_sync.dart';
import '../providers/host_move.dart';
import '../providers/move_server_report.dart';
import '../providers/move_server_words.dart';

/// A server can lose thousands of files; the rest is only counted.
const _maxShown = 50;

class MoveServerOutcome extends ConsumerWidget {
  const MoveServerOutcome(
    this.import, {
    super.key,
    this.newer,
    this.host,
    this.isBotLeftSaid = false,
  });

  /// The card above already says that the host's bot left.
  final bool isBotLeftSaid;

  final api.DiscordImport import;

  /// What the host's page says of the newest one, when it was with the host's bot.
  final api.DiscordHostMove? host;

  /// One that was cancelled or failed since.
  final api.DiscordImport? newer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final report = import.report;
    final groups = groupedReport(report?.differences ?? const []);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: switch (import.guildName) {
            final name? when name.isNotEmpty => name,
            _ => 'The last copy',
          },
          children: [
            _summary(report),
            if (newer case final newer?)
              MoveServerNewerEnded(newer, since: import, host: host)
            else if (_ending case final ending?)
              SettingsInfoLine(ending, warn: true),
            if (import.problem case final problem?
                when import.state == api.DiscordImportState.failed)
              SettingsCardBlock(
                children: [AppErrorState(message: sentenceCase(problem))],
              ),
            if (usedOwnBot(import) && !ref.watch(discordSyncGoesOnProvider))
              const SettingsInfoLine(botAfterwards)
            else if (import.origin == api.ImportOrigin.slack &&
                newer == null &&
                import.state == api.DiscordImportState.done)
              const SettingsInfoLine(exportAfterwards),
            if (!isBotLeftSaid &&
                (newer ?? import).botOfHost &&
                host?.botLeftAt != null)
              SettingsInfoLine('The bot has left ${host!.serverName}.'),
          ],
        ),
        if (groups.isNotEmpty)
          SettingsSectionCard(
            title: 'What is different',
            description: groups.containsKey(ReportGroup.rights)
                ? 'Look at the rights before you invite people.'
                : null,
            children: [
              for (final MapEntry(:key, :value) in groups.entries)
                _Group(key, value, import),
            ],
          ),
      ],
    );
  }

  String? get _ending => import.botOfHost ? host?.ending : null;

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
        if (channels > 0)
          countOf(channels, 'channel or thread', 'channels and threads'),
        if (report != null) ...[
          countOf(report.people, 'person', 'people'),
          'took ${roughTime(report.seconds)}',
        ],
      ].join(', '),
      below: switch (report) {
        final report? when report.smallerPictures > 0 => _Smaller(report),
        _ => null,
      },
    );
  }
}

/// What storing the pictures smaller was good for.
class _Smaller extends StatelessWidget {
  const _Smaller(this.report);

  final api.DiscordImportReport report;

  @override
  Widget build(BuildContext context) => Text(
    '${countOf(report.smallerPictures, 'image', 'images')} compressed, '
    '${formatByteSize(report.smallerSavedBytes)} saved.',
    style: AppText.caption.copyWith(
      color: Theme.of(context).extension<AppTokens>()!.textSecondary,
    ),
  );
}

/// The one line a copy is worth that was cancelled or failed after the one
/// whose report is shown, [since], or before any messages came at all.
class MoveServerNewerEnded extends StatelessWidget {
  const MoveServerNewerEnded(this.import, {super.key, this.since, this.host});

  final api.DiscordImport import;
  final api.DiscordHostMove? host;
  final api.DiscordImport? since;

  @override
  Widget build(BuildContext context) {
    final name = import.guildName;
    final which = since == null
        ? 'The last copy'
        : name == null || import.guildId == since!.guildId
        ? 'A newer copy'
        : 'A newer copy of $name';
    final when = since == null ? 'before any messages came' : 'before its end';
    if (host?.ending case final ending? when import.botOfHost) {
      return SettingsInfoLine(ending, warn: true);
    }
    return switch ((import.state, import.problem)) {
      (api.DiscordImportState.failed, final problem?) => SettingsCardBlock(
        children: [AppErrorState(message: sentenceCase(problem))],
      ),
      (api.DiscordImportState.failed, null) => SettingsInfoLine(
        '$which failed $when.',
        warn: true,
      ),
      _ => SettingsInfoLine('$which was cancelled $when.'),
    };
  }
}

class _Group extends StatelessWidget {
  const _Group(this.group, this.differences, this.import);

  final ReportGroup group;
  final List<api.DiscordImportDifference> differences;
  final api.DiscordImport import;

  @override
  Widget build(BuildContext context) {
    final origin = import.origin;
    final more = differences.length - _maxShown;
    return SettingsDisclosure(
      title: origin.told(group.title),
      summary: formatCount(differences.length),
      children: [
        SettingsInfoLine(origin.told(hintOf(group, import)), warn: group.warn),
        for (final difference in differences.take(_maxShown))
          _Difference(difference, origin),
        if (more > 0) SettingsInfoLine('And ${formatCount(more)} more.'),
      ],
    );
  }
}

class _Difference extends StatelessWidget {
  const _Difference(this.difference, this.origin);

  final api.DiscordImportDifference difference;
  final api.ImportOrigin origin;

  @override
  Widget build(BuildContext context) {
    final line = reportLine(difference);
    return SettingsDetailRow(
      title: origin.told(line.title),
      detail: switch (line.detail) {
        final detail? => origin.told(detail),
        null => null,
      },
      trailing: difference.count > 1 && !saysItsNumber.contains(difference.kind)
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
