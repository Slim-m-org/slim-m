// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Invite management: `GET/POST /invites` and `DELETE /invites/{code}`.
/// Requires CREATE_INVITE.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../api_failure.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../permissions.dart';
import '../../../../providers/providers.dart';
import '../../../../routing/routes.dart';
import '../../widgets/settings_toggle_row.dart';
import '../../providers/space_settings.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_field.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';
import '../../widgets/settings_section_header.dart';
import '../settings_screen_scaffold.dart';
import 'invite_role_grant_picker.dart';
import 'invite_row.dart';
import 'member_invites_section.dart';
import '../../../members/widgets/invite_friend.dart' show watchCanInviteFriend;
import '../../../../action_labels.dart';
import '../../../../widgets/load_error_block.dart';

const _expiryOptions = <(String, Duration?)>[
  ('Never', null),
  ('1 day', Duration(days: 1)),
  ('7 days', Duration(days: 7)),
  ('30 days', Duration(days: 30)),
];

class InvitesScreen extends StatelessWidget {
  const InvitesScreen({super.key});

  @override
  Widget build(BuildContext context) => const SettingsScreenScaffold(
    title: 'Invites',
    backTooltip: 'Back to Space settings',
    backFallback: Routes.spaceSettings,
    child: InvitesPane(),
  );
}

/// The invite list and create card, embeddable as a Space settings pane as
/// well as routed.
class InvitesPane extends ConsumerWidget {
  const InvitesPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final permissions = ref.watch(myPermissionsProvider);
    final canInvite = permissions.hasPermission(Perm.createInvite);
    final canManageServer = permissions.hasPermission(Perm.manageServer);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (canManageServer) const MemberInvitesSection(),
        if (canInvite) const _CreateInviteCard(),
        // The server lists a member only the invites they made, so they can revoke a leaked link.
        if (watchCanInviteFriend(ref)) const _InviteList(),
      ],
    );
  }
}

/// Every invite, the ones still in force first and the used, expired and revoked ones apart.
class _InviteList extends ConsumerWidget {
  const _InviteList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final invites = ref.watch(invitesProvider);
    return AppAsyncView<InviteList>(
      value: AppAsyncState(data: invites.valueOrNull, error: invites.error),
      center: false,
      errorMessage: 'Could not load invites.',
      onRetry: () => ref.invalidate(invitesProvider),
      data: (context, page) {
        final active = [
          for (final invite in page.items)
            if (invite.usable) invite,
        ];
        final past = [
          for (final invite in page.items)
            if (!invite.usable) invite,
        ];
        final more = _moreBlock(ref, page);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsSectionCard(
              title: 'Active invites',
              children: [
                if (active.isEmpty)
                  const SettingsEmptyState(
                    icon: AppIcons.invite,
                    title: 'No active invites',
                    detail:
                        'Invites you create are listed here, to copy or revoke.',
                  )
                else
                  for (final invite in active)
                    InviteRow(key: ValueKey(invite.code), invite: invite),
                if (past.isEmpty) ?more,
              ],
            ),
            if (past.isNotEmpty)
              SettingsSectionCard(
                title: 'Past invites',
                children: [
                  for (final invite in past)
                    InviteRow(key: ValueKey(invite.code), invite: invite),
                  ?more,
                ],
              ),
          ],
        );
      },
    );
  }

  Widget? _moreBlock(WidgetRef ref, InviteList page) {
    if (page.moreFailed) {
      return LoadErrorBlock(
        message: 'Could not load more invites.',
        onRetry: () => ref.read(invitesProvider.notifier).loadMore(),
      );
    }
    if (!page.hasMore) return null;
    return SettingsCardBlock(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            label: 'Show more',
            variant: AppButtonVariant.secondary,
            onPressed: () => ref.read(invitesProvider.notifier).loadMore(),
          ),
        ),
      ],
    );
  }
}

class _CreateInviteCard extends ConsumerStatefulWidget {
  const _CreateInviteCard();

  @override
  ConsumerState<_CreateInviteCard> createState() => _CreateInviteCardState();
}

class _CreateInviteCardState extends ConsumerState<_CreateInviteCard> {
  final _maxUses = TextEditingController();
  int _expiryIndex = 0;
  bool _submitting = false;
  String? _roleGrant;
  bool _allowTrial = false;
  api.Invite? _created;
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
    if (_maxUsesError != null) {
      setState(() {});
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final maxUsesText = _maxUses.text.trim();
    final maxUses = maxUsesText.isEmpty ? null : int.tryParse(maxUsesText);
    final duration = _expiryOptions[_expiryIndex].$2;
    final expiresAt = duration == null
        ? null
        : DateTime.now().add(duration).millisecondsSinceEpoch;
    try {
      final invite = await ref
          .read(apiProvider)
          .createInvite(
            maxUses: maxUses,
            expiresAt: expiresAt,
            roleGrant: _roleGrant,
            allowTrial: _allowTrial && _roleGrant == null,
          );
      if (context.mounted) ref.invalidate(invitesProvider);
      if (!mounted) return;
      setState(() {
        _created = invite;
        _maxUses.clear();
        _expiryIndex = 0;
        _roleGrant = null;
        _allowTrial = false;
      });
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.ui, 'create the invite', e, stack);
      if (!mounted) return;
      setState(() => _error = describeApiFailure('create the invite', e));
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SettingsSectionCard(
      title: 'New invite',
      children: [
        SettingsCardBlock(
          children: [
            if (_created != null)
              _CreatedInviteCallout(
                invite: _created!,
                onDismiss: () => setState(() => _created = null),
              ),
            SettingsField(
              label: 'Uses allowed',
              child: AppInput(
                controller: _maxUses,
                placeholder: 'Blank for unlimited',
                semanticLabel: 'Uses allowed',
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                errorText: _maxUsesError,
                onChanged: (_) => setState(() {}),
              ),
            ),
          ],
        ),
        Column(
          children: [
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
            if (ref.watch(
                  spaceSettingsProvider.select(
                    (s) => s.valueOrNull?.trialAccounts,
                  ),
                ) ==
                true)
              SettingsToggleRow(
                label: 'Allow trial accounts',
                description: 'Lets this code start with a username only.',
                semanticLabel: 'Allow trial accounts',
                value: _allowTrial && _roleGrant == null,
                onChanged: _roleGrant == null
                    ? (on) => setState(() => _allowTrial = on)
                    : null,
              ),
          ],
        ),
        SettingsCardBlock(
          children: [
            if (_error != null) AppErrorState(message: _error!),
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton(
                label: _submitting ? 'Creating...' : ActionLabels.createInvite,
                icon: AppIcons.invite,
                variant: AppButtonVariant.primary,
                disabled: _submitting,
                onPressed: _create,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _CreatedInviteCallout extends ConsumerWidget {
  const _CreatedInviteCallout({required this.invite, required this.onDismiss});

  final api.Invite invite;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AppCallout(
      tone: AppCalloutTone.accent,
      child: Row(
        children: [
          Expanded(child: Text(invite.code, style: AppText.code)),
          AppIconButton(
            icon: AppIcons.link,
            semanticLabel: 'Copy invite link',
            size: AppIconButtonSize.sm,
            onPressed: () => copyInviteLink(ref, invite.code),
          ),
          AppIconButton(
            icon: AppIcons.copy,
            semanticLabel: 'Copy invite code',
            size: AppIconButtonSize.sm,
            onPressed: () => copyInviteCode(ref, invite.code),
          ),
          AppIconButton(
            icon: AppIcons.dismiss,
            semanticLabel: 'Dismiss',
            size: AppIconButtonSize.sm,
            onPressed: onDismiss,
          ),
        ],
      ),
    );
  }
}
