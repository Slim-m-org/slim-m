// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rail header's chevron menu: read-state, saved messages and Space settings.
/// Channel creation lives in the rail's blank-space menu and category headers.
///
/// Its own file so `channel_rail_frame.dart` carries the rail's fixed bars
/// rather than also carrying an overlay menu's wiring.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../widgets/anchored_menu.dart';
import '../../../widgets/animated_menu_portal.dart';
import '../../../providers/admin_providers.dart';
import '../../../widgets/menu_host.dart';
import 'row_menu_notifications.dart';
import '../../members/widgets/invite_friend.dart';
import '../../messages/widgets/inbox_sheet.dart';
import '../../messages/widgets/saved_messages_sheet.dart';
import '../../settings/providers/space_settings_access.dart';

/// Every member gets it; "Space settings" only per [spaceSettingsReachableProvider].
class SpaceMenuButton extends ConsumerStatefulWidget {
  const SpaceMenuButton({super.key});

  @override
  ConsumerState<SpaceMenuButton> createState() => _SpaceMenuButtonState();
}

class _SpaceMenuButtonState extends ConsumerState<SpaceMenuButton> {
  final _controller = AnimatedMenuController();

  @override
  Widget build(BuildContext context) {
    // Asked before the menu opens, so no entry moves under the finger when the answer lands.
    ref.watch(spaceSettingsReachableProvider);
    return AnchoredMenu(
      controller: _controller,
      menu: AppMenu(
        width: 200,
        children: _items(menuHostContext(context), ref, _controller.hide),
      ),
      child: AppIconButton(
        icon: AppIcons.chevronDown,
        semanticLabel: 'Space menu',
        onPressed: () => MediaQuery.sizeOf(context).width < kCompactWidth
            ? unawaited(_openSheet())
            : _controller.toggle(),
      ),
    );
  }

  /// A phone gets the sheet every other phone menu is, per `desktop-vs-mobile.md`.
  Future<void> _openSheet() {
    final host = menuHostContext(context);
    return showAppSheet<void>(
      context,
      bare: true,
      builder: (sheet) => Consumer(
        builder: (_, ref, _) => AppSheetMenu(
          children: _items(host, ref, () => dismissAppSheet<void>(sheet)),
        ),
      ),
    );
  }

  List<Widget> _items(BuildContext context, WidgetRef ref, VoidCallback close) {
    final spaceSettings = ref.watch(spaceSettingsReachableProvider);
    return [
      AppMenuItem(
        label: 'Inbox',
        leading: AppIcons.inbox,
        onTap: () {
          close();
          showInboxSheet(context);
        },
      ),
      AppMenuItem(
        label: 'Unreads',
        leading: AppIcons.unread,
        onTap: () {
          close();
          context.push(Routes.unreads);
        },
      ),
      markSpaceReadMenuItem(
        context,
        ProviderScope.containerOf(context, listen: false),
        close,
      ),
      // Above settings and outside the manage gate: keeping messages is something every member does.
      AppMenuItem(
        label: 'Saved messages',
        leading: AppIcons.bookmark,
        onTap: () {
          close();
          showSavedMessagesSheet(context);
        },
      ),
      if (watchCanInviteFriend(ref))
        AppMenuItem(
          label: 'Invite a friend',
          leading: AppIcons.invite,
          onTap: () {
            close();
            inviteAFriend(context);
          },
        ),
      // Space settings is the way in for anyone who holds a settings permission; a member who may only invite has none, so this is theirs.
      if (watchCanInviteFriend(ref) &&
          !spaceSettingsReachable(ref.watch(myPermissionsProvider)))
        AppMenuItem(
          label: 'My invites',
          leading: AppIcons.link,
          onTap: () {
            close();
            context.push(Routes.adminInvites);
          },
        ),
      // Settings stays behind the gate that makes its screen worth opening.
      if (spaceSettings)
        AppMenuItem(
          label: 'Space settings',
          leading: AppIcons.settings,
          onTap: () {
            close();
            context.push(Routes.spaceSettings);
          },
        ),
    ];
  }
}
