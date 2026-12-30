// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who is in a private thread, in its settings. Whoever manages channels takes
/// people out; the others leave, and bring in somebody where they may.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show Channel;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/person_name.dart';
import '../../../providers/providers.dart';
import '../../../routing/close_screen.dart';
import '../../../routing/routes.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/providers/member_presence.dart';
import '../../members/widgets/member_picker.dart';
import '../../members/widgets/user_avatar.dart';
import '../../settings/widgets/settings_entity_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/channel_by_id_provider.dart';
import '../providers/thread_care.dart';
import 'leave_thread.dart';

class ThreadPeopleSection extends ConsumerStatefulWidget {
  const ThreadPeopleSection({
    super.key,
    required this.thread,
    required this.canManage,
    required this.wasOpen,
  });

  final Channel thread;

  /// Whether the person takes out others.
  final bool canManage;

  /// Whether the thread is what stands behind this screen.
  final bool wasOpen;

  @override
  ConsumerState<ThreadPeopleSection> createState() =>
      _ThreadPeopleSectionState();
}

class _ThreadPeopleSectionState extends ConsumerState<ThreadPeopleSection>
    with GuardedActionState<ThreadPeopleSection> {
  bool _isBusy = false;

  String get _threadId => widget.thread.id;

  Future<void> _change(
    String whatFailed,
    Future<void> Function(ThreadCare care) action,
  ) async {
    setState(() => _isBusy = true);
    final care = ref.read(threadCareProvider(_threadId));
    await guard(whatFailed: whatFailed, action: () => action(care));
    if (!mounted) return;
    setState(() => _isBusy = false);
    ref.invalidate(threadPeopleProvider(_threadId));
  }

  Future<void> _add(List<api.ThreadMember> people) async {
    final member = await pickMember(
      context,
      without: {for (final one in people) one.userId},
    );
    if (member == null || !mounted) return;
    await _change(
      'add ${api.notForLog(member.displayName)}',
      (care) => care.add(member.id),
    );
  }

  Future<void> _leave() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final router = GoRouter.of(context);
    if (!await confirmLeavingThread(context, widget.thread) || !mounted) return;
    setState(() => _isBusy = true);
    final failure = await leaveThread(
      container,
      router,
      widget.thread,
      wasOpen: widget.wasOpen,
    );
    if (!mounted) return;
    if (failure == null) return closeScreen(context, Routes.channels);
    setState(() => _isBusy = false);
    setActionError(failure);
  }

  Widget _row(String userId, api.UserProfile? member) {
    final name =
        member?.displayName ??
        watchPersonName(ref, userId, unanswered: 'Someone who left');
    return SettingsEntityRow(
      dense: true,
      leading: UserAvatar(userId: userId, name: name, size: AppAvatarSize.s28),
      headline: name,
      actions: [
        if (widget.canManage)
          AppIconButton(
            icon: AppIcons.dismiss,
            semanticLabel: 'Remove $name from the thread',
            tooltip: 'Remove from the thread',
            onPressed: _isBusy
                ? null
                : () => _change(
                    'remove ${api.notForLog(name)}',
                    (care) => care.remove(userId),
                  ),
          ),
      ],
    );
  }

  Widget _buttons(List<api.ThreadMember> listed) {
    final mayAdd =
        widget.canManage ||
        (ref.watch(threadLockProvider(_threadId)).valueOrNull?.mayInvite ??
            false);
    final me = ref.watch(sessionProvider).tokens?.userId;
    final mayLeave = !widget.canManage && listed.any((one) => one.userId == me);
    return Wrap(
      spacing: AppSpacing.s8,
      runSpacing: AppSpacing.s8,
      children: [
        if (mayAdd)
          AppButton(
            label: 'Add someone...',
            icon: AppIcons.add,
            size: AppButtonSize.sm,
            disabled: _isBusy,
            onPressed: () => _add(listed),
          ),
        if (mayLeave)
          AppButton(
            label: 'Leave thread...',
            variant: AppButtonVariant.danger,
            size: AppButtonSize.sm,
            disabled: _isBusy,
            onPressed: () => unawaited(_leave()),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final people = ref.watch(threadPeopleProvider(_threadId));
    final known = {
      for (final one
          in ref.watch(membersProvider).valueOrNull ??
              const <api.UserProfile>[])
        one.id: one,
    };
    final listed = people.valueOrNull;
    return SettingsSectionCard(
      title: 'People',
      children: [
        SettingsCardBlock(
          children: [_WhoSees(parentId: widget.thread.privateUnder!)],
        ),
        if (listed == null)
          SettingsCardBlock(
            children: [
              AppAsyncView<List<api.ThreadMember>>(
                value: AppAsyncState(data: listed, error: people.error),
                errorMessage: 'Could not load who is in the thread.',
                onRetry: () => ref.invalidate(threadPeopleProvider(_threadId)),
                emptyMessage: '',
                isEmpty: (_) => false,
                data: (_, _) => const SizedBox.shrink(),
              ),
            ],
          )
        else ...[
          for (final one in listed) _row(one.userId, known[one.userId]),
          SettingsCardBlock(
            children: [
              if (actionError case final error?)
                AppErrorState(message: error, onDismiss: clearActionError),
              Align(alignment: Alignment.centerLeft, child: _buttons(listed)),
            ],
          ),
        ],
      ],
    );
  }
}

/// Who sees a private thread, where another channel has its permissions.
class _WhoSees extends ConsumerWidget {
  const _WhoSees({required this.parentId});

  final String parentId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final parent = ref.watch(channelByIdProvider(parentId)).valueOrNull;
    return Text(
      'Only these people and channel managers see the thread.'
      '${parent == null ? '' : ' It belongs to #${parent.name} and follows its permissions.'}',
      style: AppText.caption.copyWith(
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      ),
    );
  }
}
