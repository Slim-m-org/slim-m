// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One direct-message row in the rail: open on tap, and a right-click or
/// long-press menu to close it, mute it, narrow it to mentions only, or
/// report or block the person on the other end of it. A group DM shows
/// stacked avatars and offers its members sheet, rename, leave and delete
/// instead of close, report and block.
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
///
/// The avatar carries the peer's presence dot, the same [UserAvatar] dot
/// `MemberRow` draws; `DirectMessagesSection` seeds it from the
/// deployment-wide roster, since one deployment is one community and every
/// DM peer is already a member of it. A peer not yet reported draws none.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/blocks_controller.dart';
import '../providers/channel_notification_overrides_controller.dart';
import '../../voice/providers/dm_call_activity.dart';
import '../providers/dm_departure.dart';
import '../../../providers/providers.dart' show sessionProvider;
import 'group_avatar_stack.dart';
import 'group_dm_members_sheet.dart';
import '../../messages/providers/unread_indicator_rules.dart';
import '../../../routing/routes.dart';
import '../../voice/screens/dm_call_pane.dart' show dmCallOpenProvider;
import '../../../widgets/context_menu_region.dart';
import 'row_menu_notifications.dart';
import '../../members/widgets/safety_actions.dart';
import '../../members/widgets/user_avatar.dart';
import '../providers/channel_latest_message_at.dart';
import 'channel_notifications_menu.dart';

/// [channel] is never the caller's own personal space: Notes is the rail
/// footer's `RailNotesButton`, not a row, and a self-conversation has no
/// other participant to report or block.
class DmRow extends ConsumerWidget {
  const DmRow({
    super.key,
    required this.channel,
    required this.selected,
    this.onMenuVisible,
    this.asksForCall = true,
  });

  final Channel channel;
  final bool selected;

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
  List<Widget> _menuItems(
    BuildContext context,
    WidgetRef ref,
    VoidCallback close,
  ) {
    final peerId = channel.dmParticipantId;
    final blocked = peerId != null && ref.read(blocksProvider).contains(peerId);
    final container = ProviderScope.containerOf(context, listen: false);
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
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Queued, not fetched directly: the controller bounds how many rows become simultaneous requests.
    if (asksForCall) {
      ref.read(dmCallActivityProvider.notifier).ensureTracked(channel.id);
    }
    final inCall = ref.watch(
      dmCallActivityProvider.select((m) => m[channel.id] ?? false),
    );
    // A live call outranks the mute glyph in this one slot; unread still counts either way.
    final override = ref.watch(
      channelNotificationOverridesProvider.select(
        (s) => s.overrideFor(channel.id),
      ),
    );
    final muted = override == api.NotificationPreference.nothing;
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
        itemsBuilder: (menuContext, close) =>
            _menuItems(menuContext, ref, close),
        // AppListRow is already its own tab stop; see ContextMenuFocus.ownsFocusNode.
        ownsFocusNode: false,
        onVisibilityChanged: onMenuVisible,
        menuWidth: notificationMenuWidth(context),
        child: _departureTooltip(
          departure,
          AppListRow(
            label: channel.name,
            selected: selected,
            unread: indicator.unread,
            mentioned: indicator.mentioned,
            muted: muted || departure != null,
            labelColor: departure == null ? null : tokens.textSecondary,
            leading: channel.isGroupDm
                ? GroupAvatarStack(
                    memberIds: [
                      for (final id in channel.groupMemberIds)
                        if (id != ref.watch(sessionProvider).tokens?.userId) id,
                    ],
                    badge: _badgeOf(departure),
                  )
                : UserAvatar(
                    name: channel.name,
                    userId: channel.dmParticipantId,
                    size: AppAvatarSize.s28,
                    presence: true,
                    badge: _badgeOf(departure),
                  ),
            trailing: inCall
                ? Icon(
                    AppIcons.startCall,
                    size: AppSizes.icon16,
                    color: tokens.accent,
                  )
                : muted
                ? Icon(
                    AppIcons.notificationsOff,
                    size: AppSizes.icon16,
                    color: tokens.textSecondary,
                  )
                : null,
            stateDescription: inCall
                ? 'call in progress'
                : departure?.label.toLowerCase(),
            onTap: () {
              // Opens straight into the call pane, the same double action RailCallSummary uses.
              if (inCall) {
                ref.read(dmCallOpenProvider.notifier).state = channel.id;
              }
              context.go(Routes.channel(channel.id));
            },
          ),
        ),
      ),
    );
  }
}

AppAvatarBadge? _badgeOf(DmDeparture? departure) => switch (departure) {
  DmDeparture.left => AppAvatarBadge.left,
  DmDeparture.deleted => AppAvatarBadge.deleted,
  null => null,
};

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
