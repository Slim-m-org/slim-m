// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The roles pane: a role list beside the selected role's detail, replacing
/// the old flat "Edit role" modal and separate "Assign" sheet with one
/// surface for "what may a role do, and who holds it" - see the 2026-09
/// design review's "06 Roles and permissions" section.
///
/// Two-pane on a wide enough embedding ([kRolesPaneTwoPaneWidth], checked
/// against this widget's own `LayoutBuilder` constraints rather than the
/// window - see that constant's doc), a role list that drills into the
/// detail on a narrower one. Desktop-vs-mobile rule 5 (a place with its own
/// nav you return to) and the translation table's "side pane -> drill-in
/// route with back".
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../providers/admin_providers.dart';
import '../../../../routing/breakpoints.dart';
import '../../../../routing/routes.dart';
import '../../widgets/settings_sub_pages.dart';
import '../settings_screen_scaffold.dart';
import 'role_create_sheet.dart';
import 'role_detail.dart';
import 'roles_list.dart';

class RolesScreen extends StatelessWidget {
  const RolesScreen({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScreenScaffold(
    title: 'Roles',
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    scrollable: false,
    actions: [
      RoleCreateButton(),
      SizedBox(width: AppSpacing.s16),
    ],
    clearsBottom: true,
    child: RolesPane(),
  );
}

/// The role list and detail, embeddable as a Space settings pane as well as
/// routed. Owns which role is selected; wide layouts show both panes at
/// once, narrow ones show whichever is current.
class RolesPane extends ConsumerStatefulWidget {
  const RolesPane({super.key});

  @override
  ConsumerState<RolesPane> createState() => _RolesPaneState();
}

class _RolesPaneState extends ConsumerState<RolesPane> {
  String? _selectedId;

  /// Opens another role once the open one's unsaved edits are saved or let go.
  Future<void> _selectRole(BuildContext context, String id) async {
    final pane = SettingsSubPages.maybeOf(context);
    if (pane != null && !await pane.canLeave()) return;
    if (mounted) setState(() => _selectedId = id);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(roleChangeWatcherProvider);
    final roles = ref.watch(rolesProvider);

    return AppAsyncView<List<api.Role>>(
      value: AppAsyncState(data: roles.valueOrNull, error: roles.error),
      center: false,
      errorMessage: 'Could not load roles.',
      onRetry: () => ref.invalidate(rolesProvider),
      data: (context, list) => LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= kRolesPaneTwoPaneWidth;

          // Narrow: the list only; a role's tabs are a real pushed route (Routes.adminRole), not a second app bar under this pane's own.
          if (!wide) {
            return RolesList(
              roles: list,
              selectedId: null,
              onSelect: (id) => context.push(Routes.adminRole(id)),
            );
          }

          final selected = _select(list) ?? list.firstOrNull;
          final nav = RolesList(
            roles: list,
            selectedId: selected?.id,
            nav: true,
            onSelect: (id) => unawaited(_selectRole(context, id)),
          );

          final tokens = Theme.of(context).extension<AppTokens>()!;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: 240,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(
                      right: BorderSide(color: tokens.borderSubtle),
                    ),
                  ),
                  child: nav,
                ),
              ),
              Expanded(
                child: selected == null
                    ? const SizedBox.shrink()
                    : RoleDetail(key: ValueKey(selected.id), role: selected),
              ),
            ],
          );
        },
      ),
    );
  }

  api.Role? _select(List<api.Role> roles) =>
      roles.where((r) => r.id == _selectedId).firstOrNull;
}
