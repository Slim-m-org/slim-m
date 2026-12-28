// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The cards of a role's Members tab: who could be given the role, and who
/// holds it. Each shows a few rows and more on request, so a Space with
/// thousands of members never builds them all.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../providers/role_candidates.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_section_header.dart';
import 'role_holder_avatar.dart';

/// How many rows a card starts with, and how many each "Show more" reveals.
const _firstRows = 5;
const _moreRows = 20;

/// How many of [total] rows show after [revealed] more were asked for; a lone
/// leftover shows itself instead of a row offering it.
int _shownOf(int total, int first, int revealed) =>
    total <= first + revealed + 1 ? total : first + revealed;

/// The people and bots without the role, most recently active first.
class RoleCandidatesCard extends StatefulWidget {
  const RoleCandidatesCard({
    super.key,
    required this.candidates,
    required this.activity,
    required this.searching,
    required this.onAdd,
  });

  /// Null while their order is still loading.
  final List<api.UserProfile>? candidates;

  /// Null when the server could not say who posted when.
  final Map<String, int>? activity;

  /// Whether [candidates] answers a search, which then shows more at once.
  final bool searching;
  final ValueChanged<api.UserProfile> onAdd;

  @override
  State<RoleCandidatesCard> createState() => _RoleCandidatesCardState();
}

class _RoleCandidatesCardState extends State<RoleCandidatesCard> {
  int _revealed = 0;

  String _about(api.UserProfile candidate) {
    final activity = widget.activity;
    final about = activity == null
        ? '@${candidate.username}'
        : postedLabel(activity[candidate.id]);
    return candidate.isBot ? 'Bot · $about' : about;
  }

  @override
  Widget build(BuildContext context) {
    final candidates = widget.candidates;
    final searching = widget.searching;
    final shown = _shownOf(
      candidates?.length ?? 0,
      searching ? _moreRows : _firstRows,
      _revealed,
    );
    return SettingsSectionCard(
      title: 'Add to this role',
      topGap: AppSpacing.s20,
      children: [
        if (candidates == null)
          const Padding(
            padding: EdgeInsets.all(AppSpacing.s16),
            child: Center(child: AppSpinner(size: AppSpinnerSize.lg)),
          )
        else ...[
          for (final (index, candidate) in candidates.take(shown).indexed)
            AppListRow(
              key: ValueKey(candidate.id),
              leading: roleHolderAvatar(context, candidate),
              label: candidate.displayName,
              subtitle: _about(candidate),
              trailing: _AddAction(
                name: candidate.displayName,
                enterAdds: searching && index == 0,
                onAdd: () => widget.onAdd(candidate),
              ),
              // Unasked rows add only from their button, so a stray tap grants nothing.
              onTap: searching ? () => widget.onAdd(candidate) : null,
            ),
          if (candidates.length > shown)
            _ShowMoreRow(
              hidden: candidates.length - shown,
              onTap: () => setState(() => _revealed += _moreRows),
            ),
        ],
      ],
    );
  }
}

/// The members of one kind who hold the role.
class RoleHoldersCard extends StatefulWidget {
  const RoleHoldersCard({
    super.key,
    required this.title,
    required this.holders,
    required this.removable,
    required this.onRemove,
    this.emptyTitle,
  });

  final String title;
  final List<api.UserProfile> holders;

  /// Whether the viewer may take the role from this holder, which the owner's own roles never are.
  final bool Function(api.UserProfile) removable;
  final ValueChanged<api.UserProfile> onRemove;

  /// What the card says when [holders] is empty.
  final String? emptyTitle;

  @override
  State<RoleHoldersCard> createState() => _RoleHoldersCardState();
}

class _RoleHoldersCardState extends State<RoleHoldersCard> {
  int _revealed = 0;

  @override
  Widget build(BuildContext context) {
    final holders = widget.holders;
    final shown = _shownOf(holders.length, _firstRows, _revealed);
    return SettingsSectionCard(
      title: '${widget.title} · ${holders.length}',
      topGap: AppSpacing.s20,
      children: [
        if (widget.emptyTitle case final title? when holders.isEmpty)
          SettingsEmptyState(icon: AppIcons.account, title: title),
        for (final holder in holders.take(shown))
          AppListRow(
            key: ValueKey(holder.id),
            leading: roleHolderAvatar(context, holder),
            label: holder.displayName,
            subtitle: '@${holder.username}',
            trailing: widget.removable(holder)
                ? AppButton(
                    label: 'Remove',
                    semanticLabel: 'Remove ${holder.displayName}',
                    variant: AppButtonVariant.ghost,
                    size: AppButtonSize.sm,
                    onPressed: () => widget.onRemove(holder),
                  )
                : null,
          ),
        if (holders.length > shown)
          _ShowMoreRow(
            hidden: holders.length - shown,
            onTap: () => setState(() => _revealed += _moreRows),
          ),
      ],
    );
  }
}

/// A card's last row, revealing the next rows and saying how many are left.
class _ShowMoreRow extends StatelessWidget {
  const _ShowMoreRow({required this.hidden, required this.onTap});

  final int hidden;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => AppListRow(
    label: 'Show more',
    semanticLabel: 'Show more, $hidden left',
    meta: '$hidden',
    trailing: Icon(
      AppIcons.chevronDown,
      size: AppSizes.icon16,
      color: Theme.of(context).extension<AppTokens>()!.textSecondary,
    ),
    onTap: onTap,
  );
}

/// An Add button on every candidate; Enter in the search adds only the first,
/// so only that row says so, and only where there is a keyboard to press it on.
class _AddAction extends StatelessWidget {
  const _AddAction({
    required this.name,
    required this.enterAdds,
    required this.onAdd,
  });

  final String name;
  final bool enterAdds;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        if (enterAdds && !AppTouchTargets.of(context))
          Text(
            'Enter',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        AppButton(
          label: 'Add',
          size: AppButtonSize.sm,
          semanticLabel: 'Add $name',
          onPressed: onAdd,
        ),
      ],
    );
  }
}
