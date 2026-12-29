// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings: reports, invites, roles, channel permissions, who can
/// join, and emoji, in the same nav-and-pane shape personal settings has
/// ([SettingsPanesScaffold]) rather than a scroll of rows that each push a
/// separate route. Reached only from the rail's Space menu, which hides
/// itself for a caller holding none of the gating bits.
///
/// A caller holding none of them gets a stated reason rather than nothing.
/// The check watches [spaceSettingsReachableProvider], so a member whose last gating
/// permission is revoked *while this is open* (a live role edit, a demotion)
/// sees the reason rather than a blank frame.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/channel_permissions.dart';
import '../../../permissions.dart';
import '../../../providers/admin_providers.dart' show rolesProvider;
import '../../../providers/effective_me.dart' show meProvider;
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
    this.onPaneChanged,
  });

  /// See [SettingsPanesScaffold.initialPaneId].
  final String? initialPaneId;

  /// See [SettingsPanesScaffold.onPaneChanged].
  final ValueChanged<String?>? onPaneChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(spaceSettingsReachableProvider)) {
      final me = ref.watch(meProvider);
      final channels = ref.watch(myVisibleChannelsProvider);
      // Not known to have nothing until the profile, the channels and any role list they lead to are read.
      final unread = me.valueOrNull == null ? me : channels;
      final asking =
          (channels.valueOrNull?.any(
                (c) => (c.permissions ?? 0).hasPermission(Perm.manageRoles),
              ) ??
              false) &&
          ref.watch(rolesProvider).isLoading;
      if (!unread.hasValue || asking) {
        return SettingsScreenScaffold(
          title: _title,
          backTooltip: _backTooltip,
          backFallback: Routes.channels,
          scrollable: false,
          child: unread.hasError && !unread.isLoading
              ? LoadErrorBlock(
                  message: 'Could not load your permissions.',
                  onRetry: () {
                    ref.invalidate(meProvider);
                    ref.invalidate(myVisibleChannelsProvider);
                  },
                )
              : const Center(child: AppSpinner(size: AppSpinnerSize.lg)),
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
      onPaneChanged: onPaneChanged,
      title: _title,
      backTooltip: _backTooltip,
      backFallback: Routes.channels,
      groups: spaceSettingsPaneGroups(context, ref),
    );
  }
}
