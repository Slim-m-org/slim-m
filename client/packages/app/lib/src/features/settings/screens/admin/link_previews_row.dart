// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space-wide switch for link preview cards, on the Messages and files page.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../providers/server_info.dart';
import '../../providers/space_settings.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_hairline.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_toggle_row.dart';

class LinkPreviewsRow extends ConsumerWidget {
  const LinkPreviewsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isAllowed =
        ref.watch(spaceSettingsProvider).valueOrNull?.linkPreviewsAllowed ??
        true;
    return OptimisticSettingRow<bool, bool>(
      source: spaceLinkPreviewsProvider,
      read: (served) => served,
      write: (container, _, isOn) => _write(container, isOn),
      whatFailed: 'change link previews',
      loadError: 'Could not load link previews.',
      loading: _toggle(value: false, onChanged: null),
      row: (isOn, onChanged) => SettingsRowGroup(
        children: [
          _toggle(
            value: isAllowed && isOn,
            onChanged: isAllowed ? onChanged : null,
          ),
          if (!isAllowed)
            const SettingsSubRow(
              label: 'Whoever runs this server has to allow this first.',
            ),
        ],
      ),
    );
  }

  Widget _toggle({
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) => SettingsToggleRow(
    label: 'Link previews',
    description: 'The server fetches each page to build its card.',
    semanticLabel: 'Link previews',
    value: value,
    onChanged: onChanged,
  );

  Future<void> _write(ProviderContainer container, bool isOn) async {
    final kept = await container.read(apiProvider).setSpaceLinkPreviews(isOn);
    // An older server answers 200 and leaves them off when its operator has not allowed them.
    if (kept != isOn) {
      throw const ConflictException(
        'whoever runs this server has to allow link previews first',
      );
    }
    container.invalidate(serverInfoProvider);
  }
}
