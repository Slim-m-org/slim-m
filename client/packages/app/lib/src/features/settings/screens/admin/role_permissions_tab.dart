// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The selected role's Permissions tab: Administrator, then every grantable
/// permission grouped and described, module permissions folded into the
/// same list rather than a separate section below the fold. Edits batch
/// until Save; a permission the caller does not themselves hold is shown
/// disabled rather than silently refused later.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../modules/providers/app_launch.dart';
import '../../../modules/providers/module_panels.dart';
import '../../../modules/providers/code_block_runner.dart';
import '../../../../providers/providers.dart';
import '../../../composer/providers/slash_command.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../../widgets/run_guarded.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_draft_guard.dart';
import '../../widgets/settings_save_bar.dart';
import '../../widgets/settings_section_header.dart';
import 'role_permissions_rows.dart';
import 'role_tab_insets.dart';

const _administratorDescription =
    'Every permission below, in every channel, ignoring overrides.';

/// Opens the shell as this role sees it (decision 0124).
const viewAsRoleKey = Key('role-detail-view-as');
const viewAsRoleLabel = 'View server as this role';

class RolePermissionsTab extends ConsumerStatefulWidget {
  const RolePermissionsTab({
    super.key,
    required this.role,
    this.locked = false,
    this.draft,
    this.onViewAs,
  });

  final api.Role role;

  /// The role is not below the viewer's highest, so every toggle only shows.
  final bool locked;

  /// Told whether edits are unsaved, so leaving asks first.
  final DraftLeaveGuard? draft;

  /// Previews the Space with this role; null where the role's header offers it, or it may not be previewed.
  final VoidCallback? onViewAs;

  @override
  ConsumerState<RolePermissionsTab> createState() => _RolePermissionsTabState();
}

class _RolePermissionsTabState extends ConsumerState<RolePermissionsTab>
    with GuardedActionState<RolePermissionsTab> {
  final TextEditingController _filter = TextEditingController();
  final Map<int, bool> _bitOverrides = {};
  final Map<String, bool> _moduleOverrides = {};
  bool _saving = false;

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  int get _pendingCount => _bitOverrides.length + _moduleOverrides.length;

  void _setBit(int bit, bool value, bool original) {
    setState(() {
      if (value == original) {
        _bitOverrides.remove(bit);
      } else {
        _bitOverrides[bit] = value;
      }
    });
  }

  void _setModule(String key, bool value, bool original) {
    setState(() {
      if (value == original) {
        _moduleOverrides.remove(key);
      } else {
        _moduleOverrides[key] = value;
      }
    });
  }

  void _discard() => setState(() {
    _bitOverrides.clear();
    _moduleOverrides.clear();
  });

  Future<void> _save() async {
    setState(() => _saving = true);
    final before = _pendingCount;
    final ok = await guard(whatFailed: 'save permissions', action: _applyAll);
    if (!mounted) return;
    setState(() => _saving = false);
    // A save that changed nothing would only refetch into a load error that drops the draft.
    if (ok || _pendingCount < before) _refetch();
    if (ok) _discard();
  }

  void _refetch() {
    ref.invalidate(rolesProvider);
    ref.invalidate(roleModulePermissionsProvider(widget.role.id));
    ref.invalidate(codeBlockRunnerProvider);
    ref.invalidate(slashCommandProvider);
    ref.invalidate(appLaunchProvider);
    ref.invalidate(modulePanelsProvider);
  }

  Future<void> _applyAll() async {
    // Read once: the screen may be left mid-save, and every change must still be sent.
    final client = ref.read(apiProvider);
    await _applyBits(client);
    for (final entry in _moduleOverrides.entries.toList()) {
      await _applyModule(client, entry.key, entry.value);
      if (mounted) setState(() => _moduleOverrides.remove(entry.key));
    }
  }

  Future<void> _applyBits(api.SlimmApi client) async {
    var permissions = widget.role.permissions;
    for (final entry in _bitOverrides.entries) {
      permissions = entry.value
          ? (permissions | entry.key)
          : (permissions & ~entry.key);
    }
    if (permissions == widget.role.permissions) return;
    await client.updateRole(roleId: widget.role.id, permissions: permissions);
    if (mounted) setState(_bitOverrides.clear);
  }

  Future<void> _applyModule(api.SlimmApi client, String key, bool granted) {
    final parts = key.split(':');
    final moduleId = parts[0];
    final permKey = parts.sublist(1).join(':');
    return granted
        ? client.grantModulePermission(
            roleId: widget.role.id,
            moduleId: moduleId,
            permKey: permKey,
          )
        : client.revokeModulePermission(
            roleId: widget.role.id,
            moduleId: moduleId,
            permKey: permKey,
          );
  }

  bool _matchesFilter(String label, String description) {
    final needle = _filter.text.trim().toLowerCase();
    if (needle.isEmpty) return true;
    return label.toLowerCase().contains(needle) ||
        description.toLowerCase().contains(needle);
  }

  @override
  Widget build(BuildContext context) {
    widget.draft?.reportAfterFrame(() => !_saving && _pendingCount > 0);
    final grantedAsync = ref.watch(
      roleModulePermissionsProvider(widget.role.id),
    );
    final catalogAsync = ref.watch(modulePermissionsProvider);
    final granted = grantedAsync.valueOrNull;
    final showAdministrator = _matchesFilter(
      'Administrator',
      _administratorDescription,
    );
    final groups = _matchingGroups();
    final catalog = catalogAsync.valueOrNull ?? const [];
    final modules = _matchingModules(granted, catalog);
    final nothingMatches =
        !showAdministrator && groups.isEmpty && modules.isEmpty;
    final grantedKeys = {
      for (final g in granted ?? const <api.GrantedModulePermission>[])
        '${g.moduleId}:${g.permKey}',
    };

    return Column(
      children: [
        RoleTabSearch(
          controller: _filter,
          label: 'Filter permissions',
          onChanged: (_) => setState(() {}),
        ),
        if (actionError case final error?)
          Padding(
            padding: EdgeInsets.fromLTRB(
              roleTabInset(context),
              AppSpacing.s12,
              roleTabInset(context),
              0,
            ),
            child: AppErrorState(message: error, onDismiss: clearActionError),
          ),
        Expanded(
          child: ListView(
            padding: roleTabListPadding(context),
            children: [
              if (nothingMatches)
                const SettingsEmptyState(
                  icon: AppIcons.search,
                  title: 'No permissions match',
                  detail: 'Try a different word.',
                ),
              if (showAdministrator) _administratorCard(),
              for (final (group, specs) in groups) _groupCard(group, specs),
              if (modules.isNotEmpty)
                SettingsSectionCard(
                  title: 'Modules',
                  children: [
                    for (final perm in modules) _moduleRow(perm, grantedKeys),
                  ],
                )
              else if (_modulesFailed(grantedAsync, catalogAsync))
                LoadErrorBlock(
                  message: 'Could not load module permissions.',
                  onRetry: () {
                    ref.invalidate(
                      roleModulePermissionsProvider(widget.role.id),
                    );
                    ref.invalidate(modulePermissionsProvider);
                  },
                )
              else if (grantedAsync.isLoading || catalogAsync.isLoading)
                const Padding(
                  padding: EdgeInsets.all(AppSpacing.s16),
                  child: Center(child: AppSpinner()),
                ),
            ],
          ),
        ),
        if (_pendingCount > 0)
          Padding(
            padding: roleTabFooterPadding(context),
            child: SettingsSaveBar(
              changeCount: _pendingCount,
              saving: _saving,
              onDiscard: _discard,
              onSave: _save,
            ),
          ),
      ],
    );
  }

  bool _modulesFailed(
    AsyncValue<Object?> granted,
    AsyncValue<Object?> catalog,
  ) =>
      (granted.hasError && !granted.isLoading) ||
      (catalog.hasError && !catalog.isLoading);

  /// What `GET /me` named, or what the account holds until that has loaded.
  int get _serverBits {
    final int held = ref.watch(myPermissionsProvider);
    final int named = ref.watch(meProvider).valueOrNull?.permissions ?? held;
    return named | widget.role.permissions;
  }

  List<(PermGroup, List<PermSpec>)> _matchingGroups() => [
    for (final group in offeredPermGroups(_serverBits))
      (
        group,
        [
          for (final spec in group.permissions)
            if (_matchesFilter(spec.label, spec.description)) spec,
        ],
      ),
  ].where((g) => g.$2.isNotEmpty).toList();

  List<api.ModulePermission> _matchingModules(
    List<api.GrantedModulePermission>? granted,
    List<api.ModulePermission> catalog,
  ) {
    if (granted == null) return const [];
    return [
      for (final perm in catalog)
        if (_matchesFilter(perm.name, perm.description)) perm,
    ];
  }

  Widget _administratorCard() {
    final held = widget.role.permissions.hasPermission(Perm.administrator);
    final onViewAs = _filter.text.trim().isEmpty ? widget.onViewAs : null;
    return SettingsSectionCard(
      topGap: AppSpacing.s16,
      children: [
        PermissionToggleRow(
          title: 'Administrator',
          description: _administratorDescription,
          semanticLabel: 'Administrator',
          held: ref
              .watch(myPermissionsProvider)
              .hasPermission(Perm.administrator),
          value: _bitOverrides[Perm.administrator] ?? held,
          onChanged: widget.locked
              ? null
              : (v) => _setBit(Perm.administrator, v, held),
        ),
        if (onViewAs != null)
          AppListRow(
            key: viewAsRoleKey,
            label: viewAsRoleLabel,
            trailing: Icon(
              AppIcons.preview,
              size: AppSizes.icon16,
              color: Theme.of(context).extension<AppTokens>()!.textSecondary,
            ),
            onTap: onViewAs,
          ),
      ],
    );
  }

  Widget _groupCard(PermGroup group, List<PermSpec> specs) {
    final myPermissions = ref.watch(myPermissionsProvider);
    final roleBits = widget.role.permissions;
    // Display only: the role's own bits stay as saved, so turning Administrator off shows them again.
    final byAdministrator =
        _bitOverrides[Perm.administrator] ??
        roleBits.hasPermission(Perm.administrator);
    return SettingsSectionCard(
      title: group.title,
      children: [
        for (final spec in specs)
          PermissionToggleRow(
            title: spec.label,
            // The Administrator row above says why these are on and locked, once for all of them.
            description: byAdministrator ? null : spec.description,
            semanticLabel: spec.label,
            elevated: spec.elevated,
            held: myPermissions.hasPermission(spec.bit),
            value:
                byAdministrator ||
                (_bitOverrides[spec.bit] ?? roleBits.hasPermission(spec.bit)),
            onChanged: widget.locked || byAdministrator
                ? null
                : (v) => _setBit(spec.bit, v, roleBits.hasPermission(spec.bit)),
          ),
      ],
    );
  }

  Widget _moduleRow(api.ModulePermission perm, Set<String> grantedKeys) {
    final key = '${perm.moduleId}:${perm.permKey}';
    return PermissionToggleRow(
      title: perm.name,
      description: perm.description.isEmpty
          ? perm.moduleName
          : perm.description,
      semanticLabel: '${perm.name} (${perm.moduleName})',
      value: _moduleOverrides[key] ?? grantedKeys.contains(key),
      onChanged: widget.locked
          ? null
          : (v) => _setModule(key, v, grantedKeys.contains(key)),
    );
  }
}
