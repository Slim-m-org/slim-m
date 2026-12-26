// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What an export holds and what it lacks, before anything of it is copied.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' show SlackExportPreview;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server_words.dart';

/// The free plan's export goes back one year; a little more is still no older.
const _freePlanReaches = Duration(days: 370);

class SlackPreview extends StatelessWidget {
  const SlackPreview(this.preview, {super.key});

  final SlackExportPreview preview;

  @override
  Widget build(BuildContext context) {
    final p = preview;
    final oldest = p.oldestMs;
    final newest = p.newestMs;
    final isShort =
        oldest != null &&
        DateTime.now().millisecondsSinceEpoch - oldest <
            _freePlanReaches.inMilliseconds;
    return SettingsSectionCard(
      title: 'What the export holds',
      children: [
        SettingsDetailRow(
          icon: AppIcons.hash,
          title: countOf(p.channels, 'channel', 'channels'),
          detail: [
            if (p.archived > 0) '${formatCount(p.archived)} archived at Slack',
            if (p.privateChannels > 0)
              '${formatCount(p.privateChannels)} private, for members and admins',
          ].join(', '),
        ),
        SettingsDetailRow(
          icon: AppIcons.members,
          title: countOf(p.people, 'person', 'people'),
        ),
        SettingsDetailRow(
          icon: AppIcons.chat,
          title: countOf(p.messages, 'message', 'messages'),
          detail: [
            if (oldest != null && newest != null)
              '${formatDay(oldest)} to ${formatDay(newest)}',
            if (p.threads > 0) countOf(p.threads, 'thread', 'threads'),
          ].join(', '),
        ),
        SettingsDetailRow(
          icon: AppIcons.attachFile,
          title: countOf(p.files, 'file', 'files'),
          detail: p.files == 0 ? null : 'Fetched from Slack during the copy.',
        ),
        if (p.filesGone > 0)
          SettingsInfoLine(
            'Slack does not hand out ${countOf(p.filesGone, 'more file', 'more files')}. '
            'Each is named in its message.',
            warn: true,
          ),
        if (p.direct > 0)
          SettingsInfoLine(
            '${countOf(p.direct, 'direct conversation is', 'direct conversations are')} '
            'in this export and will not be copied.',
          ),
        if (p.privateChannels == 0)
          const SettingsInfoLine(
            'No private channels. Slack exports them only on Business+ or '
            'Enterprise, after it approved a full export.',
          ),
        if (isShort)
          const SettingsInfoLine(
            'Nothing is older than a year. On the free plan Slack exports no '
            'more than that.',
          ),
      ],
    );
  }
}
