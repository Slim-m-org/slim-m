// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Another copy after one that whoever hosts the Space made: the steps to a
/// bot of one's own come only when asked for.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import 'move_server_begin.dart';
import 'move_server_section.dart';

class OwnBotAgain extends StatefulWidget {
  const OwnBotAgain({super.key, this.title = copyAgain, this.isFolded = false});

  final String title;
  final bool isFolded;

  @override
  State<OwnBotAgain> createState() => _OwnBotAgainState();
}

class _OwnBotAgainState extends State<OwnBotAgain> {
  bool _wanted = false;

  @override
  Widget build(BuildContext context) => _wanted
      ? MoveServerBegin(isFolded: widget.isFolded)
      : MoveServerSection(
          isFolded: widget.isFolded,
          title: widget.title,
          children: [
            SettingsDetailRow(
              icon: AppIcons.moveIntoCategory,
              title: 'With a bot of your own',
              detail: 'You make it at Discord, which takes a few steps.',
              trailing: AppButton(
                label: 'Show the steps',
                size: AppButtonSize.sm,
                onPressed: () => setState(() => _wanted = true),
              ),
              stackTrailingWhenNarrow: true,
              stackBelowWidth: 340,
            ),
          ],
        );
}
