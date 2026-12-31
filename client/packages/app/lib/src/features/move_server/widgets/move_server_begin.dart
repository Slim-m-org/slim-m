// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first step: what a copy brings and leaves, and how to make the bot that
/// reads the server.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_section_header.dart';
import 'move_server_section.dart';
import 'move_server_token.dart';

/// What comes over and what cannot.
class MoveServerContents extends StatelessWidget {
  const MoveServerContents({super.key});

  @override
  Widget build(BuildContext context) => const SettingsSectionCard(
    title: 'What is copied',
    description: 'Discord stays as it is, and the copy can be removed again.',
    children: [
      SettingsDetailRow(
        icon: AppIcons.hash,
        title: 'Channels and messages',
        detail: 'With files, threads, polls, pins and reaction counts.',
      ),
      SettingsDetailRow(
        icon: AppIcons.shield,
        title: 'Roles and rights',
        detail:
            'Private channels stay private. Moderators get their rights from you.',
      ),
      SettingsDetailRow(
        icon: AppIcons.members,
        title: 'People',
        detail: 'Names and pictures, marked until each person joins.',
      ),
      SettingsDetailRow(
        icon: AppIcons.smile,
        title: 'Emoji, stickers and sounds',
        detail: 'Stickers become emoji. The name and picture are copied.',
      ),
      SettingsDisclosure(
        title: 'What cannot be copied',
        summary: '5 things',
        children: [
          SettingsDetailRow(
            title: 'Sign-ins',
            detail:
                'Everybody makes an account here and claims their messages.',
          ),
          SettingsDetailRow(
            title: 'Private messages',
            detail: 'No bot can read them.',
          ),
          SettingsDetailRow(
            title: 'Channels your bot cannot see',
            detail: 'The report names each one.',
          ),
          SettingsDetailRow(
            title: 'Who reacted and who voted',
            detail: 'Only the numbers are copied.',
          ),
          SettingsDetailRow(
            title: 'Deleted messages and earlier versions',
            detail: 'Discord does not hand them out.',
          ),
        ],
      ),
    ],
  );
}

/// The steps to a bot of one's own, and its token. [lastBot] read the server
/// for an earlier copy and does it again.
class MoveServerBegin extends StatelessWidget {
  const MoveServerBegin({super.key, this.lastBot, this.isFolded = false});

  final String? lastBot;
  final bool isFolded;

  @override
  Widget build(BuildContext context) => MoveServerSection(
    isFolded: isFolded,
    title: lastBot == null ? discordBotTitle : copyAgain,
    description: lastBot == null
        ? 'It only reads, and you choose the channels before anything is copied.'
        : 'Brings what is new and fills what is missing.',
    children: [
      ...switch (lastBot) {
        null => _firstSteps,
        final bot => [
          MoveServerStep(
            1,
            title: 'Open $bot at Discord',
            detail: 'The same bot copies again. You need no new one.',
            action: const OpenDiscordBotsButton(),
          ),
          const MoveServerStep(
            2,
            title: 'Copy a new token',
            detail: 'Choose Bot in the menu, then Reset Token, then Copy.',
          ),
        ],
      },
      MoveServerTokenForm(
        submitLabel: 'Check the bot',
        onSubmit: (actions, token) => actions.begin(token),
      ),
    ],
  );

  static const _firstSteps = [
    MoveServerStep(
      1,
      title: 'Create a bot',
      detail: 'Press New Application and give it a name.',
      action: OpenDiscordBotsButton(),
    ),
    MoveServerStep(
      2,
      title: 'Turn on two switches',
      detail:
          'Choose Bot in the menu: Server Members Intent and Message Content '
          'Intent. Then press Save Changes.',
    ),
    MoveServerStep(
      3,
      title: 'Copy its token',
      detail:
          'On the same page, press Reset Token, then Copy. It opens this bot '
          'only, not your Discord account.',
    ),
  ];
}
