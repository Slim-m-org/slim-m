// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One step of an import: a card of its own, or only its rows inside the fold
/// "Copy again" (`move_server_from.dart`).
library;

import 'package:flutter/material.dart';

import '../../settings/widgets/settings_hairline.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';

const String copyAgain = 'Copy again';
const String discordBotTitle = 'Your Discord bot';
const String slackExportTitle = 'Your Slack export';

class MoveServerSection extends StatelessWidget {
  const MoveServerSection({
    super.key,
    required this.isFolded,
    this.title,
    this.description,
    required this.children,
  });

  final bool isFolded;

  /// Left out in the fold, whose own row names what is inside.
  final String? title;
  final String? description;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => isFolded
      ? SettingsRowGroup(
          children: [
            if (description case final words?) SettingsInfoLine(words),
            ...children,
          ],
        )
      : SettingsSectionCard(
          title: title,
          description: description,
          children: children,
        );
}
