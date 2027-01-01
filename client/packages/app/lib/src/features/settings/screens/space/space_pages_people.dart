// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space settings pages about people: joining and invites, members.
library;

import 'package:flutter/widgets.dart' show SizedBox, Widget;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../../routing/space_panes.dart';
import '../../../members/widgets/invite_friend.dart' show watchCanInviteFriend;
import '../../providers/space_page_counts.dart';
import '../../providers/space_settings_access.dart';
import '../../widgets/settings_pane.dart';
import '../admin/invite_create_sheet.dart';
import '../admin/invites_screen.dart';
import '../admin/joining_screen.dart';
import '../admin/members_pane.dart';
import '../admin/removed_members_screen.dart';
import '../admin/signing_in_pane.dart';
import '../admin/welcome_pane.dart';

List<SettingsPane> joiningAndInvitesPage(SpaceAccess access, WidgetRef ref) {
  // The way to a member's own invites is here for whoever has Space settings.
  final hasInvites = watchCanInviteFriend(ref);
  List<Widget>? createInvite({bool opensList = true}) => access.canInvite
      ? [
          InviteCreateButton(opensList: opensList),
          const SizedBox(width: AppSpacing.s8),
        ]
      : null;
  final tabs = [
    // Whoever may let people in reads the list, MANAGE_SERVER the settings and ADMINISTRATOR the claims; gated inside.
    if (access.canLetIn || access.canManageServer || access.isAdministrator)
      SettingsPane(
        id: SpacePane.joining,
        label: 'Joining',
        wide: true,
        words: const [
          'join',
          'how to join',
          'sign up',
          'approval',
          'new people',
        ],
        actions: createInvite(),
        builder: (_) => const JoiningPane(),
      ),
    if (hasInvites)
      SettingsPane(
        id: SpacePane.invites,
        label: 'Invites',
        wide: true,
        words: [
          'invite link',
          'invitation',
          'active invites',
          if (access.canInvite) ...['create invite', 'new invite', 'expires'],
        ],
        actions: createInvite(opensList: false),
        builder: (_) => const InvitesPane(),
      ),
    if (access.canManageServer)
      SettingsPane(
        id: SpacePane.welcome,
        label: 'Welcome',
        wide: true,
        words: const ['rules', 'greeting', 'welcome message', 'new member'],
        actions: createInvite(),
        builder: (_) => const WelcomePane(),
      ),
  ];
  return [
    if (tabs.isNotEmpty)
      SettingsPane.tabbed(
        id: SpacePane.joining,
        label: 'Joining and invites',
        icon: AppIcons.invite,
        badge: ref.watch(joiningCountProvider),
        words: const ['access'],
        tabs: tabs,
      ),
  ];
}

List<SettingsPane> membersPage(SpaceAccess access) {
  final tabs = [
    if (access.canManageServer)
      SettingsPane(
        id: SpacePane.members,
        label: 'Members',
        wide: true,
        // The list builds its rows as they scroll in, so it scrolls itself.
        scrollable: false,
        clearsBottom: true,
        builder: (_) => const MembersPane(),
      ),
    if (access.canBan)
      SettingsPane(
        id: SpacePane.removed,
        label: 'Removed',
        wide: true,
        words: const [
          'removed members',
          'removals',
          'banned',
          'kicked',
          'unban',
          'let back in',
        ],
        builder: (_) => const RemovedMembersPane(),
      ),
    if (access.canManageServer || access.isAdministrator)
      SettingsPane(
        id: SpacePane.signingIn,
        label: 'Signing in',
        wide: true,
        words: const [
          'account recovery',
          'reset codes',
          'locked out',
          'login',
          'sign-in',
        ],
        builder: (_) => const SigningInPane(),
      ),
  ];
  return [
    if (tabs.isNotEmpty)
      SettingsPane.tabbed(
        id: SpacePane.members,
        label: 'Members',
        icon: AppIcons.members,
        // The first tab has the page's own name, so the page answers for it.
        words: [
          'people',
          if (access.canManageServer) ...[
            'last online',
            'last seen',
            'inactive',
            'activity',
          ],
        ],
        tabs: tabs,
      ),
  ];
}
