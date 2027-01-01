// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The selected role's own surface: a header naming it, and its
/// Permissions/Members/Display tabs, read-only for a role not below the
/// viewer's highest. See `roles_screen.dart` for the pane this sits in.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../routing/routes.dart';
import '../../../../routing/space_panes.dart';
import '../../../role_preview/providers/role_preview_controller.dart';
import '../../../members/providers/member_presence.dart' show membersProvider;
import '../../../members/widgets/role_color.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_draft_guard.dart';
import '../../widgets/settings_sub_pages.dart';
import '../../widgets/settings_tab_strip.dart';
import 'role_display_tab.dart';
import 'role_members_tab.dart';
import 'role_permissions_tab.dart';
import 'role_tab_insets.dart';

export 'role_permissions_tab.dart' show viewAsRoleKey;

enum _RoleDetailTab { permissions, members, display }

/// Says why a role's controls are absent, once, under its name.
const lockedRoleCaption = 'Only roles below your highest role can be changed.';

/// Shown on a hand-made role that no person holds.
const botOnlyRoleHint =
    'Only bots hold this role. Give the bots these permissions directly instead.';

/// Leaves a role's screen for the list it was opened from, falling back to
/// the roles route when there is nothing to pop (a cold deep link).
void closeToRoles(BuildContext context) {
  final navigator = Navigator.of(context);
  if (navigator.canPop()) {
    navigator.pop();
  } else {
    GoRouter.of(context).go(Routes.spaceSettingsPane(SpacePane.roles));
  }
}

class RoleDetail extends ConsumerStatefulWidget {
  const RoleDetail({super.key, required this.role, this.headed = true});

  final api.Role role;

  /// False under an app bar that already names the role.
  final bool headed;

  @override
  ConsumerState<RoleDetail> createState() => _RoleDetailState();
}

class _RoleDetailState extends ConsumerState<RoleDetail> {
  var _tab = _RoleDetailTab.permissions;

  /// Held by the open tab's Save bar draft, so leaving it never drops an edit unasked.
  late final _draft = DraftLeaveGuard(() => confirmDiscardChanges(context));

  /// The settings pane this sits in; null on its own phone route, where a [PopScope] asks instead.
  late final SettingsSubPageStack? _pane = SettingsSubPages.maybeOf(context);

  @override
  void initState() {
    super.initState();
    _pane?.addPaneGuard(_draft);
  }

  @override
  void dispose() {
    _pane?.removePaneGuard(_draft);
    _draft.dispose();
    super.dispose();
  }

  Future<void> _selectTab(_RoleDetailTab tab) async {
    if (tab == _tab || !await _draft.allowLeave() || !mounted) return;
    _draft.dirty = false;
    setState(() => _tab = tab);
  }

  Future<void> _popUnlessKept(bool didPop) async {
    if (didPop || !await _draft.allowLeave() || !mounted) return;
    _draft.dirty = false;
    closeToRoles(context);
  }

  @override
  void didUpdateWidget(RoleDetail oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Selecting a different role starts back on Permissions, like switching settings panes.
    if (oldWidget.role.id != widget.role.id) {
      _draft.dirty = false;
      setState(() => _tab = _RoleDetailTab.permissions);
    }
  }

  /// Leaves settings for the preview, so an unsaved draft asks first like every other way out.
  Future<void> _viewAs(api.Role role) async {
    if (!await (_pane?.canLeave() ?? _draft.allowLeave()) || !mounted) return;
    _draft.dirty = false;
    unawaited(ref.read(rolePreviewProvider.notifier).enter(role));
    context.go(Routes.channels);
  }

  /// Its phone route sits on top of the settings, so there it opens above both.
  void _openBots() => widget.headed
      ? openSpacePane(context, SpacePane.bots)
      : unawaited(context.push(Routes.spaceSettingsPane(SpacePane.bots)));

  bool _heldOnlyByBots(api.Role role) {
    if (role.isEveryone || role.isBotsRole || role.isManagedByBot) return false;
    final members = ref.watch(membersProvider).valueOrNull ?? const [];
    final holders = members.where((m) => m.roleIds.contains(role.id));
    return holders.isNotEmpty && holders.every((m) => m.isBot);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Reads the live copy so edits from another client (roleChangeWatcherProvider) show here too.
    final roles = ref.watch(rolesProvider).valueOrNull;
    final role =
        roles?.where((r) => r.id == widget.role.id).firstOrNull ?? widget.role;
    final ladder = ref.watch(roleLadderProvider);
    final locked = !ladder.reachesRole(role);
    final canPreview =
        ladder.permissions.hasPermission(Perm.manageRoles) &&
        (role.isEveryone || !locked);
    final onViewAs = canPreview ? () => unawaited(_viewAs(role)) : null;
    final side = roleTabInset(context);

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.headed)
          _RoleHeader(role: role, inset: side, onViewAs: onViewAs),
        if (locked)
          Padding(
            padding: EdgeInsets.fromLTRB(side, 0, side, AppSpacing.s8),
            child: Text(
              lockedRoleCaption,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        if (_heldOnlyByBots(role))
          Padding(
            padding: EdgeInsets.fromLTRB(side, 0, side, AppSpacing.s12),
            child: AppCallout(
              tone: AppCalloutTone.info,
              child: Row(
                children: [
                  const Expanded(child: Text(botOnlyRoleHint)),
                  AppButton(
                    label: 'Open bots',
                    variant: AppButtonVariant.ghost,
                    onPressed: _openBots,
                  ),
                ],
              ),
            ),
          ),
        SettingsTabStrip<_RoleDetailTab>(
          selected: _tab,
          inset: side,
          onSelected: (tab) => unawaited(_selectTab(tab)),
          tabs: [
            (_RoleDetailTab.permissions, 'Permissions'),
            (_RoleDetailTab.members, 'Members · ${role.memberCount}'),
            (_RoleDetailTab.display, 'Display'),
          ],
        ),
        Expanded(
          child: AppFadeIn(
            key: ValueKey(_tab),
            duration: AppMotion.fast,
            offset: 0,
            child: switch (_tab) {
              _RoleDetailTab.permissions => RolePermissionsTab(
                role: role,
                locked: locked,
                draft: _draft,
                onViewAs: widget.headed ? null : onViewAs,
              ),
              _RoleDetailTab.members => RoleMembersTab(
                role: role,
                locked: locked,
              ),
              _RoleDetailTab.display => RoleDisplayTab(
                role: role,
                locked: locked,
                draft: _draft,
              ),
            },
          ),
        ),
      ],
    );
    if (_pane != null) return body;
    return ListenableBuilder(
      listenable: _draft,
      builder: (context, child) => PopScope(
        canPop: !_draft.blocking,
        onPopInvokedWithResult: (didPop, _) =>
            unawaited(_popUnlessKept(didPop)),
        child: child!,
      ),
      child: body,
    );
  }
}

/// The role's mark and name beside the list, with the preview at the far end.
class _RoleHeader extends StatelessWidget {
  const _RoleHeader({
    required this.role,
    required this.inset,
    required this.onViewAs,
  });

  final api.Role role;
  final double inset;

  /// Null offers no preview.
  final VoidCallback? onViewAs;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: EdgeInsets.fromLTRB(inset, 0, inset, AppSpacing.s8),
      child: Row(
        spacing: AppSpacing.s12,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: roleDotColor(role.colour, tokens, [tokens.surfaceBase]),
              shape: BoxShape.circle,
            ),
            child: const SizedBox(width: 10, height: 10),
          ),
          Expanded(
            child: Text(
              role.name,
              style: AppText.body.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (onViewAs != null)
            AppButton(
              key: viewAsRoleKey,
              label: viewAsRoleLabel,
              icon: AppIcons.preview,
              size: AppButtonSize.sm,
              onPressed: onViewAs,
            ),
        ],
      ),
    );
  }
}
