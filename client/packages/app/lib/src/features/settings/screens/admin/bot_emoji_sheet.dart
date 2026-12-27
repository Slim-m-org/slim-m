// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The emoji a bot brought along, which nobody else can use and only this list can remove.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../emoji/providers/space_emoji_provider.dart';
import '../../../emoji/widgets/custom_emoji_image.dart';
import '../../widgets/settings_entity_row.dart';

Future<void> showBotEmojiSheet(BuildContext context, api.Bot bot) =>
    showAppSheet<void>(
      context,
      scrolls: true,
      builder: (context) => _BotEmojiSheet(bot: bot),
    );

class _BotEmojiSheet extends ConsumerWidget {
  const _BotEmojiSheet({required this.bot});

  final api.Bot bot;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final emoji = ref.watch(botEmojiProvider(bot.userId));
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s8,
        0,
        AppSpacing.s8,
        AppSpacing.s16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The rows below bring this inset themselves.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        "${bot.displayName}'s emoji",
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
                const SizedBox(height: AppSpacing.s4),
                Text(
                  emoji.isEmpty
                      ? 'None left.'
                      : 'People do not find these in their emoji picker.',
                  style: AppText.caption.copyWith(color: tokens.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.s8),
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: emoji.length,
              itemBuilder: (context, index) => _BotEmojiRow(
                key: ValueKey(emoji[index].id),
                emoji: emoji[index],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BotEmojiRow extends ConsumerStatefulWidget {
  const _BotEmojiRow({super.key, required this.emoji});

  final api.CustomEmoji emoji;

  @override
  ConsumerState<_BotEmojiRow> createState() => _BotEmojiRowState();
}

class _BotEmojiRowState extends ConsumerState<_BotEmojiRow>
    with GuardedActionState<_BotEmojiRow> {
  bool _busy = false;

  /// What the bot calls it; the emoji's own name is made up by the server.
  String get _name => widget.emoji.bot?.name ?? widget.emoji.name;

  Future<void> _delete() async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Remove $_name?',
      message:
          'Messages that already use it keep their text, but it stops '
          'rendering as an image. This cannot be undone.',
      confirmLabel: 'Remove',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await guard(
      whatFailed: 'remove the emoji ${api.notForLog(_name)}',
      action: () =>
          container.read(apiProvider).deleteCustomEmoji(widget.emoji.id),
    );
    if (ok) container.invalidate(customEmojiProvider);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => SettingsEntityRow(
    dense: true,
    leading: CustomEmojiImage(emojiId: widget.emoji.id, size: AppSizes.icon24),
    headline: _name,
    headlineStyle: AppText.code,
    actions: [
      AppIconButton(
        icon: AppIcons.delete,
        semanticLabel: 'Remove $_name',
        variant: AppIconButtonVariant.danger,
        onPressed: _busy ? null : _delete,
      ),
    ],
    error: actionError,
    onErrorDismiss: clearActionError,
  );
}
