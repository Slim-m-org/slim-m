// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one menu a channel row offers, reached three ways: a right-click or
/// long-press on the row (`ContextMenuRegion`, wired in
/// `channel_rail_channel_rows.dart`), and the row's own kebab, which used to
/// open a separate "manage" sheet directly instead of this menu - the
/// "outdated code" backlog item 135 named. The kebab now opens this same
/// [ContextMenuRegion] programmatically (see `ContextMenuRegionState.open`)
/// rather than keeping a second, divergent affordance.
///
/// "Manage channel..." (rename, topic, delete) and "Channel permissions..."
/// used to be two separate entries into two disconnected surfaces; they are
/// now one "Channel settings" entry into one screen
/// (`channel_settings_screen.dart`) that gates its own sections on the same
/// two bits this menu used to gate the two entries on.
///
/// Split out of `channel_rail_channel_rows.dart` to keep that file inside
/// the review budget once it also carried the kebab's own `GlobalKey` wiring.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../providers/providers.dart';
import '../providers/channel_permissions.dart';
import '../../../routing/routes.dart';
import '../../canvas/providers/canvas_open.dart';
import '../screens/channel_settings_screen.dart';
import '../providers/channel_notification_overrides_controller.dart';
import 'channel_rail.dart' show selectedChannelId;
import '../../../widgets/menu_host.dart';
import '../../../widgets/menu_outcome.dart';
import 'channel_settings_danger_zone.dart';
import 'leave_thread.dart';
import 'row_menu_notifications.dart';
import '../../voice/providers/voice_call_history.dart';
import '../../voice/providers/voice_flags.dart';
import '../../voice/widgets/voice_room_settings_sheet.dart';
import 'channel_notifications_menu.dart';

/// "Open chat" and "View details" on a voice channel other than a lobby, to
/// read it or look over its calls without joining. Marking it read or unread,
/// its Notifications submenu (tapping the active
/// choice clears back to the account default), and "Channel
/// settings" for a caller who holds [canManage], the deployment-wide
/// MANAGE_ROLES bit (deployment-wide or through this channel's rows), or both - the settings screen itself decides which
/// sections a holder of only one of the two actually sees. A [canManage]
/// holder also gets "Delete channel..." so deleting is not three taps deep.
///
/// Read fresh every time the menu opens rather than watched, the same choice
/// `DmRow._menuItems`'s own doc comment makes: the row itself already
/// rebuilds on a live mute change, and a menu that is already open does not
/// need to react to one landing mid-look.
List<Widget> channelRowMenuItems(
  BuildContext rowContext,
  VoidCallback close,
  Channel channel,
  bool canManage, {
  ValueChanged<BuildContext>? moveToCategory,
}) {
  final context = menuHostContext(rowContext);
  final container = ProviderScope.containerOf(context, listen: false);
  final rolesEverywhere = container
      .read(myPermissionsProvider)
      .hasPermission(Perm.manageRoles);

  // It stands where its channel stands and has no permissions of its own.
  final isPrivateThread = channel.privateUnder != null;

  final canEditThisRoom = canEditRoom(
    channel,
    container.read(sessionProvider).tokens?.userId,
    canManage: canManage,
  );

  // A lobby's own chat is never shown, so there is nothing to open or mark.
  final isLobby = channel.createsRooms == true;
  final markRead = isLobby
      ? null
      : markReadStateMenuItem(context, container, channel, close, isDm: false);
  final lead = [
    if (channel.kind == 'voice' && !isLobby) ...[
      _openChatItem(context, channel, close),
      if (channel.hasCanvas) _openCanvasItem(context, channel, close),
      _viewDetailsItem(context, channel, close),
    ],
    if (channel.isCanvasChannel) _openChatItem(context, channel, close),
    ?markRead,
  ];

  List<Widget> managing(bool canChangeRights) => [
    if (canManage || canChangeRights || canEditThisRoom || isPrivateThread) ...[
      const AppMenuDivider(),
      if (canEditThisRoom)
        AppMenuItem(
          label: 'Room options...',
          leading: AppIcons.edit,
          onTap: () {
            close();
            unawaited(showVoiceRoomSettingsSheet(context, room: channel));
          },
        ),
      if (moveToCategory != null && !isPrivateThread)
        AppMenuItem(
          label: 'Move to category...',
          leading: AppIcons.moveIntoCategory,
          onTap: () {
            close();
            moveToCategory(context);
          },
        ),
      if (canManage || canChangeRights || isPrivateThread)
        AppMenuItem(
          label: isPrivateThread ? 'Thread settings' : 'Channel settings',
          leading: AppIcons.settings,
          onTap: () {
            // Captured before push() moves the router's own location; see ChannelSettingsRouteArgs.
            final wasOpen = selectedChannelId(context) == channel.id;
            close();
            context.push(
              Routes.channelSettings,
              extra: ChannelSettingsRouteArgs(
                channel: channel,
                wasOpen: wasOpen,
              ),
            );
          },
        ),
      // Managers see the thread without being in it; its settings show whether they are.
      if (isPrivateThread && !canManage)
        AppMenuItem(
          label: 'Leave thread...',
          leading: AppIcons.signOut,
          tone: AppMenuItemTone.danger,
          onTap: () {
            final wasOpen = selectedChannelId(context) == channel.id;
            close();
            unawaited(
              _confirmAndLeave(context, container, channel, wasOpen: wasOpen),
            );
          },
        ),
      if (canManage)
        AppMenuItem(
          label: 'Delete ${channelNoun(channel)}...',
          leading: AppIcons.delete,
          tone: AppMenuItemTone.danger,
          onTap: () {
            final wasOpen = selectedChannelId(context) == channel.id;
            close();
            unawaited(
              confirmAndDeleteChannel(
                context,
                container,
                channel,
                wasOpen: wasOpen,
              ),
            );
          },
        ),
    ],
  ];

  return [
    if (lead.isNotEmpty) ...[...lead, const AppMenuDivider()],
    notificationsMenuItem(
      context,
      container,
      channel.id,
      close,
      muteLabel: 'Mute channel',
      channelDefault: container
          .read(channelNotificationOverridesProvider)
          .defaultFor(channel),
      voiceChannel:
          channel.kind == 'voice' ||
          (channel.isCanvasChannel && channel.hostsCall),
    ),
    // Without the deployment-wide bit, this channel's own rows may still give Manage roles.
    if (rolesEverywhere || isPrivateThread)
      ...managing(rolesEverywhere && !isPrivateThread)
    else
      Consumer(
        builder: (_, ref, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: managing(
            ref
                .watch(myChannelPermissionsProvider(channel.id))
                .hasPermission(Perm.manageRoles),
          ),
        ),
      ),
  ];
}

Future<void> _confirmAndLeave(
  BuildContext context,
  ProviderContainer container,
  Channel thread, {
  required bool wasOpen,
}) async {
  final router = GoRouter.of(context);
  if (!await confirmLeavingThread(context, thread)) return;
  final failure = await leaveThread(
    container,
    router,
    thread,
    wasOpen: wasOpen,
  );
  if (failure != null && context.mounted) showMenuFailure(context, failure);
}

/// Reads a voice channel's chat without joining its call, at every width.
AppMenuItem _openChatItem(
  BuildContext context,
  Channel channel,
  VoidCallback close,
) => AppMenuItem(
  label: 'Open chat',
  leading: AppIcons.chat,
  onTap: () {
    close();
    context.go(Routes.channel(channel.id, openChat: true));
  },
);

/// Opens a voice channel's canvas as a spectator, like the header's `CanvasOpenButton`, without joining its call.
AppMenuItem _openCanvasItem(
  BuildContext context,
  Channel channel,
  VoidCallback close,
) => AppMenuItem(
  label: 'Open canvas',
  leading: AppIcons.canvas,
  onTap: () {
    final container = ProviderScope.containerOf(context, listen: false);
    close();
    final inCall = container
        .read(voiceFlagsProvider)
        .inCallStageFor(channel.id);
    // Looking keeps closing the canvas from auto-joining; in this call it would pop the details open instead.
    context.go(Routes.channel(channel.id, openDetails: !inCall));
    container.read(canvasOpenProvider.notifier).state = channel.id;
  },
);

/// Looks over a voice channel's calls without joining, at every width; in
/// its call, with it already on screen, asks the call to open its details.
AppMenuItem _viewDetailsItem(
  BuildContext context,
  Channel channel,
  VoidCallback close,
) => AppMenuItem(
  label: 'View details',
  leading: AppIcons.activityLog,
  onTap: () {
    final container = ProviderScope.containerOf(context, listen: false);
    final onScreen = selectedChannelId(context) == channel.id;
    close();
    final inCall = container
        .read(voiceFlagsProvider)
        .inCallStageFor(channel.id);
    if (onScreen && inCall) return requestCallDetails(container, channel.id);
    context.go(Routes.channel(channel.id, openDetails: true));
  },
);
