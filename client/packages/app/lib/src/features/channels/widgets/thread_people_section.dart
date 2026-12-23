// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who is in a private thread, in its settings: everybody with a way out, and
/// a button that brings in somebody else.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../../members/providers/member_presence.dart';
import '../../members/widgets/member_picker.dart';
import '../../members/widgets/user_avatar.dart';
import '../../settings/widgets/settings_entity_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/channel_by_id_provider.dart';
import '../providers/thread_care.dart';

class ThreadPeopleSection extends ConsumerStatefulWidget {
  const ThreadPeopleSection({
    super.key,
    required this.threadId,
    required this.parentId,
  });

  final String threadId;

  /// The channel whose permissions its people have in it.
  final String parentId;

  @override
  ConsumerState<ThreadPeopleSection> createState() =>
      _ThreadPeopleSectionState();
}

class _ThreadPeopleSectionState extends ConsumerState<ThreadPeopleSection>
    with GuardedActionState<ThreadPeopleSection> {
  bool _isBusy = false;

  Future<void> _change(
    String whatFailed,
    Future<void> Function(ThreadCare care) action,
  ) async {
    setState(() => _isBusy = true);
    final care = ref.read(threadCareProvider(widget.threadId));
    await guard(whatFailed: whatFailed, action: () => action(care));
    if (!mounted) return;
    setState(() => _isBusy = false);
    ref.invalidate(threadPeopleProvider(widget.threadId));
  }

  Future<void> _add(List<api.ThreadMember> people) async {
    final member = await pickMember(
      context,
      without: {for (final one in people) one.userId},
    );
    if (member == null || !mounted) return;
    await _change('add ${member.displayName}', (care) => care.add(member.id));
  }

  Widget _row(String userId, api.UserProfile? member) {
    final name = member?.displayName ?? 'Someone who left';
    return SettingsEntityRow(
      dense: true,
      leading: UserAvatar(userId: userId, name: name, size: AppAvatarSize.s28),
      headline: name,
      actions: [
        AppIconButton(
          icon: AppIcons.dismiss,
          semanticLabel: 'Remove $name from the thread',
          tooltip: 'Remove from the thread',
          onPressed: _isBusy
              ? null
              : () => _change('remove $name', (care) => care.remove(userId)),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final people = ref.watch(threadPeopleProvider(widget.threadId));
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
        SettingsCardBlock(children: [_WhoSees(parentId: widget.parentId)]),
        if (listed == null)
          SettingsCardBlock(
            children: [
              AppAsyncView<List<api.ThreadMember>>(
                value: AppAsyncState(data: listed, error: people.error),
                errorMessage: 'Could not load who is in the thread.',
                onRetry: () =>
                    ref.invalidate(threadPeopleProvider(widget.threadId)),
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
              Align(
                alignment: Alignment.centerLeft,
                child: AppButton(
                  label: 'Add someone...',
                  icon: AppIcons.add,
                  size: AppButtonSize.sm,
                  disabled: _isBusy,
                  onPressed: () => _add(listed),
                ),
              ),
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
