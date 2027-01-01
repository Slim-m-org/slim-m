// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Creating a role is a short task with one field: a name. Everything else
/// (permissions, members, mentionable) is configured afterward on the
/// role's own detail once it exists - see `role_detail.dart`. Replaces the
/// old full "New role" form, which duplicated the permissions list the
/// detail view now owns. Desktop-vs-mobile rule 4 (a short task with a
/// submit).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../api_failure.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../action_labels.dart';
import '../../../../ids.dart';
import '../../widgets/settings_create_button.dart';

Future<void> showCreateRoleSheet(BuildContext context) {
  return showAppSheet<void>(
    context,
    builder: (context) => const _CreateRoleSheet(),
  );
}

/// The pane's one create button, in its title bar on both layouts.
///
/// A new role starts at the bottom, which only someone above it may manage, so
/// anyone else is offered nothing.
class RoleCreateButton extends ConsumerWidget {
  const RoleCreateButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(roleLadderProvider).reachesPosition(0)) {
      return const SizedBox.shrink();
    }
    return SettingsCreateButton(
      label: ActionLabels.createRole,
      onPressed: () => unawaited(showCreateRoleSheet(context)),
    );
  }
}

class _CreateRoleSheet extends ConsumerStatefulWidget {
  const _CreateRoleSheet();

  @override
  ConsumerState<_CreateRoleSheet> createState() => _CreateRoleSheetState();
}

class _CreateRoleSheetState extends ConsumerState<_CreateRoleSheet> {
  final TextEditingController _name = TextEditingController();
  final String _id = newRoleId();
  bool _submitting = false;
  String? _error;

  bool get _canSubmit => !_submitting && _name.text.trim().isNotEmpty;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final role = await ref
          .read(apiProvider)
          .createRole(id: _id, name: _name.text.trim(), permissions: 0);
      if (context.mounted) ref.invalidate(rolesProvider);
      if (mounted) dismissAppSheet(context, role.id);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'create the role', e, stack);
      if (!mounted) return;
      setState(() {
        _error = describeApiFailure('create the role', e);
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppSheetHeader(
            ActionLabels.createRole,
            caption: 'Set its permissions, members and display afterward.',
            padding: EdgeInsets.only(bottom: AppSpacing.s16),
          ),
          AppInput(
            maxLength: api.InputLimits.name,
            controller: _name,
            placeholder: 'Role name',
            autofocus: true,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _canSubmit ? _submit() : null,
          ),
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.s8),
            AppErrorState(message: _error!),
          ],
          const SizedBox(height: AppSpacing.s16),
          AppButton(
            label: _submitting ? 'Creating...' : 'Create role',
            variant: AppButtonVariant.primary,
            full: true,
            disabled: !_canSubmit,
            onPressed: _submit,
          ),
        ],
      ),
    );
  }
}
