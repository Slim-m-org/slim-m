// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The very first question: where the people are now.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show ImportOrigin;
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/slack_upload.dart';
import 'move_server_begin.dart';
import 'slack_begin.dart';

/// Asks once, then shows the steps for the answer. [last] is where the copy
/// that is here came from, which needs no asking.
class MoveServerFrom extends ConsumerStatefulWidget {
  const MoveServerFrom({
    super.key,
    this.last,
    this.lastBot,
    this.withContents = false,
  });

  final ImportOrigin? last;
  final String? lastBot;

  /// Whether to say first what comes over, before anything ever did.
  final bool withContents;

  @override
  ConsumerState<MoveServerFrom> createState() => _MoveServerFromState();
}

class _MoveServerFromState extends ConsumerState<MoveServerFrom> {
  late ImportOrigin? _from = widget.last;

  @override
  Widget build(BuildContext context) {
    final offersSlack = ref.watch(slackOfferedProvider);
    final from = offersSlack ? _from : ImportOrigin.discord;
    if (from == null) return _question();
    final isAgain = widget.last == from;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...switch (from) {
          ImportOrigin.discord => [
            MoveServerBegin(lastBot: isAgain ? widget.lastBot : null),
            if (widget.withContents) const MoveServerContents(),
          ],
          ImportOrigin.slack => [
            SlackBegin(isAgain: isAgain && !widget.withContents),
            if (widget.withContents) const SlackContents(),
          ],
        },
        if (ref.watch(slackNeedsUpdateProvider))
          const SettingsSectionCard(
            children: [
              SettingsInfoLine('Update your server to move from Slack.'),
            ],
          ),
        if (offersSlack)
          SettingsSectionCard(
            children: [
              SettingsActionRow(
                message: 'Not coming from ${from.label}?',
                action: AppButton(
                  label: 'Choose another place',
                  size: AppButtonSize.sm,
                  onPressed: () => setState(() => _from = null),
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _question() => SettingsSectionCard(
    title: 'Where are you moving from?',
    description: 'Nothing changes there, and the copy can be removed again.',
    children: [
      _choice(
        ImportOrigin.discord,
        title: 'Discord',
        detail: 'A bot of your own reads it.',
      ),
      _choice(
        ImportOrigin.slack,
        title: 'Slack',
        detail: 'From the export file that Slack gives you.',
      ),
    ],
  );

  Widget _choice(
    ImportOrigin origin, {
    required String title,
    required String detail,
  }) => SettingsDetailRow(
    leading: SettingsBrandTile(switch (origin) {
      ImportOrigin.discord => BrandService.discord,
      ImportOrigin.slack => BrandService.slack,
    }),
    title: title,
    detail: detail,
    trailing: AppButton(
      label: 'Choose',
      semanticLabel: 'Import from ${origin.label}',
      size: AppButtonSize.sm,
      onPressed: () => setState(() => _from = origin),
    ),
  );
}
