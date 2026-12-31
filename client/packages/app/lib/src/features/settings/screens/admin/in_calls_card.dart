// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What members can do in this Space's calls, one row each.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../../providers/server_info.dart';
import '../../../../widgets/load_error_block.dart';
import '../../providers/space_settings.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/space_setting_switch_row.dart';
import 'encrypted_calls_row.dart';
import 'silent_members_rows.dart';
import 'strong_noise_row.dart';

class InCallsCard extends ConsumerWidget {
  const InCallsCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(spaceSettingsProvider);
    return SettingsSectionCard(
      title: 'In calls',
      children: [
        if (settings.hasError && !settings.hasValue)
          LoadErrorBlock(
            message: 'Could not load these settings.',
            onRetry: () => ref.invalidate(spaceSettingsProvider),
          )
        else ...[
          // An older server has neither switch, and says nothing about them.
          if (ref.watch(raisedHandsSwitchableProvider))
            SpaceSettingSwitchRow(
              label: 'Raised hands',
              description:
                  'When off, raised hands go down and nobody can raise one.',
              whatFailed: 'change raised hands',
              read: (settings) => settings.raisedHandsEnabled,
              update: (on) => SpaceSettingsUpdate(raisedHandsEnabled: on),
            ),
          if (ref.watch(soundboardSwitchableProvider))
            SpaceSettingSwitchRow(
              label: 'Soundboard',
              description: 'When off, the clips stay but nobody can play them.',
              whatFailed: 'change the soundboard',
              read: (settings) => settings.soundboardEnabled,
              update: (on) => SpaceSettingsUpdate(soundboardEnabled: on),
            ),
          const StrongNoiseRow(),
        ],
        const EncryptedCallsRow(),
        const SilentMembersRows(),
      ],
    );
  }
}
