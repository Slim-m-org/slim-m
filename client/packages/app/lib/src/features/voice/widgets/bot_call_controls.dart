// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Controls a bot puts in a call, shown in the call's dock only while that bot
/// is on the call. See docs/decisions/0045-bot-contributed-ui.md.
///
/// A bot is its name as a small label, beside its icon chips on a wide window
/// and above them below the compact width (docs/design/desktop-vs-mobile.md,
/// law 1), then an icon chip per control, the same chip the call's own
/// controls use, labelled by tooltip and semantics. The chips grow to the
/// touch floor by themselves and wrap rather than scroll. A control that
/// offers options opens them as a menu, a sheet on a compact window, the same
/// way every other menu here does (rule 1).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/bot_ui_uses.dart';
import '../providers/bot_call_groups.dart';
import '../providers/watch_room.dart';
import 'bot_call_control_chip.dart';
import 'watch_player_body.dart';

export '../providers/bot_call_groups.dart'
    show BotCallGroup, botCallGroups, botCallGroupsFor;

/// [channelId]'s bot controls for every dock a call shows in, or null when no
/// bot on the call offers any.
Widget? botCallControlsFor(WidgetRef ref, String channelId) {
  final groups = botCallGroupsFor(ref, channelId);
  if (groups.isEmpty) return null;
  return BotCallControls(channelId: channelId, groups: groups);
}

/// Widest the strip grows, so a wide window keeps it a control and not a bar.
const double _maxWidth = 480;

/// Widest a bot's name grows beside its chips before it ellipsizes.
const double _compactNameMaxWidth = 168;

class BotCallControls extends ConsumerWidget {
  const BotCallControls({
    super.key,
    required this.channelId,
    required this.groups,
  });

  final String channelId;
  final List<BotCallGroup> groups;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (groups.isEmpty) return const SizedBox.shrink();
    final uses = ref.watch(botUiUsesProvider);
    final controller = ref.read(botUiUsesProvider.notifier);
    final room = ref.watch(watchRoomProvider(channelId)).valueOrNull;
    final now = ref.watch(watchClockProvider)();
    final views = [for (final g in groups) watchPlayerViewFor(room, now, g)];
    final wide = MediaQuery.sizeOf(context).width >= kCompactWidth;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: wide && views.any((v) => v != null)
            ? playerMaxWidth
            : _maxWidth,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < groups.length; i++)
            _Group(
              key: ValueKey(groups[i].bot.botUserId),
              channelId: channelId,
              group: groups[i],
              view: views[i],
              uses: {
                for (final id in [
                  for (final control in groups[i].controls) control.id,
                  ?views[i]?.seekControlId,
                ])
                  id:
                      uses[controlUseKey(
                        channelId,
                        groups[i].bot.botUserId,
                        id,
                      )],
              },
              onUse: (control, optionId) => unawaited(
                controller.useCallControl(
                  channelId: channelId,
                  botId: groups[i].bot.botUserId,
                  entryId: control.id,
                  optionId: optionId,
                ),
              ),
              onDismiss: (id) => controller.dismiss(
                controlUseKey(channelId, groups[i].bot.botUserId, id),
              ),
            ),
        ],
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({
    super.key,
    required this.channelId,
    required this.group,
    required this.view,
    required this.uses,
    required this.onUse,
    required this.onDismiss,
  });

  final String channelId;
  final BotCallGroup group;

  /// Set while the bot runs a seekable film, and the group is drawn as a player.
  final WatchPlayerView? view;
  final Map<String, BotUiUse?> uses;
  final BotControlUse onUse;
  final ValueChanged<String> onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final failed = uses.entries
        .where((e) => e.value?.failure != null)
        .firstOrNull;
    final view = this.view;
    final name = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            group.bot.botDisplayName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ),
        const SizedBox(width: AppSpacing.s8),
        const AppBadge(variant: AppBadgeVariant.tag, label: 'Bot'),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (view != null)
            WatchPlayerBody(
              channelId: channelId,
              group: group,
              view: view,
              name: name,
              uses: uses,
              onUse: onUse,
            )
          else
            _CompactRow(
              name: name,
              controls: group.controls,
              uses: uses,
              offline: group.bot.offline,
              onUse: onUse,
            ),
          if (failed != null)
            Padding(
              padding: const EdgeInsets.only(top: AppSpacing.s8),
              child: AppErrorState(
                message: failed.value!.failure!,
                onRetry: () {
                  onDismiss(failed.key);
                  unawaited(failed.value!.retry());
                },
                onDismiss: () => onDismiss(failed.key),
              ),
            ),
        ],
      ),
    );
  }
}

class _CompactRow extends StatelessWidget {
  const _CompactRow({
    required this.name,
    required this.controls,
    required this.uses,
    required this.offline,
    required this.onUse,
  });

  final Widget name;
  final List<api.BotUiEntry> controls;
  final Map<String, BotUiUse?> uses;
  final bool offline;
  final BotControlUse onUse;

  @override
  Widget build(BuildContext context) {
    final stacked = MediaQuery.sizeOf(context).width < kCompactWidth;
    final chips = Wrap(
      alignment: stacked ? WrapAlignment.start : WrapAlignment.end,
      runAlignment: WrapAlignment.end,
      children: [
        for (final control in controls)
          BotCallControlChip(
            key: ValueKey(control.id),
            control: control,
            pending: uses[control.id]?.pending ?? false,
            offline: offline,
            onUse: onUse,
          ),
      ],
    );
    if (stacked) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          name,
          const SizedBox(height: AppSpacing.s4),
          chips,
        ],
      );
    }
    return Row(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _compactNameMaxWidth),
          child: name,
        ),
        const SizedBox(width: AppSpacing.s8),
        Expanded(child: chips),
      ],
    );
  }
}
