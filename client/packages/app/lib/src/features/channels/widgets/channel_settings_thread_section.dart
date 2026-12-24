// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A private thread's own two switches in its settings: whether it is locked
/// and who may bring in others. Both save on tap.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/optimistic_setting_state.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_save_feedback.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/thread_care.dart';

class ChannelThreadSection extends ConsumerStatefulWidget {
  const ChannelThreadSection({super.key, required this.threadId});

  final String threadId;

  @override
  ConsumerState<ChannelThreadSection> createState() =>
      _ChannelThreadSectionState();
}

class _ChannelThreadSectionState extends ConsumerState<ChannelThreadSection>
    with
        GuardedActionState<ChannelThreadSection>,
        OptimisticSettingState<ChannelThreadSection, ThreadLock> {
  Future<void> _set(ThreadLock next) => saveOptimistic(
    next,
    whatFailed: 'change the thread',
    action: () => ref.read(threadCareProvider(widget.threadId)).setLock(next),
    refresh: threadLockProvider(widget.threadId),
  );

  @override
  Widget build(BuildContext context) {
    final provider = threadLockProvider(widget.threadId);
    ref.listen(provider, (_, next) => retireOptimistic(next));
    final stored = ref.watch(provider);
    if (stored.hasError && !stored.hasValue) {
      return SettingsCardBlock(
        children: [
          AppErrorState(
            message: 'Could not load whether the thread is locked.',
            onRetry: () => ref.invalidate(provider),
          ),
        ],
      );
    }
    final now = shown(stored.valueOrNull, const ThreadLock(locked: false));
    final isReady = stored.hasValue && !saving;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsToggleRow(
          label: 'Locked',
          description: 'Only channel managers can write.',
          value: now.locked,
          onChanged: !isReady
              ? null
              : (locked) =>
                    _set(ThreadLock(locked: locked, invitable: now.invitable)),
          semanticLabel: 'Locked',
        ),
        SettingsToggleRow(
          label: 'Members can add people',
          description:
              'Otherwise only channel managers and whoever started it.',
          value: now.invitable ?? true,
          onChanged: !isReady
              ? null
              : (invitable) =>
                    _set(ThreadLock(locked: now.locked, invitable: invitable)),
          semanticLabel: 'Members can add people',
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
