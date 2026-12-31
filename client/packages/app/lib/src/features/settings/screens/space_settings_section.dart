// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The list of Space settings: its three groups and the order of the pages in
/// them. What a page is stands in `space/`, one file per part of the list.
///
/// A page or tab is there only for who may open it ([SpaceAccess]), and a
/// group with no page is dropped whole.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart' show WidgetRef;

import '../../../providers/admin_providers.dart';
import '../providers/space_settings_access.dart';
import '../widgets/settings_pane.dart';
import 'space/space_pages_content.dart';
import 'space/space_pages_frame.dart';
import 'space/space_pages_people.dart';
import 'space/space_pages_server.dart';

List<SettingsPaneGroup> spaceSettingsPaneGroups(WidgetRef ref) {
  final access = SpaceAccess(
    ref.watch(myPermissionsProvider),
    isOwner: ref.watch(roleLadderProvider).isOwner,
    rolesViaOverwrite: ref.watch(channelsManagedByOverwriteProvider).isNotEmpty,
  );
  final groups = [
    SettingsPaneGroup(
      label: 'Space',
      panes: [
        ...nameAndLookPage(access),
        ...emojiAndSoundsPage(access),
        ...messagesAndFilesPage(access),
        ...callsPage(access),
        ...modulesAndBotsPage(access, ref),
      ],
    ),
    SettingsPaneGroup(
      label: 'People',
      panes: [
        ...joiningAndInvitesPage(access, ref),
        ...membersPage(access),
        ...rolesPage(access),
        ...reportsPage(access, ref),
      ],
    ),
    SettingsPaneGroup(
      label: 'Server',
      panes: [
        ...storagePage(access),
        ...serverHealthPage(access, ref),
        ...importAndExportPage(access, ref),
        ...hostingPage(access, ref),
        ...auditAndAnalyticsPage(access),
      ],
    ),
  ];
  return [
    for (final group in groups)
      if (group.panes.isNotEmpty) group,
  ];
}
