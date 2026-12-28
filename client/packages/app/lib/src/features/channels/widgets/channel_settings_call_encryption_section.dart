// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Channel settings' Encrypted calls row: on or off, what is given up for it, and why it may not be on.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' hide Channel;

import '../../../widgets/optimistic_setting_state.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_save_feedback.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/channel_actions.dart';
import '../providers/channel_call_encryption.dart';

const encryptedCallsLabel = 'Encrypted calls';
const encryptedCallsSemanticLabel = 'Encrypt the calls in this channel';

/// What an encrypted channel does without, until bots and browsers can take part.
const encryptedCallsGiveUp = 'No bots, captions, transcripts or browsers.';
const encryptedCallsForbidden = 'This Space does not allow encrypted calls.';
const encryptedCallsNextCall = 'Changes start with the next call.';

/// Empty where the server has no encrypted voice channels.
class ChannelCallEncryptionSection extends ConsumerStatefulWidget {
  const ChannelCallEncryptionSection({super.key, required this.channelId});

  final String channelId;

  @override
  ConsumerState<ChannelCallEncryptionSection> createState() =>
      _ChannelCallEncryptionSectionState();
}

class _ChannelCallEncryptionSectionState
    extends ConsumerState<ChannelCallEncryptionSection>
    with
        GuardedActionState<ChannelCallEncryptionSection>,
        OptimisticSettingState<ChannelCallEncryptionSection, bool> {
  Future<void> _set(bool on) => saveOptimistic(
    on,
    whatFailed: 'change encrypted calls',
    action: () async {
      await ref
          .read(channelActionsProvider)
          .update(widget.channelId, ChannelUpdate(callEncrypted: on));
    },
    refresh: channelCallEncryptionProvider(widget.channelId),
  );

  @override
  Widget build(BuildContext context) {
    final provider = channelCallEncryptionProvider(widget.channelId);
    ref.listen(provider, (_, next) => retireOptimistic(next));
    final stored = ref.watch(provider).valueOrNull;
    if (stored == null) return const SizedBox.shrink();
    final isOn = shown(stored.isOn, false);
    final canSet = !saving && (isOn || !stored.isForbidden);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsToggleRow(
          label: encryptedCallsLabel,
          description: stored.isForbidden
              ? encryptedCallsForbidden
              : stored.isRunning
              ? '$encryptedCallsGiveUp $encryptedCallsNextCall'
              : encryptedCallsGiveUp,
          value: isOn,
          onChanged: canSet ? _set : null,
          semanticLabel: encryptedCallsSemanticLabel,
        ),
        SettingsSaveFeedback(
          inCard: true,
          tick: successTick,
          error: actionError,
          onDismissError: clearActionError,
        ),
      ],
    );
  }
}
