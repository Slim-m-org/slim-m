// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bots of a Space, one menu each. See `docs/decisions/0028-bot-accounts.md`.
///
/// A new token is shown once, here, and unrecoverable afterwards.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../providers/secret_reveal.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/space_setting_switch_row.dart';
import 'bot_row.dart';
import 'bot_token_card.dart';

export 'bot_permissions_sheet.dart' show showBotPermissionsSheet;
export 'bot_prefix_sheet.dart' show showBotPrefixSheet;

class BotsPane extends ConsumerWidget {
  const BotsPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final justCreated = ref.watch(botSecretRevealProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (justCreated case final reveal?)
          BotTokenCard(
            reveal,
            waiting: 'Press Done before you create another bot.',
          ),
        _list(ref, canReissue: justCreated == null),
        SettingsSectionCard(
          children: [
            SpaceSettingSwitchRow(
              label: 'Hide bots',
              description:
                  'Not in the member list, still in mentions and voice.',
              whatFailed: 'change the member list',
              loadError: 'Could not load this setting.',
              read: (settings) => settings.hideBotsInMemberList,
              update: (hidden) =>
                  api.SpaceSettingsUpdate(hideBotsInMemberList: hidden),
            ),
          ],
        ),
      ],
    );
  }

  Widget _list(WidgetRef ref, {required bool canReissue}) {
    final bots = ref.watch(botsProvider);
    return AppAsyncView<List<api.Bot>>(
      value: AppAsyncState(data: bots.valueOrNull, error: bots.error),
      fromTop: kSettingsSectionTopGap,
      errorMessage: 'Could not load the bots.',
      onRetry: () => ref.invalidate(botsProvider),
      data: (context, list) => SettingsSectionCard(
        title: 'Bots in this Space',
        description: 'For bot programs you run yourself.',
        children: [
          if (list.isEmpty)
            const SettingsEmptyState(
              icon: AppIcons.botAction,
              title: 'No bots yet.',
            )
          else
            for (final bot in list)
              BotRow(
                key: ValueKey(bot.userId),
                bot: bot,
                // A pending reveal is the only copy of that token.
                canReissue: canReissue,
              ),
        ],
      ),
    );
  }
}
