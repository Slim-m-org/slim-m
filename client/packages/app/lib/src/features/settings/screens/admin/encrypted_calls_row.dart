// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the Space allows encrypted calls, on its Calls page, and what new voice channels start with.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../../providers/admin_providers.dart';
import '../../providers/settings_actions.dart';
import '../../providers/space_settings.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_toggle_row.dart';

const allowEncryptedCallsLabel = 'Allow encrypted calls';

/// Empty where the server has no encrypted calls.
class EncryptedCallsRow extends ConsumerWidget {
  const EncryptedCallsRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final available = ref.watch(
      spaceEncryptedCallsProvider.select((s) => s.valueOrNull?.available),
    );
    final transcripts = ref.watch(
      spaceSettingsProvider.select((s) => s.valueOrNull?.callTranscription),
    );
    return OptimisticSettingRow<SpaceEncryptedCalls?, bool>(
      source: spaceEncryptedCallsProvider,
      read: (served) => served?.isAllowed,
      write: (container, _, allowed) => container
          .read(settingsActionsProvider)
          .setSpaceEncryptedCalls(allowed),
      whatFailed: 'change encrypted calls',
      loadError: 'Could not load the setting for encrypted calls.',
      row: (allowed, onChanged) => SettingsToggleRow(
        label: allowEncryptedCallsLabel,
        description: _effect(
          isAllowed: allowed,
          available: available,
          transcripts: transcripts,
        ),
        value: allowed,
        onChanged: onChanged,
        semanticLabel: allowEncryptedCallsLabel,
      ),
    );
  }
}

/// What the switch as it stands means for new calls.
String _effect({
  required bool isAllowed,
  required EncryptedCallsAvailable? available,
  required CallTranscriptionMode? transcripts,
}) {
  if (!isAllowed) return 'The server can hear every new call.';
  if (available == EncryptedCallsAvailable.direct) {
    return 'In direct and group calls, not in voice channels yet.';
  }
  return transcripts == CallTranscriptionMode.always
      ? 'New voice channels start normal, because calls are transcribed.'
      : 'New voice channels start encrypted.';
}
