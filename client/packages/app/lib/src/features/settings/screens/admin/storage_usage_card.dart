// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whose attachments fill the disk, on Storage: by channel, or by member while
/// Space analytics is on (decision 0008).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../format.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../routing/space_panes.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../members/providers/user_profiles.dart';
import '../../../messages/widgets/author_label.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_hairline.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_meter_row.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_segmented_block.dart';

const _title = 'Usage';

class StorageUsageCard extends StatefulWidget {
  const StorageUsageCard({super.key, required this.storage});

  final api.SpaceStorage storage;

  @override
  State<StorageUsageCard> createState() => _StorageUsageCardState();
}

class _StorageUsageCardState extends State<StorageUsageCard> {
  bool _byMember = false;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: _title,
    children: [
      SettingsSegmentedBlock(
        semanticLabel: _title,
        labels: const ['By channel', 'By member'],
        selectedIndex: _byMember ? 1 : 0,
        onSelected: (i) => setState(() => _byMember = i == 1),
      ),
      if (_byMember)
        _ByMember(totalBytes: widget.storage.attachmentBytes)
      else
        ..._byChannel(widget.storage),
    ],
  );
}

/// Heaviest first. DMs and threads are left out by the server; see
/// `store/storage.rs`.
List<Widget> _byChannel(api.SpaceStorage storage) => [
  if (storage.topChannels.isEmpty)
    const SettingsEmptyState(
      icon: AppIcons.storage,
      title: 'No channel has any stored attachments yet.',
    ),
  for (final channel in storage.topChannels)
    SettingsMeterRow(
      label: '#${channel.name}',
      value: formatByteSize(channel.attachmentBytes),
      fraction: meterFraction(channel.attachmentBytes, storage.attachmentBytes),
    ),
];

/// Fetched only once somebody asks for it: the answer names members.
class _ByMember extends ConsumerWidget {
  const _ByMember({required this.totalBytes});

  final int totalBytes;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final analytics = ref.watch(spaceAnalyticsProvider);
    final loaded = analytics.valueOrNull;
    if (loaded == null) {
      return analytics.hasError
          ? LoadErrorBlock(
              message: 'Could not load storage by member.',
              onRetry: () => ref.invalidate(spaceAnalyticsProvider),
            )
          : const Padding(
              padding: EdgeInsets.all(AppSpacing.s16),
              child: Center(child: AppSpinner()),
            );
    }
    if (!loaded.enabled) {
      return SettingsLinkRow(
        title: 'Space analytics is off',
        detail: 'Turn it on to see storage by member.',
        onTap: () => openSpacePane(context, SpacePane.analytics),
      );
    }
    final usage = loaded.memberStorage ?? const [];
    if (usage.isEmpty) {
      return const SettingsEmptyState(
        icon: AppIcons.members,
        title: 'Nobody has uploaded an attachment yet.',
      );
    }
    resolveAuthorProfiles(ref, usage.map((u) => u.userId));
    final profiles = ref.watch(batchProfilesControllerProvider);
    return SettingsRowGroup(
      children: [
        for (final member in usage)
          SettingsMeterRow(
            label: authorLabel(
              authorId: member.userId,
              cachedDisplayName: null,
              profiles: profiles,
            ),
            value: formatByteSize(member.attachmentBytes),
            fraction: meterFraction(member.attachmentBytes, totalBytes),
          ),
      ],
    );
  }
}
