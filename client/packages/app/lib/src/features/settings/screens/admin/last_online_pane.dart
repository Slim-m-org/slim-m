// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When each member was last online, longest ago first: the groundwork for finding inactive members.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../routing/routes.dart';
import '../../../members/providers/member_presence.dart' show membersProvider;
import '../../providers/last_online.dart';
import '../../widgets/settings_entity_row.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';
import '../settings_screen_scaffold.dart';

class LastOnlineScreen extends StatelessWidget {
  const LastOnlineScreen({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScreenScaffold(
    title: 'Last online',
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    child: LastOnlinePane(),
  );
}

class LastOnlinePane extends ConsumerStatefulWidget {
  const LastOnlinePane({super.key});

  @override
  ConsumerState<LastOnlinePane> createState() => _LastOnlinePaneState();
}

class _LastOnlinePaneState extends ConsumerState<LastOnlinePane> {
  bool _longestAgoFirst = true;

  @override
  Widget build(BuildContext context) {
    final members = ref.watch(membersProvider);
    final seen = ref.watch(memberLastOnlineProvider);
    return AppAsyncView<(List<api.UserProfile>, Map<String, int>)>(
      value: AppAsyncState(
        data: members.valueOrNull == null || seen.valueOrNull == null
            ? null
            : (members.requireValue, seen.requireValue),
        error: members.error ?? seen.error,
      ),
      center: false,
      errorMessage: 'Could not load when members were last online.',
      onRetry: () {
        ref.invalidate(membersProvider);
        ref.invalidate(memberLastOnlineProvider);
      },
      data: (context, loaded) {
        final (people, lastOnline) = loaded;
        final ordered = membersByLastOnline(
          people,
          lastOnline,
          longestAgoFirst: _longestAgoFirst,
        );
        return SettingsSectionCard(
          title: 'Members',
          description: 'Hidden presence does not hide a member from admins.',
          children: [
            SettingsSegmentedRow<bool>(
              label: 'Order',
              value: _longestAgoFirst,
              choices: const [
                SettingsChoice(value: true, label: 'Longest ago'),
                SettingsChoice(value: false, label: 'Most recent'),
              ],
              onChanged: (value) => setState(() => _longestAgoFirst = value),
            ),
            for (final member in ordered)
              SettingsEntityRow(
                key: ValueKey(member.id),
                dense: true,
                headline: member.displayName,
                details: [
                  SettingsEntityDetail(lastOnlineLabel(lastOnline[member.id])),
                ],
              ),
          ],
        );
      },
    );
  }
}
