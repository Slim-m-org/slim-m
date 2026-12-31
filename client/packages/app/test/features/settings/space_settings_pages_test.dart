// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who sees which page and tab of Space settings, one right at a time: each
/// right opens what the server lets it do and nothing more, and whoever has a
/// way in finds at least one page.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_news.dart';
import 'package:slimm_app/src/features/settings/providers/space_page_counts.dart';
import 'package:slimm_app/src/features/settings/providers/space_settings_access.dart';
import 'package:slimm_app/src/features/settings/screens/admin/invite_create_sheet.dart';
import 'package:slimm_app/src/features/settings/screens/space_settings_section.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_pane.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/role_ladder.dart';

/// Page name to the tabs in it; a page without tabs has none.
typedef _Pages = Map<String, List<String>>;

Future<List<SettingsPaneGroup>> _groups(
  WidgetTester tester, {
  int permissions = 0,
  bool isOwner = false,
  Map<String, int> channels = const {},
  bool membersCanInvite = false,
}) async {
  late List<SettingsPaneGroup> groups;
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        myPermissionsProvider.overrideWithValue(permissions),
        roleLadderProvider.overrideWithValue(
          RoleLadder(permissions: permissions, isOwner: isOwner),
        ),
        hasImportProvider.overrideWithValue(false),
        serverInfoProvider.overrideWith(
          (ref) => api.Version(
            name: 'slim-m',
            version: '1.0.0',
            protocol: 1,
            membersCanInvite: membersCanInvite,
          ),
        ),
        rolesProvider.overrideWith((ref) => []),
        listedChannelRightsProvider.overrideWith((ref) => channels),
        openReportsCountProvider.overrideWithValue(null),
        joiningCountProvider.overrideWithValue(null),
        openAlertsCountProvider.overrideWithValue(null),
        moduleUpdatesCountProvider.overrideWithValue(null),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          groups = spaceSettingsPaneGroups(ref);
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  await tester.pump();
  return groups;
}

_Pages _pages(List<SettingsPaneGroup> groups) => {
  for (final group in groups)
    for (final page in group.panes)
      page.label: [for (final tab in page.tabs) tab.label],
};

const _manageServer = <String, List<String>>{
  'Name and look': [],
  'Emoji and sounds': ['Emoji', 'Sounds'],
  'Messages and files': [],
  'Calls': [],
  'Modules and bots': ['Modules', 'Bots', 'Webhooks'],
  'Joining and invites': ['Joining', 'Welcome'],
  'Members': ['Members', 'Signing in'],
  'Storage': [],
  'Server health': [],
  'Audit and analytics': ['Audit log', 'Analytics'],
};

const _byRight = <(String, int, _Pages)>[
  ('Manage server', Perm.manageServer, _manageServer),
  (
    'Manage roles',
    Perm.manageRoles,
    {
      'Roles and permissions': ['Roles', 'Channels'],
    },
  ),
  (
    'Manage messages',
    Perm.manageMessages,
    {
      'Reports': ['Open', 'History'],
    },
  ),
  (
    'View moderation history',
    Perm.viewModerationHistory,
    {
      'Reports': ['History'],
    },
  ),
  (
    'Remove members',
    Perm.kickMembers,
    {
      'Joining and invites': ['Joining'],
    },
  ),
  (
    'Ban members',
    Perm.banMembers,
    {
      'Members': ['Removed'],
    },
  ),
  (
    'Create invite',
    Perm.createInvite,
    {
      'Joining and invites': ['Invites'],
    },
  ),
  ('Read debug logs', Perm.readDebugLogs, {'Server health': []}),
];

void main() {
  for (final (name, bit, pages) in _byRight) {
    testWidgets('$name alone opens ${pages.keys.join(', ')}', (tester) async {
      expect(_pages(await _groups(tester, permissions: bit)), pages);
      expect(spaceSettingsReachable(bit), isTrue);
    });
  }

  testWidgets('no other right opens anything, and none has a way in', (
    tester,
  ) async {
    final opening = {for (final (_, bit, _) in _byRight) bit};
    for (final (bit, name) in Perm.editable) {
      if (opening.contains(bit) || bit == Perm.administrator) continue;
      expect(
        _pages(await _groups(tester, permissions: bit)),
        isEmpty,
        reason: name,
      );
      expect(spaceSettingsReachable(bit), isFalse, reason: name);
    }
  });

  testWidgets('an administrator has every page, in three groups', (
    tester,
  ) async {
    final groups = await _groups(tester, permissions: Perm.all);
    expect(
      {
        for (final g in groups) g.label: _pages([g]),
      },
      <String?, _Pages>{
        'Space': {
          'Name and look': <String>[],
          'Emoji and sounds': ['Emoji', 'Sounds'],
          'Messages and files': <String>[],
          'Calls': <String>[],
          'Modules and bots': ['Modules', 'Bots', 'Webhooks'],
        },
        'People': {
          'Joining and invites': ['Joining', 'Invites', 'Welcome'],
          'Members': ['Members', 'Removed', 'Signing in'],
          'Roles and permissions': ['Roles', 'Channels'],
          'Reports': ['Open', 'History'],
        },
        'Server': {
          'Storage': <String>[],
          'Server health': <String>[],
          'Import and export': <String>[],
          'Audit and analytics': ['Audit log', 'Analytics'],
        },
      },
    );
    // Two maps are equal in any order, and the order is half of what the list is.
    expect(_pages(groups).keys, [
      'Name and look',
      'Emoji and sounds',
      'Messages and files',
      'Calls',
      'Modules and bots',
      'Joining and invites',
      'Members',
      'Roles and permissions',
      'Reports',
      'Storage',
      'Server health',
      'Import and export',
      'Audit and analytics',
    ]);
  });

  testWidgets('where members may invite, a manager has a list of invites', (
    tester,
  ) async {
    final groups = await _groups(
      tester,
      permissions: Perm.manageServer,
      membersCanInvite: true,
    );
    expect(_pages(groups)['Joining and invites'], [
      'Joining',
      'Invites',
      'Welcome',
    ]);
  });

  testWidgets('where members may invite, whoever has any page there has the '
      'list too', (tester) async {
    for (final (name, bit, _) in _byRight) {
      final pages = _pages(
        await _groups(tester, permissions: bit, membersCanInvite: true),
      );
      expect(pages['Joining and invites'], contains('Invites'), reason: name);
    }
    final channelOnly = await _groups(
      tester,
      channels: {'c1': Perm.manageRoles},
      membersCanInvite: true,
    );
    expect(_pages(channelOnly)['Joining and invites'], ['Invites']);
  });

  testWidgets('every tab of Joining and invites has the create button, for '
      'whoever may invite', (tester) async {
    Future<Map<String, bool>> buttons(int permissions) async {
      final groups = await _groups(tester, permissions: permissions);
      final page = groups
          .expand((g) => g.panes)
          .firstWhere((p) => p.label == 'Joining and invites');
      return {
        for (final tab in page.tabs)
          tab.label: (tab.actions ?? []).any((a) => a is InviteCreateButton),
      };
    }

    expect(await buttons(Perm.manageServer), {
      'Joining': false,
      'Welcome': false,
    });
    expect(await buttons(Perm.manageServer | Perm.createInvite), {
      'Joining': true,
      'Invites': true,
      'Welcome': true,
    });
  });

  testWidgets('one channel to manage roles in opens Channels, not Roles', (
    tester,
  ) async {
    final groups = await _groups(tester, channels: {'c1': Perm.manageRoles});
    expect(_pages(groups), {
      'Roles and permissions': ['Channels'],
    });
  });

  testWidgets('the import is the owner\'s and the export an administrator\'s', (
    tester,
  ) async {
    SettingsPane page(List<SettingsPaneGroup> groups) => groups
        .expand((g) => g.panes)
        .firstWhere((p) => p.label == 'Import and export');

    final owner = page(await _groups(tester, isOwner: true));
    expect(owner.subPages.keys, ['import']);
    final admin = page(await _groups(tester, permissions: Perm.all));
    expect(admin.subPages, isEmpty);
    expect(
      _pages(await _groups(tester, permissions: Perm.manageServer)),
      isNot(contains('Import and export')),
    );
  });

  testWidgets('every page and tab has an id of its own', (tester) async {
    final groups = await _groups(tester, permissions: Perm.all, isOwner: true);
    final leaves = [
      for (final page in groups.expand((g) => g.panes))
        if (page.tabs.isEmpty)
          page.id
        else ...[
          for (final tab in page.tabs) tab.id,
        ],
    ];
    expect(leaves.toSet(), hasLength(leaves.length));
    for (final page in groups.expand((g) => g.panes)) {
      expect(page.holds(page.id), isTrue, reason: page.label);
    }
  });
}
