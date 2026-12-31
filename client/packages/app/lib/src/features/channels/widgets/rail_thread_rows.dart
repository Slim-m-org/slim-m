// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The threads listed under a channel's row while they hold something new or are open.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/count_pill.dart';
import '../../../widgets/menu_host.dart';
import '../../../widgets/menu_outcome.dart';
import '../../members/providers/blocks_controller.dart';
import '../../messages/providers/repost_blocks.dart';
import '../../messages/providers/unread_indicator_rules.dart';
import '../../messages/widgets/mark_read_action.dart';
import '../../messages/widgets/message_preview_text.dart';
import '../../messages/widgets/reply_target_summary.dart' show noTextPreview;
import '../../messages/widgets/thread_repost_check.dart';
import '../../messages/widgets/threads_sheet.dart';
import '../providers/channel_notification_overrides_controller.dart';
import '../providers/unread_threads.dart';
import 'open_thread.dart';
import 'channel_notifications_menu.dart';

/// The most threads listed under one channel before the rest are counted.
const railThreadsPerChannel = 3;

/// One thread's row and what it draws.
typedef RailThread = ({api.UnreadThread thread, UnreadIndicator indicator});

/// The rows to draw of [threads], which is all of them up to the cap, with the
/// open one always among them.
List<RailThread> shownRailThreads(List<RailThread> threads, String? openId) {
  if (threads.length <= railThreadsPerChannel) return threads;
  final shown = threads.take(railThreadsPerChannel).toList();
  final open = threads.where((t) => t.thread.id == openId).firstOrNull;
  if (open != null && !shown.contains(open)) shown.last = open;
  return shown;
}

class RailThreadRows extends ConsumerWidget {
  const RailThreadRows({
    super.key,
    required this.channel,
    required this.threads,
    required this.openId,
  });

  final Channel channel;
  final List<RailThread> threads;
  final String? openId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final shown = shownRailThreads(threads, openId);
    final rest = [
      for (final t in threads)
        if (!shown.contains(t)) t,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final row in shown)
          _ThreadRailRow(
            key: ValueKey(row.thread.id),
            channel: channel,
            row: row,
            open: row.thread.id == openId,
          ),
        if (rest.isNotEmpty)
          AppListRow(
            label: rest.length == 1
                ? '1 more thread'
                : '${rest.length} more threads',
            semanticLabel: rest.length == 1
                ? '1 more thread in ${channel.name}'
                : '${rest.length} more threads in ${channel.name}',
            unread: rest.any((t) => t.indicator.unread),
            mentioned: rest.any((t) => t.indicator.mentioned),
            leading: SizedBox.square(
              dimension: AppSizes.icon16,
              child: Icon(
                AppIcons.moreHorizontal,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
            ),
            onTap: () => unawaited(showThreadsSheet(context, channel.id)),
          ),
      ],
    );
  }
}

class _ThreadRailRow extends ConsumerStatefulWidget {
  const _ThreadRailRow({
    super.key,
    required this.channel,
    required this.row,
    required this.open,
  });

  final Channel channel;
  final RailThread row;
  final bool open;

  @override
  ConsumerState<_ThreadRailRow> createState() => _ThreadRailRowState();
}

class _ThreadRailRowState extends ConsumerState<_ThreadRailRow> {
  final _menuKey = GlobalKey<ContextMenuRegionState>();

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final (:thread, :indicator) = widget.row;
    checkThreadForRepost(ref, (
      channelId: widget.channel.id,
      messageId: thread.parentMessageId,
    ), thread.parentAuthorId);
    final line = watchPreviewLine(
      ref,
      messageId: thread.parentMessageId,
      content: thread.parentContent,
      mentions: thread.copiedMentions,
    );
    final hidden =
        ref.watch(
          blocksProvider.select((s) => s.contains(thread.parentAuthorId)),
        ) ||
        ref.watch(
          blockedRepostIdsProvider.select(
            (s) => s.contains(thread.parentMessageId),
          ),
        );
    final title = hidden || line == noTextPreview ? 'Thread' : line;
    final mentions = indicator.mentioned ? thread.mentionCount : 0;
    final counted = switch (mentions) {
      0 => '',
      1 => ', 1 mention',
      _ => ', $mentions mentions',
    };
    return ContextMenuRegion(
      key: _menuKey,
      itemsBuilder: _menuItems,
      ownsFocusNode: false,
      menuWidth: notificationMenuWidth(context),
      child: Semantics(
        onLongPress: () => _menuKey.currentState?.open(),
        child: AppListRow(
          label: title,
          semanticLabel: 'Thread in ${widget.channel.name}: $title$counted',
          selected: widget.open,
          unread: indicator.unread,
          mentioned: indicator.mentioned,
          leading: Icon(
            AppIcons.thread,
            size: AppSizes.icon16,
            color: tokens.textSecondary,
          ),
          trailing: mentions > 0 ? CountPill(mentions) : null,
          onTap: () => openThreadOverChannel(
            ProviderScope.containerOf(context, listen: false),
            GoRouter.of(context),
            MediaQuery.sizeOf(context).width,
            parentChannelId: widget.channel.id,
            threadId: thread.id,
            messageId: thread.unreadCount > 0
                ? thread.firstUnreadMessageId
                : null,
          ),
        ),
      ),
    );
  }

  List<Widget> _menuItems(BuildContext rowContext, VoidCallback close) {
    final host = menuHostContext(rowContext);
    final container = ProviderScope.containerOf(host, listen: false);
    final thread = widget.row.thread;
    final muted = container
        .read(channelNotificationOverridesProvider)
        .isMuted(thread.id);
    Future<void> say(String whatFailed, Future<void> Function() action) async {
      final failure = await runGuarded(whatFailed: whatFailed, action: action);
      if (failure != null && host.mounted) showMenuFailure(host, failure);
    }

    return [
      if (thread.unreadCount > 0)
        AppMenuItem(
          label: 'Mark as read',
          leading: AppIcons.check,
          onTap: () {
            close();
            unawaited(
              say('Could not mark the thread as read', () async {
                await markChannelsRead(container, [thread.id]);
                container.invalidate(unreadThreadsProvider);
              }),
            );
          },
        ),
      AppMenuItem(
        label: muted ? 'Unmute thread' : 'Mute thread',
        leading: muted ? AppIcons.notificationsOn : AppIcons.notificationsOff,
        onTap: () {
          close();
          final overrides = container.read(
            channelNotificationOverridesProvider.notifier,
          );
          unawaited(
            say(
              'Could not change notifications for the thread',
              () => muted
                  ? overrides.clear(thread.id)
                  : overrides.mute(thread.id),
            ),
          );
        },
      ),
    ];
  }
}
