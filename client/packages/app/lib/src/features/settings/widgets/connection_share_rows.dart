// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The activity switches of the Connections card (decisions 0044, 0115): each
/// linked account's sits under its own row, this device's player after them.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../spotify/spotify_link.dart';
import '../../members/providers/activity_feeds.dart';
import '../../members/providers/activity_sharing_settings.dart';
import '../providers/steam_connection.dart';
import 'settings_search.dart';
import 'settings_section_header.dart';
import 'settings_toggle_row.dart';

/// The switch under a linked account's row, in the same group.
class _ShareSubRow extends StatelessWidget {
  const _ShareSubRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SettingsHighlightTarget(
    label: label,
    child: SettingsSubRow(
      label: label,
      indentBy: SettingsSubRow.underTile,
      trailing: AppToggle(
        value: value,
        onChanged: onChanged,
        semanticLabel: label,
      ),
    ),
  );
}

/// Steam's switch lives on the server, so its failures show here beside it.
class ShareGameRow extends ConsumerWidget {
  const ShareGameRow({super.key, required this.steam});

  final api.LinkedAccount steam;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chosen = ref.watch(steamConnectionProvider.select((c) => c.sharing));
    final error = ref.watch(
      steamConnectionProvider.select((c) => c.sharingError),
    );
    final controller = ref.read(steamConnectionProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ShareSubRow(
          label: 'Show my game',
          value: chosen ?? steam.shareActivity,
          onChanged: (value) => unawaited(controller.setSharing(value)),
        ),
        if (error != null)
          SettingsCardBlock(
            children: [
              AppErrorState(
                message: error,
                onDismiss: controller.dismissSharingError,
              ),
            ],
          ),
      ],
    );
  }
}

class ShareTrackRow extends ConsumerWidget {
  const ShareTrackRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => _ShareSubRow(
    label: 'Show my track',
    value: ref.watch(shareSpotifyProvider),
    onChanged: (value) =>
        ref.read(shareSpotifyProvider.notifier).setEnabled(value),
  );
}

/// This device's media player needs no account; nothing where there is none.
class ShareListeningRow extends ConsumerWidget {
  const ShareListeningRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final feed = ref
        .watch(availableActivityFeedsProvider)
        .where((feed) => feed.enabled == shareListeningProvider)
        .firstOrNull;
    if (feed == null) return const SizedBox.shrink();
    return SettingsToggleRow(
      label: feed.label,
      description: feed.description,
      value: ref.watch(feed.enabled),
      onChanged: (value) => ref.read(feed.enabled.notifier).setEnabled(value),
      semanticLabel: feed.label,
    );
  }
}
