// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The selected role's Members tab: the people and bots who could be given the
/// role, most recently active first, then every holder in two groups (bots,
/// people) - both grouped the same way regardless of holder kind, since a bot
/// is a full principal like any other (decision 0028). One search narrows all
/// three.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../members/providers/member_presence.dart' show membersProvider;
import '../../../../providers/admin_providers.dart' show roleLadderProvider;
import '../../../../providers/providers.dart';
import '../../../../widgets/run_guarded.dart';
import '../../providers/role_candidates.dart';
import '../../widgets/settings_empty.dart';
import 'role_member_groups.dart';
import 'role_tab_insets.dart';

/// Fewer holders than this need no search to find one among them.
const _searchableHolders = 10;

class RoleMembersTab extends ConsumerStatefulWidget {
  const RoleMembersTab({super.key, required this.role, this.locked = false});

  final api.Role role;

  /// The role is not below the viewer's highest, so its holders are listed without add or remove.
  final bool locked;

  @override
  ConsumerState<RoleMembersTab> createState() => _RoleMembersTabState();
}

class _RoleMembersTabState extends ConsumerState<RoleMembersTab>
    with GuardedActionState<RoleMembersTab> {
  final TextEditingController _search = TextEditingController();

  String get _query => _search.text.trim();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _add(api.UserProfile member) async {
    final ok = await guard(
      whatFailed: 'add ${api.notForLog(member.displayName)}',
      action: () => ref
          .read(apiProvider)
          .assignRole(userId: member.id, roleId: widget.role.id),
    );
    if (!mounted) return;
    if (ok) {
      _search.clear();
      setState(() {});
      ref.invalidate(membersProvider);
    }
  }

  Future<void> _remove(api.UserProfile member) async {
    final ok = await guard(
      whatFailed: 'remove ${api.notForLog(member.displayName)}',
      action: () => ref
          .read(apiProvider)
          .unassignRole(userId: member.id, roleId: widget.role.id),
    );
    if (ok && mounted) ref.invalidate(membersProvider);
  }

  @override
  Widget build(BuildContext context) {
    final members = ref.watch(membersProvider);

    return AppAsyncView<List<api.UserProfile>>(
      value: AppAsyncState(data: members.valueOrNull, error: members.error),
      center: false,
      errorMessage: 'Could not load members.',
      onRetry: () => ref.invalidate(membersProvider),
      data: (context, list) => _groups(context, list),
    );
  }

  Widget _groups(BuildContext context, List<api.UserProfile> list) {
    final role = widget.role;
    final ladder = ref.watch(roleLadderProvider);
    final locked = widget.locked || role.isManagedByBot || role.isBotsRole;
    final activity = locked ? null : ref.watch(memberActivityProvider);
    // Rows wait for their order, so a click never lands on a row that is about to move.
    final ordering =
        activity != null && !activity.hasValue && !activity.hasError;
    final searching = _query.isNotEmpty;
    final holders = [
      for (final m in list)
        // Nobody carries `@everyone` in their own list; they all hold it.
        if ((role.isEveryone || m.roleIds.contains(role.id)) &&
            api.personMatches(_query, m))
          m,
    ];
    final bots = holders.where((m) => m.isBot).toList();
    final people = holders.where((m) => !m.isBot).toList();
    final candidates = locked || ordering
        ? const <api.UserProfile>[]
        : roleCandidates(
            members: list,
            role: role,
            ladder: ladder,
            activity: activity?.valueOrNull ?? const {},
            query: _query,
          );
    bool removable(api.UserProfile m) =>
        !locked && ladder.lockOf(role, member: m, held: true) == null;
    final nothingMatches =
        searching && !ordering && candidates.isEmpty && holders.isEmpty;

    return Column(
      children: [
        if (searching ||
            ordering ||
            candidates.isNotEmpty ||
            holders.length >= _searchableHolders)
          RoleTabSearch(
            controller: _search,
            label: locked ? 'Search members' : 'Search members to add',
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (!searching || candidates.isEmpty) return;
              unawaited(_add(candidates.first));
            },
          ),
        Expanded(
          child: ListView(
            padding: roleTabListPadding(context),
            children: [
              if (actionError case final error?) ...[
                const SizedBox(height: AppSpacing.s12),
                AppErrorState(message: error, onDismiss: clearActionError),
              ],
              if (nothingMatches)
                const SettingsEmptyState(
                  icon: AppIcons.search,
                  title: 'Nobody matches',
                  detail: 'Try another name.',
                ),
              if (ordering || candidates.isNotEmpty)
                RoleCandidatesCard(
                  key: ValueKey('add-$_query'),
                  candidates: ordering ? null : candidates,
                  // Null when it failed: a server without the route must not call everyone silent.
                  activity: activity?.valueOrNull,
                  searching: searching,
                  onAdd: (member) => unawaited(_add(member)),
                ),
              if (bots.isNotEmpty)
                RoleHoldersCard(
                  key: ValueKey('bots-$_query'),
                  title: 'Bots',
                  holders: bots,
                  removable: removable,
                  onRemove: (member) => unawaited(_remove(member)),
                ),
              if (people.isNotEmpty || !searching)
                RoleHoldersCard(
                  key: ValueKey('people-$_query'),
                  title: 'People',
                  holders: people,
                  removable: removable,
                  onRemove: (member) => unawaited(_remove(member)),
                  emptyTitle: 'No people hold this role',
                ),
            ],
          ),
        ),
      ],
    );
  }
}
