// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Making an invite: the button in the title bar and the sheet it opens.
/// Desktop-vs-mobile rule 4 (a short task with a submit).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../action_labels.dart';
import '../../../../api_failure.dart';
import '../../../../permissions.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../providers/toasts.dart';
import '../../../../routing/space_panes.dart';
import '../../providers/new_invite.dart';
import '../../providers/space_settings.dart';
import '../../widgets/settings_create_button.dart';
import '../../widgets/settings_field.dart';
import '../../widgets/settings_pane_opener.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';
import '../../widgets/settings_toggle_row.dart';
import 'invite_role_grant_picker.dart';

const _expiryOptions = <(String, Duration?)>[
  ('Never', null),
  ('1 day', Duration(days: 1)),
  ('7 days', Duration(days: 7)),
  ('30 days', Duration(days: 30)),
];

/// Resolves to the invite that was made, or null when none was.
Future<api.Invite?> showInviteCreateSheet(BuildContext context) =>
    showAppSheet<api.Invite>(
      context,
      semanticLabel: ActionLabels.createInvite,
      builder: (_) => const _InviteCreateSheet(),
    );

/// The one create button of Joining and invites, on every tab of it, for
/// whoever holds CREATE_INVITE.
class InviteCreateButton extends ConsumerWidget {
  const InviteCreateButton({super.key, this.opensList = false});

  /// For a tab without the list, which then opens to show the new link.
  final bool opensList;

  Future<void> _create(BuildContext context) async {
    final container = ProviderScope.containerOf(context, listen: false);
    final invite = await showInviteCreateSheet(context);
    if (invite == null) return;
    container.read(newInviteProvider.notifier).state = invite;
    if (!opensList || !context.mounted) return;
    final isOpen = await SettingsPaneOpener.of(context).open(SpacePane.invites);
    if (isOpen) return;
    // Whoever stays for an unsaved text would not learn that the invite is there.
    container
        .read(toastsProvider.notifier)
        .show('Invite created. It is on the Invites tab.');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Held by every tab's button, or the link would be gone on the way to the list.
    ref.listen(newInviteProvider, (_, _) {});
    if (!ref.watch(myPermissionsProvider).hasPermission(Perm.createInvite)) {
      return const SizedBox.shrink();
    }
    return SettingsCreateButton(
      label: ActionLabels.createInvite,
      onPressed: () => unawaited(_create(context)),
    );
  }
}

class _InviteCreateSheet extends ConsumerStatefulWidget {
  const _InviteCreateSheet();

  @override
  ConsumerState<_InviteCreateSheet> createState() => _InviteCreateSheetState();
}

class _InviteCreateSheetState extends ConsumerState<_InviteCreateSheet> {
  final _maxUses = TextEditingController();
  int _expiryIndex = 0;
  bool _submitting = false;
  String? _roleGrant;
  bool _allowTrial = false;
  String? _error;

  @override
  void dispose() {
    _maxUses.dispose();
    super.dispose();
  }

  /// Null while the field is empty (deliberately unlimited) or a whole number
  /// of at least one, which is all the server accepts. Anything else must
  /// block submission rather than let [int.tryParse]'s null quietly become
  /// "unlimited" too.
  String? get _maxUsesError {
    final text = _maxUses.text.trim();
    if (text.isEmpty) return null;
    final uses = int.tryParse(text);
    if (uses != null && uses >= 1) return null;
    return 'Enter a number above 0, or leave blank for unlimited.';
  }

  Future<void> _create() async {
    if (_submitting || _maxUsesError != null) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    final duration = _expiryOptions[_expiryIndex].$2;
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final invite = await container
          .read(apiProvider)
          .createInvite(
            maxUses: int.tryParse(_maxUses.text.trim()),
            expiresAt: duration == null
                ? null
                : DateTime.now().add(duration).millisecondsSinceEpoch,
            roleGrant: _roleGrant,
            allowTrial: _allowTrial && _roleGrant == null,
          );
      container.invalidate(invitesProvider);
      if (mounted) dismissAppSheet(context, invite);
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'create the invite', e, stack);
      if (!mounted) return;
      setState(() => _error = describeApiFailure('create the invite', e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const AppSheetHeader(ActionLabels.createInvite),
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s16,
          0,
          AppSpacing.s16,
          AppSpacing.s8,
        ),
        child: SettingsField(
          label: 'Uses allowed',
          child: AppInput(
            controller: _maxUses,
            placeholder: 'Blank for unlimited',
            semanticLabel: 'Uses allowed',
            autofocus: !AppTouchTargets.of(context),
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            errorText: _maxUsesError,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => unawaited(_create()),
          ),
        ),
      ),
      AppStrongLabelScope(
        child: AppCardRowScope(child: Column(children: _choices())),
      ),
      Padding(
        padding: const EdgeInsets.all(AppSpacing.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: AppSpacing.s8,
          children: [
            if (_error case final error?) AppErrorState(message: error),
            AppButton(
              label: _submitting ? 'Creating...' : ActionLabels.createInvite,
              variant: AppButtonVariant.primary,
              full: true,
              disabled: _submitting,
              onPressed: _create,
            ),
          ],
        ),
      ),
    ],
  );

  List<Widget> _choices() {
    final trialsAreOn = ref.watch(
      spaceSettingsProvider.select((s) => s.valueOrNull?.trialAccounts),
    );
    return [
      SettingsSegmentedRow<int>(
        label: 'Expires',
        value: _expiryIndex,
        choices: [
          for (final (i, option) in _expiryOptions.indexed)
            SettingsChoice(value: i, label: option.$1),
        ],
        onChanged: (i) => setState(() => _expiryIndex = i),
      ),
      InviteRoleGrantPicker(
        selected: _roleGrant,
        onChanged: (id) => setState(() => _roleGrant = id),
      ),
      // A trial account holds no role, so a role grant and a trial never share a code.
      if (trialsAreOn ?? false)
        SettingsToggleRow(
          label: 'Allow trial accounts',
          description: 'Lets this code start with a username only.',
          semanticLabel: 'Allow trial accounts',
          value: _allowTrial && _roleGrant == null,
          onChanged: _roleGrant == null
              ? (on) => setState(() => _allowTrial = on)
              : null,
        ),
    ];
  }
}
