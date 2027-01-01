// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people of a copied server: roles that wait for a hand to give them,
/// and whether those without an account go by their names.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../format.dart';
import '../../../providers/admin_providers.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/providers/member_presence.dart' show membersProvider;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';

/// Members who claimed their account and the roles they had on Discord that
/// hold power over others.
class MoveServerHeldBack extends ConsumerStatefulWidget {
  const MoveServerHeldBack(this.overview, {super.key});

  final api.DiscordImportOverview overview;

  @override
  ConsumerState<MoveServerHeldBack> createState() => _MoveServerHeldBackState();
}

class _MoveServerHeldBackState extends ConsumerState<MoveServerHeldBack>
    with GuardedActionState<MoveServerHeldBack> {
  bool _busy = false;

  /// How many roles the last answer gave back, once none is left.
  int _given = 0;

  /// Gives exactly what the question named, also when the list changes while
  /// it is open.
  Future<void> _giveAll(List<_HeldBackRow> rows) async {
    final container = ProviderScope.containerOf(context, listen: false);
    // By name: two roles called alike read as one here.
    final holders = <String, Set<String>>{};
    for (final row in rows) {
      holders.putIfAbsent(row.role.name, () => {}).add(row.member.id);
    }
    final confirmed = await confirmChoice(
      context,
      title: 'Give these roles back to all?',
      message:
          '${[for (final MapEntry(:key, :value) in holders.entries) '$key to ${countOf(value.length, 'member', 'members')}'].join(', ')}. '
          'They had these roles on Discord, which hold power over others.',
      confirmLabel: 'Give back to all',
    );
    if (!confirmed || !mounted) return;
    clearActionError();
    setState(() => _busy = true);
    final (:given, :failure) = await container
        .read(moveServerActionsProvider)
        .giveRoles([
          for (final row in rows) (userId: row.member.id, roleId: row.role.id),
        ]);
    container.invalidate(membersProvider);
    if (!mounted) return;
    setState(() => _busy = false);
    if (failure == null) return setState(() => _given = given);
    setActionError(
      given == 0
          ? describeApiFailure('give the roles', failure)
          : 'Gave $given of ${rows.length}. The others are still listed.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final members = {
      for (final member
          in ref.watch(membersProvider).valueOrNull ??
              const <api.UserProfile>[])
        member.id: member,
    };
    final roles = {
      for (final role
          in ref.watch(rolesProvider).valueOrNull ?? const <api.Role>[])
        role.id: role,
    };
    final rows = [
      for (final MapEntry(key: userId, value: roleIds)
          in widget.overview.heldBack.entries)
        for (final roleId in roleIds)
          if ((members[userId], roles[roleId]) case (
            final member?,
            final role?,
          ))
            _HeldBackRow(
              key: ValueKey((userId, roleId)),
              member: member,
              role: role,
            ),
    ];
    if (rows.isEmpty) {
      if (_given == 0) return const SizedBox.shrink();
      return SettingsSectionCard(
        title: 'Roles held back',
        children: [
          SettingsInfoLine('${countOf(_given, 'role', 'roles')} given back.'),
        ],
      );
    }
    return SettingsSectionCard(
      title: 'Roles held back',
      description: 'They hold power over other people, so you give them.',
      children: [
        if (rows.length > 1 || _busy)
          SettingsDetailRow(
            title: 'All at once, or one by one below',
            stackTrailingWhenNarrow: true,
            stackBelowWidth: 340,
            trailing: AppButton(
              label: 'Give back to all',
              size: AppButtonSize.sm,
              busy: _busy,
              onPressed: () => unawaited(_giveAll(rows)),
            ),
          ),
        if (actionError case final error?)
          SettingsCardBlock(
            children: [
              AppErrorState(message: error, onDismiss: clearActionError),
            ],
          ),
        ...rows,
      ],
    );
  }
}

class _HeldBackRow extends ConsumerStatefulWidget {
  const _HeldBackRow({super.key, required this.member, required this.role});

  final api.UserProfile member;
  final api.Role role;

  @override
  ConsumerState<_HeldBackRow> createState() => _HeldBackRowState();
}

class _HeldBackRowState extends ConsumerState<_HeldBackRow>
    with GuardedActionState<_HeldBackRow> {
  bool _busy = false;

  Future<void> _give() async {
    final container = ProviderScope.containerOf(context, listen: false);
    final (member, role) = (widget.member, widget.role);
    final confirmed = await confirmChoice(
      context,
      title: 'Give ${role.name} to ${member.displayName}?',
      message: 'They had this role on Discord. It holds power over others.',
      confirmLabel: 'Give role',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    await guard(
      whatFailed: 'give the role',
      action: () async {
        await container
            .read(moveServerActionsProvider)
            .giveRole(userId: member.id, roleId: role.id);
        container.invalidate(membersProvider);
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => SettingsDetailRow(
    icon: AppIcons.shield,
    title: widget.member.displayName,
    detail: widget.role.name,
    error: actionError,
    onErrorDismiss: clearActionError,
    trailing: AppButton(
      label: 'Give role',
      semanticLabel: 'Give ${widget.role.name} to ${widget.member.displayName}',
      size: AppButtonSize.sm,
      busy: _busy,
      onPressed: () => unawaited(_give()),
    ),
  );
}

/// The names and pictures of copied people who have no account here.
class MoveServerNames extends ConsumerStatefulWidget {
  const MoveServerNames({super.key, required this.shown, required this.origin});

  final api.ImportOrigin origin;
  final bool shown;

  @override
  ConsumerState<MoveServerNames> createState() => _MoveServerNamesState();
}

class _MoveServerNamesState extends ConsumerState<MoveServerNames>
    with GuardedActionState<MoveServerNames> {
  bool? _wanted;

  @override
  void didUpdateWidget(MoveServerNames old) {
    super.didUpdateWidget(old);
    if (widget.shown == _wanted) _wanted = null;
  }

  Future<void> _set(bool shown) async {
    setState(() => _wanted = shown);
    final container = ProviderScope.containerOf(context, listen: false);
    final ok = await guard(
      whatFailed: 'change the names',
      action: () => container.read(moveServerActionsProvider).showNames(shown),
    );
    if (!ok && mounted) setState(() => _wanted = null);
  }

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: 'People who have not joined',
    children: [
      SettingsToggleRow(
        label: 'Show their names',
        semanticLabel: 'Show names of people who have not joined',
        description: widget.origin.told(
          'Off shows them as Discord member, without a picture.',
        ),
        value: _wanted ?? widget.shown,
        onChanged: _wanted == null ? (on) => unawaited(_set(on)) : null,
      ),
      if (actionError case final error?)
        SettingsCardBlock(
          children: [
            AppErrorState(message: error, onDismiss: clearActionError),
          ],
        ),
    ],
  );
}
