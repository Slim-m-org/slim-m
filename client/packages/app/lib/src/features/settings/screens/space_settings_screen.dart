// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings, in the same nav-and-pane shape personal settings has
/// ([SettingsPanesScaffold]); its list is `space_settings_section.dart`. Reached only from the rail's Space menu, which hides
/// itself for a caller holding none of the gating bits.
///
/// A caller holding none of them gets a stated reason rather than nothing.
/// The check watches [spaceSettingsReachableProvider], so a member whose last gating
/// permission is revoked *while this is open* (a live role edit, a demotion)
/// sees the reason rather than a blank frame.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../channels/providers/channel_permissions.dart';
import '../../../permissions.dart';
import '../../../providers/admin_providers.dart' show rolesProvider;
import '../../../providers/effective_me.dart' show meProvider;
import '../../../sync/providers/shown_sync_status.dart';
import '../../../widgets/answer_wait.dart';
import '../../../widgets/load_error_block.dart';
import '../../../routing/routes.dart';
import '../widgets/settings_notice.dart';
import '../widgets/settings_panes.dart';
import 'space_settings_section.dart';
import '../providers/space_settings_access.dart';
import 'settings_screen_scaffold.dart';
import '../providers/settings_index_gates.dart';

const _title = 'Space settings';
const _backTooltip = 'Back to channels';

class SpaceSettingsScreen extends ConsumerWidget {
  const SpaceSettingsScreen({
    super.key,
    this.initialPaneId,
    this.initialPageId,
    this.onPaneChanged,
    this.onPageChanged,
  });

  /// See [SettingsPanesScaffold.initialPaneId].
  final String? initialPaneId;

  /// See [SettingsPanesScaffold.initialPageId].
  final String? initialPageId;

  /// See [SettingsPanesScaffold.onPaneChanged].
  final ValueChanged<String?>? onPaneChanged;

  /// See [SettingsPanesScaffold.onPageChanged].
  final void Function(String paneId, String? pageId)? onPageChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(spaceSettingsReachableProvider)) {
      final me = ref.watch(meProvider);
      final listed = ref.watch(listedChannelRightsProvider);
      // Not known to have nothing until the profile, the channel listing and any role list they lead to are read.
      final asking =
          listed == null ||
          (listed.values.any((bits) => bits.hasPermission(Perm.manageRoles)) &&
              ref.watch(rolesProvider).isLoading);
      if (me.valueOrNull == null || asking) {
        return SettingsScreenScaffold(
          title: _title,
          backTooltip: _backTooltip,
          backFallback: Routes.channels,
          scrollable: false,
          child: me.hasError && !me.isLoading && !ref.watch(saysOfflineProvider)
              ? LoadErrorBlock(
                  message: 'Could not load your permissions.',
                  onRetry: () => ref.invalidate(meProvider),
                )
              : const AnswerWait(
                  message: 'Space settings open when the server answers.',
                ),
        );
      }
      return const SettingsScreenScaffold(
        title: _title,
        // Reached with go(), which replaces, so there is no stack to pop.
        backTooltip: _backTooltip,
        backFallback: Routes.channels,
        scrollable: false,
        child: SettingsNotice(
          message: 'None of your roles grant access to anything here.',
          detail: 'An administrator can grant you access.',
        ),
      );
    }
    return SettingsPanesScaffold(
      searchEntries: ref.watch(spaceSearchEntriesProvider),
      initialPaneId: initialPaneId,
      initialPageId: initialPageId,
      onPaneChanged: onPaneChanged,
      onPageChanged: onPageChanged,
      returnsFromLink: true,
      title: _title,
      backTooltip: _backTooltip,
      backFallback: Routes.channels,
      groups: spaceSettingsPaneGroups(ref),
    );
  }
}
