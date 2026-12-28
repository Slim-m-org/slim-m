// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Says how far a personal setting reaches: this Space, or this device.
/// See docs/decisions/0070-space-scoped-settings.md for which is which.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/server_info.dart';

/// Under the title of settings that do not follow the account to another device.
const onThisDeviceOnly = 'On this device only.';

/// The line under a pane's title naming the Space its settings belong to.
class SettingsSpaceNote extends ConsumerWidget {
  const SettingsSpaceNote({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final space = ref.watch(
      serverInfoProvider.select((info) => info.valueOrNull?.displayName),
    );
    if (space == null) return const SizedBox.shrink();
    return Text(
      'Only for $space',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppText.caption.copyWith(
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      ),
    );
  }
}
