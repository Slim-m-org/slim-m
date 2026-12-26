// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// For administrators: members who say that a copied account was theirs.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/widgets/user_avatar.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/claim_requests.dart';
import '../providers/move_server_words.dart';

class ClaimRequestsCard extends ConsumerStatefulWidget {
  const ClaimRequestsCard({super.key});

  @override
  ConsumerState<ClaimRequestsCard> createState() => _ClaimRequestsCardState();
}

class _ClaimRequestsCardState extends ConsumerState<ClaimRequestsCard>
    with GuardedActionState<ClaimRequestsCard> {
  /// The request that is being answered.
  String? _busy;

  /// What an administrator still has to give after a yes.
  String? _left;

  Future<void> _answer(api.ClaimRequest request, {required bool accept}) async {
    if (_busy != null) return;
    setState(() {
      _busy = request.id;
      _left = null;
    });
    final container = ProviderScope.containerOf(context, listen: false);
    var held = const <String>[];
    await guard(
      whatFailed: 'answer ${request.memberName}',
      action: () async => held = await container
          .read(claimRequestActionsProvider)
          .answer(request.id, accept: accept),
    );
    if (!mounted) return;
    setState(() {
      _busy = null;
      if (held.isNotEmpty) {
        _left = 'Still to give ${request.memberName}: ${held.join(', ')}.';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final waiting = ref.watch(waitingClaimRequestsProvider);
    final requests = waiting.valueOrNull ?? const [];
    final failed = waiting.hasError && !waiting.hasValue;
    final error = actionError;
    if (requests.isEmpty && !failed && error == null && _left == null) {
      return const SizedBox.shrink();
    }
    return SettingsSectionCard(
      title: 'Old messages',
      description: 'Members who say a copied account was theirs.',
      children: [
        if (failed)
          SettingsCardBlock(
            children: [
              AppErrorState(
                message: 'Could not load the requests.',
                onRetry: () => ref.invalidate(waitingClaimRequestsProvider),
              ),
            ],
          ),
        for (final request in requests)
          _RequestRow(
            key: ValueKey(request.id),
            request: request,
            rivals: requests
                .where((other) => other.personId == request.personId)
                .length,
            busy: _busy == request.id,
            onAnswer: (accept) => unawaited(_answer(request, accept: accept)),
          ),
        if (requests.isNotEmpty)
          const SettingsInfoLine(
            'A yes makes the messages theirs for good. Ask them something '
            'only that person knows if you are not sure.',
          ),
        if (_left case final left?) SettingsInfoLine(left),
        if (error != null)
          SettingsCardBlock(
            children: [
              AppErrorState(message: error, onDismiss: clearActionError),
            ],
          ),
      ],
    );
  }
}

class _RequestRow extends StatelessWidget {
  const _RequestRow({
    super.key,
    required this.request,
    required this.rivals,
    required this.busy,
    required this.onAnswer,
  });

  final api.ClaimRequest request;

  /// How many ask for the same person, this one included.
  final int rivals;
  final bool busy;
  final ValueChanged<bool> onAnswer;

  @override
  Widget build(BuildContext context) {
    final member = request.memberName;
    final person = request.personName;
    final origin = originOfUsername(request.personUsername).label;
    return SettingsDetailRow(
      leading: UserAvatar.known(
        userId: request.memberId,
        name: member,
        avatarUpdatedAt: request.memberAvatarUpdatedAt,
        size: AppAvatarSize.s32,
      ),
      title: '$member was $person?',
      detail: [
        '$person wrote ${countOf(request.messages, 'message', 'messages')} on '
            '$origin.',
        '$member (@${request.memberUsername}) is a member since '
            '${formatDay(request.memberSince)}.',
        if (rivals > 1) '$rivals members ask for $person.',
      ].join('\n'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          AppButton(
            label: 'No',
            semanticLabel: 'No, $member was not $person',
            size: AppButtonSize.sm,
            disabled: busy,
            onPressed: () => onAnswer(false),
          ),
          AppButton(
            label: 'Yes',
            semanticLabel: 'Yes, $member was $person',
            variant: AppButtonVariant.primary,
            size: AppButtonSize.sm,
            busy: busy,
            onPressed: () => onAnswer(true),
          ),
        ],
      ),
      stackTrailingWhenNarrow: true,
      stackBelowWidth: 420,
    );
  }
}
