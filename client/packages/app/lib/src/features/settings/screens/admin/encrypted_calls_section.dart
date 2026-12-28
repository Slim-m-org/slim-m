// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether the Space allows encrypted calls, on its Voice pane, and what new voice channels start with.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../../widgets/optimistic_setting_state.dart';
import '../../../../widgets/run_guarded.dart';
import '../../providers/settings_actions.dart';
import '../../providers/space_settings.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_toggle_row.dart';

const allowEncryptedCallsLabel = 'Allow encrypted calls';

/// Empty where the server has no encrypted calls.
class EncryptedCallsSection extends ConsumerStatefulWidget {
  const EncryptedCallsSection({super.key});

  @override
  ConsumerState<EncryptedCallsSection> createState() =>
      _EncryptedCallsSectionState();
}

class _EncryptedCallsSectionState extends ConsumerState<EncryptedCallsSection>
    with
        GuardedActionState<EncryptedCallsSection>,
        OptimisticSettingState<EncryptedCallsSection, bool> {
  Future<void> _set(bool allowed) => saveOptimistic(
    allowed,
    whatFailed: 'change encrypted calls',
    action: () =>
        ref.read(settingsActionsProvider).setSpaceEncryptedCalls(allowed),
    refresh: spaceEncryptedCallsProvider,
  );

  /// Where they are encrypted, or what a new channel starts with.
  String _scope(EncryptedCallsAvailable available, bool allowed) {
    if (!allowed) return 'Every call is a normal one. Members can see that.';
    if (available == EncryptedCallsAvailable.direct) {
      return 'For direct and group calls, not for voice channels yet.';
    }
    final transcripts = ref.watch(
      spaceSettingsProvider.select((s) => s.valueOrNull?.callTranscription),
    );
    return transcripts == CallTranscriptionMode.always
        ? 'New voice channels start normal, because calls are transcribed.'
        : 'New voice channels start encrypted. Change it in the channel.';
  }

  @override
  Widget build(BuildContext context) {
    final served = ref.watch(spaceEncryptedCallsProvider);
    ref.listen(
      spaceEncryptedCallsProvider,
      (_, next) => retireOptimistic(next),
    );
    final calls = served.valueOrNull;
    if (calls == null && !served.hasError) return const SizedBox.shrink();
    final allowed = optimistic ?? calls?.isAllowed;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: 'Encrypted calls',
          description: 'Only the people in such a call can hear it.',
          children: [
            if (calls != null && allowed != null) ...[
              SettingsToggleRow(
                label: allowEncryptedCallsLabel,
                description: 'When off, the server can hear every new call.',
                value: allowed,
                onChanged: saving ? null : _set,
                semanticLabel: allowEncryptedCallsLabel,
              ),
              SettingsSubRow(label: _scope(calls.available, allowed)),
            ] else
              LoadErrorBlock(
                message: 'Could not load this setting.',
                onRetry: () => ref.invalidate(spaceEncryptedCallsProvider),
              ),
          ],
        ),
        SettingsSaveFeedback(
          tick: successTick,
          error: actionError,
          onDismissError: clearActionError,
        ),
      ],
    );
  }
}
