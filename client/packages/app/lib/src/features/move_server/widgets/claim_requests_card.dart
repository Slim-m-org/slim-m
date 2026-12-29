// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// For administrators: members who say that a copied account was theirs.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/avatar_subject.dart';
import '../../../format.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../auth/widgets/reauth_sheet.dart';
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

  Future<List<String>> _send(
    ProviderContainer container,
    api.ClaimRequest request, {
    required bool accept,
    String? password,
  }) => container
      .read(claimRequestActionsProvider)
      .answer(request.id, accept: accept, password: password);

  /// Marks [id] busy while [action] runs, and says what is left after a yes.
  Future<void> _run(
    String id,
    Future<List<String>> Function() action, {
    required String whatFailed,
    String member = '',
  }) async {
    if (_busy != null) return;
    setState(() {
      _busy = id;
      _left = null;
    });
    var held = const <String>[];
    await guard(
      whatFailed: whatFailed,
      action: () async => held = await action(),
    );
    if (!mounted) return;
    setState(() {
      _busy = null;
      _tellLeft(member, held);
    });
  }

  void _tellLeft(String member, List<String> held) {
    if (held.isNotEmpty) _left = 'Still to give $member: ${held.join(', ')}.';
  }

  Future<void> _no(api.ClaimRequest request) {
    final container = ProviderScope.containerOf(context, listen: false);
    return _run(
      request.id,
      () => _send(container, request, accept: false),
      whatFailed: 'answer @${api.notForLog(request.memberUsername)}',
    );
  }

  /// A yes cannot be taken back, so it is said again next to what it gives away.
  Future<void> _yes(api.ClaimedPerson person, api.ClaimRequest request) async {
    if (_busy != null) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final member = '@${request.memberUsername}';
    final title = 'Was $member really ${_named(person)}?';
    final message = _whatAYesGives(person, member);
    if (request.needs == api.ClaimRequestNeeds.password) {
      return _yesWithPassword(container, request, title, message);
    }
    final sure = await confirmChoice(
      context,
      title: title,
      message: message,
      confirmLabel: 'Yes, that is them',
    );
    if (!sure || !mounted) return;
    await _run(
      request.id,
      () => _send(container, request, accept: true),
      whatFailed: 'answer @${api.notForLog(request.memberUsername)}',
      member: member,
    );
  }

  /// The only administrator has nobody else to ask.
  Future<void> _yesWithPassword(
    ProviderContainer container,
    api.ClaimRequest request,
    String title,
    String message,
  ) async {
    const what = 'answer your own request';
    var held = const <String>[];
    await showReauthSheet(
      context,
      title: title,
      description: message,
      submitLabel: 'Yes, that was me',
      onSubmit: (password, _) async {
        try {
          held = await _send(
            container,
            request,
            accept: true,
            password: password,
          );
          return null;
        } on api.ApiException catch (e, stack) {
          api.reportFailure(api.LogTag.ui, what, e, stack);
          return reauthFailure(e, what);
        }
      },
    );
    if (mounted) setState(() => _tellLeft('@${request.memberUsername}', held));
  }

  Future<void> _more(
    String id,
    Future<void> Function(WaitingClaimRequests list) load,
  ) {
    final list = ref.read(waitingClaimRequestsProvider.notifier);
    return _run(id, whatFailed: 'load more requests', () async {
      await load(list);
      return const [];
    });
  }

  Widget _moreButton(
    String id,
    String label,
    Future<void> Function(WaitingClaimRequests list) load,
  ) => SettingsCardBlock(
    children: [
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: AppButton(
          label: label,
          size: AppButtonSize.sm,
          busy: _busy == id,
          onPressed: () => unawaited(_more(id, load)),
        ),
      ),
    ],
  );

  List<Widget> _personRows(api.ClaimedPerson person) => [
    if (person.waiting > 1)
      SettingsInfoLine(
        '${countOf(person.waiting, 'member asks', 'members ask')} for '
        '${_named(person)}. Only one can be them.',
      ),
    for (final request in person.requests.items)
      _RequestRow(
        key: ValueKey(request.id),
        person: person,
        request: request,
        busy: _busy == request.id,
        onNo: () => unawaited(_no(request)),
        onYes: () => unawaited(_yes(person, request)),
      ),
    if (person.requests.next != null)
      _moreButton(
        person.id,
        'More who ask for ${person.name}',
        (list) => list.loadMoreMembers(person),
      ),
  ];

  @override
  Widget build(BuildContext context) {
    final waiting = ref.watch(waitingClaimRequestsProvider);
    final people = waiting.valueOrNull?.items ?? const [];
    final failed = waiting.hasError && !waiting.hasValue;
    final error = actionError;
    if (people.isEmpty && !failed && error == null && _left == null) {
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
        for (final person in people) ..._personRows(person),
        if (waiting.valueOrNull?.next != null)
          _moreButton('people', 'More people', (list) => list.loadMorePeople()),
        if (people.isNotEmpty)
          const SettingsInfoLine(
            'Not sure? Ask them something only that person knows.',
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

/// Both names from there: several people can share the shown one.
String _named(api.ClaimedPerson person) =>
    switch (nameBeforeOrigin(person.username)) {
      final name? when name != person.name => '${person.name} ($name)',
      _ => person.name,
    };

String _whatAYesGives(api.ClaimedPerson person, String member) {
  final origin = originOfUsername(person.username);
  final roles = origin == api.ImportOrigin.discord ? ' and roles' : '';
  return '$member gets ${countOf(person.messages, 'message', 'messages')} from '
      '${origin.label} and can delete them for good. They also get into the '
      'private channels ${person.name} was in$roles. This cannot be undone.';
}

class _RequestRow extends StatelessWidget {
  const _RequestRow({
    super.key,
    required this.person,
    required this.request,
    required this.busy,
    required this.onNo,
    required this.onYes,
  });

  final api.ClaimedPerson person;
  final api.ClaimRequest request;
  final bool busy;
  final VoidCallback onNo;
  final VoidCallback onYes;

  @override
  Widget build(BuildContext context) {
    // Anybody can take any display name, so the question goes by the username.
    final member = '@${request.memberUsername}';
    final needsAnother =
        request.needs == api.ClaimRequestNeeds.anotherAdministrator;
    return SettingsDetailRow(
      leading: UserAvatar.known(
        userId: request.memberId,
        name: request.memberName,
        avatarUpdatedAt: request.memberAvatarUpdatedAt,
        subject: AvatarSubject.person,
        size: AppAvatarSize.s32,
      ),
      title: '$member was ${_named(person)}?',
      detail: [
        '${countOf(person.messages, 'message', 'messages')} on '
            '${originOfUsername(person.username).label}.',
        'Called ${request.memberName} here, joined '
            '${formatDay(request.memberSince)}.',
        if (needsAnother) 'This is you. Another administrator has to say yes.',
      ].join('\n'),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          AppButton(
            label: 'No',
            semanticLabel: 'No, $member was not ${person.name}',
            size: AppButtonSize.sm,
            disabled: busy,
            onPressed: onNo,
          ),
          if (!needsAnother)
            AppButton(
              label: 'Yes...',
              semanticLabel: 'Yes, $member was ${person.name}',
              variant: AppButtonVariant.primary,
              size: AppButtonSize.sm,
              busy: busy,
              onPressed: onYes,
            ),
        ],
      ),
      stackTrailingWhenNarrow: true,
      stackBelowWidth: 420,
    );
  }
}
