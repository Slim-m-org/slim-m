// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What every row of a direct message shares, however it is drawn: opening on
/// tap, a right-click or long-press menu to close it, mute it, narrow it to
/// mentions only, or report or block the person on the other end, the live call
/// and the mute state. A group DM's menu offers its members sheet, rename, leave
/// and delete instead of close, report and block.
///
/// Also the in-app half of `docs/IMPLIED-GAPS.md` #2: a call already
/// happening in this DM shows as an icon, and tapping the row while it is
/// lit opens straight into the call pane rather than the plain transcript.
/// Kept current by `dmCallActivityProvider` (`providers/dm_call_activity.dart`)
/// rather than `voiceRosterProvider`'s own per-channel poll: one independent
/// 15-second poller per row multiplied with the DM list and burst the
/// write-class rate budget. The rail builds every row it lists, so only its
/// first few ask, see [DmRow.asksForCall]; the full list builds and asks near
/// the viewport. See that provider's own doc comment.
///
/// "Close DM" is a real per-viewer hide on the server (`DELETE /dms/{userId}`,
/// `store/dms.rs`'s `dm_hides`), not a client-only flag: a client-only hide
/// of a shared DM would silently disagree with every other device signed
/// into the same account. It reverses itself once the other person sends something new, or
/// the moment this device opens or messages them again.
library;

import '../../../routing/call_press.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart' show sessionProvider;
import '../../../routing/routes.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/menu_host.dart';
import '../../members/providers/blocks_controller.dart';
import '../../members/widgets/safety_actions.dart';
import '../../members/widgets/user_avatar.dart';
import '../../messages/providers/unread_indicator_rules.dart';
import '../../voice/providers/dm_call.dart' show dmCallOpenProvider;
import '../../voice/providers/dm_call_activity.dart';
import '../providers/channel_latest_message_at.dart';
import '../providers/channel_notification_overrides_controller.dart';
import '../providers/dm_departure.dart';
import 'channel_notifications_menu.dart';
import 'group_avatar_stack.dart';
import 'group_dm_members_sheet.dart';
import 'row_menu_notifications.dart';

/// What a row is told about its conversation.
typedef DmRowFacts = ({
  bool inCall,
  bool muted,
  DmDeparture? departure,
  ({bool unread, bool mentioned}) indicator,
  VoidCallback open,
});

/// [channel] is never the caller's own personal space: Notes is the rail
/// footer's `RailNotesButton`, not a row, and a self-conversation has no
/// other participant to report or block.
class DmRowFrame extends ConsumerWidget {
  const DmRowFrame({
    super.key,
    required this.channel,
    required this.builder,
    this.onMenuVisible,
    this.asksForCall = true,
  });

  final Channel channel;
  final Widget Function(BuildContext context, DmRowFacts facts) builder;

  /// Whether building the row looks its call up. A list that builds every row
  /// at once says no past the first few, or it spends the read limit; the
  /// conversation listing and live events still light those.
  final bool asksForCall;

  /// Told when this row's menu opens and closes.
  final ValueChanged<bool>? onMenuVisible;

  AppMenuItem _groupItem(
    BuildContext context,
    VoidCallback close,
    String label,
    IconData icon, {
    GroupDmSheetIntent intent = GroupDmSheetIntent.members,
    bool danger = false,
  }) => AppMenuItem(
    label: label,
    leading: icon,
    tone: danger ? AppMenuItemTone.danger : AppMenuItemTone.normal,
    onTap: () {
      close();
      unawaited(showGroupDmMembersSheet(context, channel.id, intent: intent));
    },
  );

  /// Read fresh every time the menu opens rather than watched: the row
  /// itself already rebuilds on a live block change, and a menu that is
  /// already open does not need to react to one landing mid-look.
  List<Widget> _menuItems(BuildContext rowContext, VoidCallback close) {
    final context = menuHostContext(rowContext);
    final container = ProviderScope.containerOf(context, listen: false);
    final peerId = channel.dmParticipantId;
    final blocked =
        peerId != null && container.read(blocksProvider).contains(peerId);
    void run(Future<void> Function() action) {
      close();
      unawaited(action());
    }

    final markRead = markReadStateMenuItem(
      context,
      container,
      channel,
      close,
      isDm: true,
    );

    return [
      if (channel.isGroupDm) ...[
        _groupItem(context, close, 'Group members', AppIcons.members),
        _groupItem(
          context,
          close,
          'Rename group',
          AppIcons.edit,
          intent: GroupDmSheetIntent.rename,
        ),
      ],
      if (peerId != null)
        AppMenuItem(
          label: 'Close DM',
          leading: AppIcons.dismiss,
          onTap: () {
            close();
            unawaited(
              closeConversation(context, container, peerId, channel.id),
            );
          },
        ),
      if (markRead != null) ...[markRead, const AppMenuDivider()],
      notificationsMenuItem(
        context,
        container,
        channel.id,
        close,
        muteLabel: 'Mute',
        direct: true,
      ),
      if (channel.isGroupDm) ...[
        const AppMenuDivider(),
        _groupItem(
          context,
          close,
          'Leave group',
          AppIcons.signOut,
          intent: GroupDmSheetIntent.leave,
          danger: true,
        ),
        _groupItem(
          context,
          close,
          'Delete group',
          AppIcons.delete,
          intent: GroupDmSheetIntent.delete,
          danger: true,
        ),
      ],
      if (peerId != null) ...[
        const AppMenuDivider(),
        AppMenuItem(
          label: 'Report user',
          leading: AppIcons.report,
          onTap: () => run(
            () => fileReport(
              context,
              container,
              subject: api.ReportSubject.user,
              subjectId: peerId,
              subjectLabel: 'this member',
            ),
          ),
        ),
        if (blocked)
          AppMenuItem(
            label: 'Unblock',
            leading: AppIcons.restoreAccess,
            onTap: () => run(() => unblockUser(context, container, peerId)),
          )
        else
          AppMenuItem(
            label: 'Block',
            leading: AppIcons.revoke,
            tone: AppMenuItemTone.danger,
            onTap: () => run(() => blockUser(context, container, peerId)),
          ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Queued, not fetched directly: the controller bounds how many rows become simultaneous requests.
    if (asksForCall) {
      ref.read(dmCallActivityProvider.notifier).ensureTracked(channel.id);
    }
    final inCall = ref.watch(
      dmCallActivityProvider.select((m) => m[channel.id] ?? false),
    );
    final override = ref.watch(
      channelNotificationOverridesProvider.select(
        (s) => s.overrideFor(channel.id),
      ),
    );
    final departure = ref.watch(dmDepartureProvider(dmPeersOf(channel)));
    // Mentions-only leaves a DM loud: somebody writing here is addressing this account directly.
    final indicator = unreadIndicatorForChannel(
      channel,
      channelOverride: override,
      isDm: true,
    );
    // Kept loaded so the row menu knows synchronously whether Mark as unread applies.
    return KeepsLatestMessageLoaded(
      channelId: channel.id,
      child: ContextMenuRegion(
        itemsBuilder: _menuItems,
        // AppListRow is already its own tab stop; see ContextMenuFocus.ownsFocusNode.
        ownsFocusNode: false,
        onVisibilityChanged: onMenuVisible,
        menuWidth: notificationMenuWidth(context),
        child: _departureTooltip(
          departure,
          builder(context, (
            inCall: inCall,
            muted: override == api.NotificationPreference.nothing,
            departure: departure,
            indicator: (
              unread: indicator.unread,
              mentioned: indicator.mentioned,
            ),
            open: () {
              // Opens straight into the call pane, the same double action RailCallSummary uses.
              if (inCall) {
                ref.read(dmCallOpenProvider.notifier).state = channel.id;
              }
              context.go(Routes.channel(channel.id), extra: CallPress());
            },
          )),
        ),
      ),
    );
  }
}

/// The person's picture with their presence dot, or a group's faces.
class DmAvatar extends ConsumerWidget {
  const DmAvatar({
    super.key,
    required this.channel,
    required this.size,
    this.departure,
  });

  final Channel channel;
  final double size;
  final DmDeparture? departure;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final badge = switch (departure) {
      DmDeparture.left => AppAvatarBadge.left,
      DmDeparture.deleted => AppAvatarBadge.deleted,
      null => null,
    };
    if (!channel.isGroupDm) {
      return UserAvatar(
        name: channel.name,
        userId: channel.dmParticipantId,
        size: size,
        presence: true,
        badge: badge,
      );
    }
    final selfId = ref.watch(sessionProvider).tokens?.userId;
    return GroupAvatarStack(
      memberIds: [
        for (final id in channel.groupMemberIds)
          if (id != selfId) id,
      ],
      size: size,
      faceSize: switch (size) {
        AppAvatarSize.s36 => AppAvatarSize.s20,
        AppAvatarSize.s44 => AppAvatarSize.s28,
        _ => null,
      },
      badge: badge,
    );
  }
}

/// Hover names the badge in words; the row's own state description stays the screen reader's cue.
Widget _departureTooltip(DmDeparture? departure, Widget row) {
  if (departure == null) return row;
  return Tooltip(
    message: departure.label,
    excludeFromSemantics: true,
    triggerMode: TooltipTriggerMode.manual,
    child: row,
  );
}
