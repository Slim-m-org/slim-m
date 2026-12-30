// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Channel settings' message retention: this channel's own window over the
/// Space's (`/channels/{id}/retention`), for someone who manages the Space,
/// since keeping a channel forever is an exemption from the Space's policy.
/// A shorter window says how many messages go and asks first, like the
/// Space's own control in `admin/performance_screen.dart`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/load_error_block.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../../settings/widgets/settings_save_feedback.dart';
import '../providers/channel_actions.dart';
import '../../settings/screens/admin/performance_screen.dart'
    show retentionConfirmMessage, retentionDeletesHistory;
import '../../../providers/live_events.dart';

/// The channel's own window and the Space's, refetched each time settings open.
final channelRetentionProvider = FutureProvider.autoDispose
    .family<api.ChannelRetention, String>(
      (ref, channelId) => rereadFailedOnLive(
        ref,
      ).watch(channelActionsProvider).retention(channelId),
    );

const _dayChoices = [30, 90, 365];

/// Keep forever, then the windows from shortest, with the Space's own among them.
List<int> _choices(api.ChannelRetention current) {
  final days = {..._dayChoices, if (current.spaceDays > 0) current.spaceDays};
  return [0, ...days.toList()..sort()];
}

String _window(int days) => days <= 0 ? 'Keep forever' : '$days days';

class ChannelRetentionRow extends ConsumerStatefulWidget {
  const ChannelRetentionRow({super.key, required this.channelId});

  final String channelId;

  @override
  ConsumerState<ChannelRetentionRow> createState() =>
      _ChannelRetentionRowState();
}

class _ChannelRetentionRowState extends ConsumerState<ChannelRetentionRow>
    with GuardedActionState<ChannelRetentionRow> {
  bool _saving = false;

  Future<void> _choose(int choice, api.ChannelRetention current) async {
    // Picking the Space's own window clears this channel's, so it keeps following.
    final own = choice == _spaceChoice(current) ? null : choice;
    if (own == current.days) return;
    final from = current.days ?? current.spaceDays;
    final to = own ?? current.spaceDays;
    final container = ProviderScope.containerOf(context, listen: false);
    final actions = container.read(channelActionsProvider);
    if (retentionDeletesHistory(from: from, to: to)) {
      int? count;
      try {
        count = await actions.previewRetention(widget.channelId, to);
      } on api.ApiException catch (error, stack) {
        api.reportFailure(
          api.LogTag.data,
          'preview the message retention change',
          error,
          stack,
        );
        count = null;
      }
      if (!mounted) return;
      final confirmed = await confirmDangerousAction(
        context,
        title: 'Delete messages older than $to days?',
        message: retentionConfirmMessage(to, count),
        confirmLabel: count == 0 ? 'Set to $to days' : 'Delete old messages',
      );
      if (!confirmed || !mounted) return;
    }
    setState(() => _saving = true);
    await guard(
      whatFailed: 'change this channel\'s retention',
      action: () async {
        await actions.setRetention(widget.channelId, own);
        container.invalidate(channelRetentionProvider(widget.channelId));
      },
    );
    if (mounted) setState(() => _saving = false);
  }

  static int _spaceChoice(api.ChannelRetention current) =>
      current.spaceDays <= 0 ? 0 : current.spaceDays;

  @override
  Widget build(BuildContext context) {
    final retention = ref.watch(channelRetentionProvider(widget.channelId));
    final current = retention.valueOrNull;
    if (current == null) {
      return retention.hasError && !retention.isLoading
          ? LoadErrorBlock(
              message: 'Could not load this channel\'s message retention.',
              onRetry: () =>
                  ref.invalidate(channelRetentionProvider(widget.channelId)),
            )
          : const Padding(
              padding: EdgeInsets.all(AppSpacing.s16),
              child: Center(child: AppSpinner()),
            );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSelectRow<int>(
          label: 'Message retention',
          sheetTitle: 'Message retention',
          description: 'How long this channel and its threads keep messages.',
          value: current.days ?? _spaceChoice(current),
          choices: [
            for (final days in _choices(current))
              SettingsChoice(
                value: days,
                label: _window(days),
                isDefault: days == _spaceChoice(current),
              ),
          ],
          onChanged: (choice) => _saving ? null : _choose(choice, current),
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
