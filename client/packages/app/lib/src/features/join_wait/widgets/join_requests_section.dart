// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people who wait to be let in, with why, and the two answers.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../permissions.dart';
import '../../../providers/admin_providers.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/load_error_block.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_card_count.dart';
import '../../settings/widgets/settings_empty.dart';
import '../../settings/widgets/settings_entity_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/join_requests.dart';

/// Null when there is nothing to say beyond the list they are in, and never who
/// somebody may be: a family or a school shares devices and addresses.
String? joinReasonSentence(api.JoinReason reason) => switch (reason) {
  api.JoinReason.approval || api.JoinReason.unknown => null,
  api.JoinReason.returning => 'May be somebody who was banned',
  api.JoinReason.link => 'Has not linked an old account yet',
  api.JoinReason.notFound => 'Linked an account that was not in the old place',
  api.JoinReason.email => 'Has not confirmed an email address yet',
};

/// How many stand above the rest of a page before "Show more".
const _firstFew = 5;

/// Nothing for a member who may not let people in.
class JoinRequestsSection extends ConsumerStatefulWidget {
  const JoinRequestsSection({super.key, this.isAlone = true});

  /// False with settings below it: nobody waiting shows nothing, and a crowd
  /// starts with its first few so the settings stay in reach.
  final bool isAlone;

  @override
  ConsumerState<JoinRequestsSection> createState() =>
      _JoinRequestsSectionState();
}

class _JoinRequestsSectionState extends ConsumerState<JoinRequestsSection> {
  bool _isUnfolded = false;

  @override
  Widget build(BuildContext context) {
    final list = ref.watch(joinRequestsProvider);
    final requests = list.valueOrNull;
    if (requests == null && !list.hasError) return const SizedBox.shrink();
    if (!widget.isAlone && (requests?.requests.isEmpty ?? false)) {
      return const SizedBox.shrink();
    }
    final loaded = requests?.requests ?? const <api.JoinRequest>[];
    final isFolded =
        !widget.isAlone && !_isUnfolded && loaded.length > _firstFew;
    return SettingsSectionCard(
      title: 'Waiting to join',
      trailing: requests == null || widget.isAlone || loaded.length <= _firstFew
          ? null
          : SettingsCardCount('${requests.total} people'),
      children: [
        if (requests == null)
          LoadErrorBlock(
            message: 'Could not load who is waiting.',
            onRetry: () => ref.invalidate(joinRequestsProvider),
          )
        else if (requests.requests.isEmpty)
          const SettingsEmptyState(
            icon: AppIcons.members,
            title: 'Nobody is waiting',
            detail: 'People who have to be let in are listed here.',
          )
        else ...[
          for (final request in isFolded ? loaded.take(_firstFew) : loaded)
            _RequestRow(key: ValueKey(request.userId), request: request),
          if (isFolded)
            _ShowMore(onPressed: () => setState(() => _isUnfolded = true))
          else if (requests.next != null)
            const _More(),
        ],
      ],
    );
  }
}

class _ShowMore extends StatelessWidget {
  const _ShowMore({required this.onPressed, this.isBusy = false});

  final VoidCallback onPressed;
  final bool isBusy;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(AppSpacing.s12),
    child: AppButton(label: 'Show more', busy: isBusy, onPressed: onPressed),
  );
}

class _More extends ConsumerStatefulWidget {
  const _More();

  @override
  ConsumerState<_More> createState() => _MoreState();
}

class _MoreState extends ConsumerState<_More> with GuardedActionState<_More> {
  bool _isBusy = false;

  Future<void> _load() async {
    setState(() => _isBusy = true);
    await guard(
      whatFailed: 'load more people',
      action: ref.read(joinRequestsProvider.notifier).loadMore,
    );
    if (mounted) setState(() => _isBusy = false);
  }

  @override
  Widget build(BuildContext context) => switch (actionError) {
    null => _ShowMore(isBusy: _isBusy, onPressed: () => unawaited(_load())),
    final error => Padding(
      padding: const EdgeInsets.all(AppSpacing.s12),
      child: AppErrorState(message: error, onRetry: () => unawaited(_load())),
    ),
  };
}

class _BanAsWell extends StatefulWidget {
  const _BanAsWell({required this.onChanged});

  final ValueChanged<bool> onChanged;

  @override
  State<_BanAsWell> createState() => _BanAsWellState();
}

class _BanAsWellState extends State<_BanAsWell> {
  bool _isOn = false;

  @override
  Widget build(BuildContext context) => SettingsToggleRow(
    label: 'Ban as well',
    description: 'Helps to spot them if they come back.',
    semanticLabel: 'Ban as well',
    inset: 0,
    value: _isOn,
    onChanged: (on) {
      setState(() => _isOn = on);
      widget.onChanged(on);
    },
  );
}

class _RequestRow extends ConsumerStatefulWidget {
  const _RequestRow({super.key, required this.request});

  final api.JoinRequest request;

  @override
  ConsumerState<_RequestRow> createState() => _RequestRowState();
}

class _RequestRowState extends ConsumerState<_RequestRow>
    with GuardedActionState<_RequestRow> {
  bool _isBusy = false;

  String get _name => widget.request.displayName;

  Future<void> _run(String whatFailed, Future<void> Function() action) async {
    setState(() => _isBusy = true);
    await guard(whatFailed: whatFailed, action: action);
    if (mounted) setState(() => _isBusy = false);
  }

  Future<void> _letIn() => _run(
    'let ${api.notForLog(_name)} in',
    () => ref.read(joinRequestsProvider.notifier).letIn(widget.request.userId),
  );

  Future<void> _turnDown({required bool canBan}) async {
    var bans = false;
    final confirmed = await confirmDangerousActionWithField(
      context,
      title: 'Turn down $_name?',
      message: 'This deletes the account.',
      confirmLabel: 'Turn down',
      field: canBan ? _BanAsWell(onChanged: (on) => bans = on) : null,
    );
    if (!confirmed || !mounted) return;
    await _run(
      'turn down ${api.notForLog(_name)}',
      () => ref
          .read(joinRequestsProvider.notifier)
          .turnDown(widget.request.userId, bans: bans),
    );
  }

  @override
  Widget build(BuildContext context) {
    final request = widget.request;
    final canBan = ref
        .watch(myPermissionsProvider)
        .hasPermission(Perm.banMembers);
    return SettingsEntityRow(
      headline: _name,
      details: [
        SettingsEntityDetail(
          [
            '@${request.username}',
            formatRelativeAgeMs(request.since),
            if (request.invitedBy case final by?) 'invited by $by',
            if (request.isTrial) 'trial account',
          ].join(' · '),
        ),
        for (final reason in request.reasons)
          if (joinReasonSentence(reason) case final sentence?)
            SettingsEntityDetail(sentence, wrap: true),
        if (request.powerfulRole case final role?)
          SettingsEntityDetail('Comes in as $role', wrap: true),
        if (!request.canAccept)
          const SettingsEntityDetail(
            'Somebody who may give this role has to let them in',
            wrap: true,
          ),
      ],
      actions: [
        AppButton(
          label: 'Let in',
          semanticLabel: 'Let $_name in',
          variant: AppButtonVariant.primary,
          size: AppButtonSize.sm,
          onPressed: _isBusy || !request.canAccept
              ? null
              : () => unawaited(_letIn()),
        ),
        AppButton(
          label: 'Turn down',
          semanticLabel: 'Turn down $_name',
          variant: AppButtonVariant.secondary,
          size: AppButtonSize.sm,
          onPressed: _isBusy
              ? null
              : () => unawaited(_turnDown(canBan: canBan)),
        ),
      ],
      error: actionError,
      onErrorDismiss: clearActionError,
    );
  }
}
