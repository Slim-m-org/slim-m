// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot's picture and banner, set by somebody who manages it, with a preview
/// of its card.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../members/providers/user_profiles.dart';
import '../../../members/widgets/avatar_settings_row.dart';
import '../../../members/widgets/banner_settings_row.dart';
import '../../../members/widgets/profile_card_preview.dart';
import '../../widgets/settings_section_header.dart';

Future<void> showBotLookSheet(BuildContext context, api.Bot bot) {
  return showAppSheet<void>(
    context,
    scrolls: true,
    builder: (context) => _BotLookSheet(bot: bot),
  );
}

class _BotLookSheet extends ConsumerWidget {
  const _BotLookSheet({required this.bot});

  final api.Bot bot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final profile = ref.watch(userProfileProvider(bot.userId)).valueOrNull;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  "${bot.displayName}'s picture and banner",
                  style: AppText.heading.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
              ),
              AppIconButton(
                icon: AppIcons.dismiss,
                semanticLabel: 'Close',
                tooltip: 'Close',
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: AppSpacing.s4),
                  Text(
                    'The bot can also upload its own. The last upload wins.',
                    style: AppText.caption.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                  AvatarSettingsRow(
                    botId: bot.userId,
                    around: (picture) => SettingsSectionCard(
                      topGap: AppSpacing.s12,
                      children: [
                        picture,
                        BannerSettingsRow(botId: bot.userId),
                      ],
                    ),
                  ),
                  if (profile != null)
                    ProfileCardPreview(profile: profile, title: 'Its card'),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
