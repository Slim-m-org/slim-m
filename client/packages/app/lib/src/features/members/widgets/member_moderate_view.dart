// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card's "Moderate..." sub-view: everything that used to be seven
/// top-level rows lives here instead, one step in from the profile.
///
/// Members without any of these rights never see the row that opens this at
/// all - see `member_profile.dart`'s own `showModeration` - so this view
/// itself never has to re-check "does the caller have any rights here".
///
/// Roles are a checkbox list rather than `member_roles_sheet.dart`'s own
/// sheet: the design folds role editing into Moderate rather than a second
/// surface. `@everyone` is shown, not filtered out as that sheet did, always
/// checked and always locked - every member holds it, and nothing here can
/// change that. A role the caller cannot grant is shown disabled, not
/// hidden, so this never under-reports somebody's privileges; see that
/// file's own library doc for the same reasoning this reuses.
///
/// This calls the same `assignRole`/`unassignRole` routes the Space Settings
/// roles screen uses, not a new one.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/admin_providers.dart';
import '../providers/member_presence.dart' show membersProvider;
import 'member_channel_access_section.dart';
import 'member_moderate_roles.dart';
import 'member_new_account_section.dart';
import 'member_profile_sections.dart';
import 'moderation_unavailable_caption.dart';
import 'clear_totp_sheet.dart';
import 'member_rename_sheet.dart';
import 'reset_code_sheet.dart';
import '../../../widgets/run_guarded.dart';
import '../../../action_labels.dart';

class MemberModerateView extends ConsumerStatefulWidget {
  const MemberModerateView({
    super.key,
    required this.profile,
    required this.host,
    required this.canManageRoles,
    required this.outranked,
    required this.canOfferTimeoutChips,
    required this.canRename,
    required this.canIssueReset,
    required this.canRemove,
    required this.canKick,
    required this.onKick,
    required this.onBack,
    required this.onTimeOut,
    required this.onRemove,
    required this.onDone,
    this.channelId,
    this.compact = false,
  });

  final api.UserProfile profile;

  /// A context that outlives the popover; see `member_profile.dart`'s `host`.
  final BuildContext host;

  final bool canManageRoles;

  /// The member holds permissions the viewer does not; see the gates.
  final bool outranked;
  final bool canOfferTimeoutChips;
  final bool canRename;
  final bool canIssueReset;
  final bool canRemove;
  final bool canKick;
  final VoidCallback onKick;

  final VoidCallback onBack;
  final void Function(Duration) onTimeOut;
  final VoidCallback onRemove;
  final VoidCallback onDone;

  /// The channel the card was opened from, for its access rows.
  final String? channelId;

  /// A phone sheet: roles collapse to one row and Time out comes first.
  final bool compact;

  @override
  ConsumerState<MemberModerateView> createState() => _MemberModerateViewState();
}

class _MemberModerateViewState extends ConsumerState<MemberModerateView>
    with GuardedActionState<MemberModerateView> {
  Future<void> _toggleRole(api.Role role, bool grant) => setMemberRole(
    ref,
    guard,
    memberId: widget.profile.id,
    role: role,
    grant: grant,
  );

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    // Re-read live, or a toggle just above keeps reading a stale snapshot.
    final live = ref
        .watch(membersProvider)
        .valueOrNull
        ?.where((m) => m.id == widget.profile.id)
        .firstOrNull;
    final sections = _sections(
      live: live,
      rolesSection: _rolesSection(live ?? widget.profile),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _header(tokens),
        for (var i = 0; i < sections.length; i++) ...[
          sections[i],
          if (i < sections.length - 1) const AppMenuDivider(),
        ],
        MemberChannelAccessSection(
          profile: live ?? widget.profile,
          channelId: widget.channelId,
          host: widget.host,
          guard: guard,
          onDone: widget.onDone,
        ),
        MemberNewAccountSection(userId: widget.profile.id),
        if (actionError != null) _actionError(),
        if (widget.compact && (widget.canRemove || widget.canKick))
          const AppMenuDivider(),
        if (widget.canRemove || widget.canKick) _removalButtons(),
      ],
    );
  }

  Widget? _rolesSection(api.UserProfile member) {
    if (!widget.canManageRoles) return null;
    return MemberModerateRoles(
      roles: ref.watch(rolesProvider).valueOrNull ?? const <api.Role>[],
      member: member,
      ladder: ref.watch(roleLadderProvider),
      compact: widget.compact,
      onChanged: _toggleRole,
    );
  }

  Widget? _timeOutSection() {
    if (!widget.canOfferTimeoutChips) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const AppMenuLabel('Time out'),
        TimeoutDurationChips(onChosen: widget.onTimeOut),
      ],
    );
  }

  Widget _renameSection(api.UserProfile? live) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const AppMenuLabel('Name'),
      RenameMemberMenuItem(
        host: widget.host,
        profile: live ?? widget.profile,
        onDone: widget.onDone,
      ),
    ],
  );

  Widget _accountSection() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const AppMenuLabel('Account'),
      ResetCodeMenuItem(
        host: widget.host,
        subjectId: widget.profile.id,
        subjectName: widget.profile.displayName,
        onDone: widget.onDone,
      ),
      ClearTotpMenuItem(
        host: widget.host,
        subjectId: widget.profile.id,
        subjectName: widget.profile.displayName,
        onDone: widget.onDone,
      ),
    ],
  );

  List<Widget> _sections({
    api.UserProfile? live,
    required Widget? rolesSection,
  }) {
    final timeOut = _timeOutSection();
    return <Widget?>[
      if (widget.compact) ...[
        timeOut,
        rolesSection,
      ] else ...[
        rolesSection,
        null,
      ],
      if (widget.outranked) _outrankedCaption(),
      if (widget.canRename) _renameSection(live),
      if (!widget.compact) timeOut,
      if (widget.canIssueReset) _accountSection(),
    ].whereType<Widget>().toList();
  }

  Widget _actionError() => Padding(
    padding: const EdgeInsets.all(AppSpacing.s8),
    child: AppErrorState(message: actionError!, onDismiss: clearActionError),
  );

  Widget _removalButtons() => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s12,
      AppSpacing.s8,
      AppSpacing.s12,
      AppSpacing.s12,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        if (widget.canKick)
          AppButton(
            label: ActionLabels.removeMayReturn,
            variant: AppButtonVariant.secondary,
            full: true,
            wrapLabel: true,
            onPressed: widget.onKick,
          ),
        if (widget.canRemove)
          AppButton(
            label: ActionLabels.banFromSpace,
            variant: AppButtonVariant.danger,
            full: true,
            wrapLabel: true,
            onPressed: widget.onRemove,
          ),
      ],
    ),
  );

  Widget _outrankedCaption() => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.s12,
      vertical: AppSpacing.s8,
    ),
    child: ModerationUnavailableCaption(
      'You cannot time out or remove ${widget.profile.displayName}: '
      'they rank at or above you.',
    ),
  );

  Widget _header(AppTokens tokens) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s8,
      AppSpacing.s8,
      AppSpacing.s12,
      AppSpacing.s8,
    ),
    child: Row(
      children: [
        AppIconButton(
          icon: AppIcons.back,
          semanticLabel: 'Back to profile',
          tooltip: 'Back',
          size: AppIconButtonSize.sm,
          onPressed: widget.onBack,
        ),
        const SizedBox(width: AppSpacing.s4),
        Expanded(
          child: Text(
            'Moderate ${widget.profile.displayName}',
            overflow: TextOverflow.ellipsis,
            style: AppText.body.copyWith(
              color: tokens.textPrimary,
              fontWeight: AppWeights.semi,
            ),
          ),
        ),
      ],
    ),
  );
}
