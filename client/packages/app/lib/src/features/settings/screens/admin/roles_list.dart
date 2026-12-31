// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The role list: highest position first, each role's mark, name and member
/// count, and a drag that reorders the ones below the viewer's highest.
///
/// A pointer drags by a grip that shows on hover; a finger holds the row and
/// moves it (docs/design/desktop-vs-mobile.md, "drag to reorder").
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../permissions.dart' show joinLabels;
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/confirm_dialog.dart';
import '../../../../widgets/hover_reveal.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../channels/widgets/rail_drag_lift.dart';
import '../../../members/providers/member_presence.dart' show membersProvider;
import '../../../members/widgets/role_color.dart';
import '../../widgets/settings_hairline.dart';
import 'role_holder_avatar.dart';

class RolesList extends ConsumerStatefulWidget {
  const RolesList({
    super.key,
    required this.roles,
    required this.selectedId,
    required this.onSelect,
    this.nav = false,
  });

  final List<api.Role> roles;
  final String? selectedId;

  /// Beside the open role: plain rows with the open one marked, rather than a
  /// card of rows that each lead on.
  final bool nav;
  final ValueChanged<String> onSelect;

  @override
  ConsumerState<RolesList> createState() => _RolesListState();
}

class _RolesListState extends ConsumerState<RolesList>
    with GuardedActionState<RolesList> {
  /// The arrangement a drag just produced, shown at once rather than waiting
  /// on the round trip - `category_reorder.dart`'s identical shape for the
  /// same reason: a drag that visibly snapped back while the request was
  /// still in flight would read as broken.
  List<String>? _pendingOrder;

  List<api.Role> get _ordered {
    final pending = _pendingOrder;
    if (pending == null) return widget.roles;
    final byId = {for (final r in widget.roles) r.id: r};
    final named = [
      for (final id in pending)
        if (byId[id] case final r?) r,
    ];
    final namedIds = named.map((r) => r.id).toSet();
    return [
      ...named,
      for (final r in widget.roles)
        if (!namedIds.contains(r.id)) r,
    ];
  }

  Future<void> _reorder(List<String> reorderableIds) async {
    final startedFrom = [
      for (final r in widget.roles)
        if (!r.isEveryone) r.id,
    ];
    setState(
      () => _pendingOrder = [
        ...reorderableIds,
        for (final r in widget.roles)
          if (r.isEveryone) r.id,
      ],
    );
    await guard(
      whatFailed: 'reorder roles',
      action: () => ref
          .read(apiProvider)
          .reorderRoles(reorderableIds, expectedRoleIds: startedFrom),
    );
    if (!mounted) return;
    await _refetchRoles();
    if (mounted) setState(() => _pendingOrder = null);
  }

  /// Reorders after a drop; one that puts a bot's role above another role asks first, since the bot then manages it.
  Future<void> _drop(List<api.Role> roles, int oldIndex, int newIndex) async {
    if (oldIndex == newIndex) return;
    final ids = [for (final r in roles) r.id];
    ids.insert(newIndex, ids.removeAt(oldIndex));
    final gaining = _botRolesGainingReach(roles, ids);
    if (gaining.isNotEmpty &&
        !await _confirmBotReach(roles[oldIndex], gaining)) {
      return;
    }
    await _reorder(ids);
  }

  Future<bool> _confirmBotReach(api.Role moved, List<api.Role> bots) {
    if (bots.contains(moved)) {
      return confirmChoice(
        context,
        title: 'Move ${moved.name} up?',
        message:
            'Bots with this role can then manage roles and members below its new place.',
        confirmLabel: 'Move up',
      );
    }
    final names = joinLabels([for (final r in bots) r.name]);
    return confirmChoice(
      context,
      title: 'Move ${moved.name} below $names?',
      message: 'Bots with $names can then manage this role and its members.',
      confirmLabel: 'Move down',
    );
  }

  /// The dropped order stays on screen until the roles it describes arrive.
  Future<void> _refetchRoles() async {
    try {
      ref.invalidate(rolesProvider);
      await ref.read(rolesProvider.future);
    } on Object catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'The roles refetch after a reorder failed; the pane shows it',
        error,
        stack,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final ladder = ref.watch(roleLadderProvider);
    final touch = AppTouchTargets.of(context);
    final ordered = _ordered;
    final reorderable = ordered.where((r) => !r.isEveryone).toList();
    final canReorder =
        reorderable.length >= 2 && reorderable.any(ladder.reachesRole);
    // `@everyone` keeps the last place whatever is dropped under it.
    final roles = [...reorderable, ...ordered.where((r) => r.isEveryone)];

    final Widget rows = SliverReorderableList(
      itemCount: roles.length,
      proxyDecorator: (child, _, animation) =>
          RailDragLift(animation: animation, child: child),
      onReorderStart: (_) => AppHaptics.impact(),
      onReorderItem: (from, to) => unawaited(
        _drop(reorderable, from, math.min(to, reorderable.length - 1)),
      ),
      itemBuilder: (context, i) => KeyedSubtree(
        key: ValueKey(roles[i].id),
        child: _item(
          roles,
          i,
          movable:
              canReorder &&
              i < reorderable.length &&
              ladder.reachesRole(roles[i]),
          onMove: (step) {
            final to = i + step;
            if (to < 0 || to >= reorderable.length) return;
            unawaited(_drop(reorderable, i, to));
          },
        ),
      ),
    );

    return Column(
      children: [
        if (actionError case final error?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s8,
              0,
              AppSpacing.s8,
              AppSpacing.s8,
            ),
            child: AppErrorState(message: error, onDismiss: clearActionError),
          ),
        Expanded(
          child: CustomScrollView(
            slivers: [
              if (widget.nav)
                SliverPadding(
                  padding: const EdgeInsets.only(right: AppSpacing.s8),
                  sliver: rows,
                )
              else
                DecoratedSliver(
                  decoration: BoxDecoration(
                    color: tokens.surfaceRaised,
                    borderRadius: BorderRadius.circular(AppRadii.card),
                    border: Border.all(color: tokens.borderSubtle),
                  ),
                  sliver: SliverPadding(
                    padding: const EdgeInsets.all(1),
                    sliver: rows,
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    widget.nav ? AppSpacing.s8 : 0,
                    AppSpacing.s8,
                    AppSpacing.s8,
                    AppSpacing.s16 + MediaQuery.paddingOf(context).bottom,
                  ),
                  child: canReorder
                      ? Text(
                          touch
                              ? 'Hold and drag to reorder.'
                              : 'Drag to reorder.',
                          style: AppText.caption.copyWith(
                            color: tokens.textSecondary,
                          ),
                        )
                      : null,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _item(
    List<api.Role> roles,
    int i, {
    required bool movable,
    required ValueChanged<int> onMove,
  }) {
    final role = roles[i];
    Widget row = HoverReveal(
      builder: (context, hovered, _, focused) => _roleRow(
        role,
        gripIndex: movable ? i : null,
        showGrip: hovered || focused,
      ),
    );
    if (!widget.nav) {
      row = _CardedRow(first: i == 0, last: i == roles.length - 1, child: row);
    }
    if (!movable) return row;
    row = _MoveByKeyboard(onMove: onMove, child: row);
    return AppTouchTargets.of(context)
        ? ReorderableDelayedDragStartListener(index: i, child: row)
        : row;
  }

  /// A null [gripIndex] draws the row without a grip, keeping its width.
  Widget _roleRow(
    api.Role role, {
    required int? gripIndex,
    required bool showGrip,
  }) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final bot = _botOf(role);
    final selected = widget.nav && role.id == widget.selectedId;
    final grounds = selected
        ? [tokens.accentSoft]
        : [
            tokens.surfaceBase,
            tokens.surfaceRaised,
            Color.alphaBlend(
              AppRaisedSurfaceScope.wash(tokens, pressed: false),
              tokens.surfaceRaised,
            ),
          ];
    return AppListRow(
      leading: SizedBox.square(
        dimension: AppAvatarSize.s20,
        child: bot != null
            ? roleHolderAvatar(context, bot, size: AppAvatarSize.s20)
            : Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: roleDotColor(role.colour, tokens, grounds),
                    shape: BoxShape.circle,
                  ),
                  child: const SizedBox(width: 10, height: 10),
                ),
              ),
      ),
      label: role.name,
      subtitle: bot?.displayName,
      height: bot == null ? 34 : null,
      selected: selected,
      // Rows stay at their real rank (decision 0092); the bot's name under the role's says whose it is.
      trailing: role.isManagedByBot || role.isBotsRole
          ? const AppBadge(variant: AppBadgeVariant.tag, label: 'Bot')
          : null,
      trailingExtra: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          Text(
            '${role.memberCount}',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
          if (!AppTouchTargets.of(context))
            _grip(gripIndex, showGrip: showGrip, tokens: tokens),
          if (!widget.nav)
            Icon(
              AppIcons.chevronRight,
              size: AppSizes.icon16,
              color: tokens.textSecondary,
            ),
        ],
      ),
      onTap: () => widget.onSelect(role.id),
    );
  }

  api.UserProfile? _botOf(api.Role role) {
    final botId = role.managedBotId;
    if (botId == null) return null;
    final members = ref.watch(membersProvider).valueOrNull;
    return members?.where((m) => m.id == botId).firstOrNull;
  }

  Widget _grip(
    int? index, {
    required bool showGrip,
    required AppTokens tokens,
  }) {
    // A row that cannot be dragged keeps the grip's width so the member counts line up.
    if (index == null) return const SizedBox(width: AppSizes.icon16);
    return ReorderableDragStartListener(
      index: index,
      // Faded in place rather than swapped in, so hovering never changes the row's shape.
      child: AnimatedOpacity(
        opacity: showGrip ? 1 : 0,
        duration: AppMotion.reduced(context, AppMotion.fast),
        child: Icon(
          AppIcons.dragHandle,
          size: AppSizes.icon16,
          color: tokens.textSecondary,
        ),
      ),
    );
  }
}

/// One row of the list's card: a settings card's own row metrics, a hairline
/// above every row but the first, and the card's corners at both ends.
class _CardedRow extends StatelessWidget {
  const _CardedRow({
    required this.first,
    required this.last,
    required this.child,
  });

  final bool first;
  final bool last;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const corner = Radius.circular(AppRadii.card - 1);
    return ClipRRect(
      borderRadius: BorderRadius.vertical(
        top: first ? corner : Radius.zero,
        bottom: last ? corner : Radius.zero,
      ),
      child: AppRaisedSurfaceScope(
        child: AppStrongLabelScope(
          child: AppCardRowScope(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [if (!first) const SettingsHairline(), child],
            ),
          ),
        ),
      ),
    );
  }
}

/// Alt+Up and Alt+Down, and the screen reader's Move up and Move down, move the focused role one place.
class _MoveByKeyboard extends StatelessWidget {
  const _MoveByKeyboard({required this.onMove, required this.child});

  final ValueChanged<int> onMove;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () =>
            onMove(-1),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () =>
            onMove(1),
      },
      child: Semantics(
        customSemanticsActions: {
          const CustomSemanticsAction(label: 'Move up'): () => onMove(-1),
          const CustomSemanticsAction(label: 'Move down'): () => onMove(1),
        },
        child: child,
      ),
    );
  }
}

/// The bot roles [after] (ids, top first) puts above a role they sat below in [before].
List<api.Role> _botRolesGainingReach(
  List<api.Role> before,
  List<String> after,
) {
  final was = {for (final (i, r) in before.indexed) r.id: i};
  final now = {for (final (i, id) in after.indexed) id: i};
  return [
    for (final bot in before)
      if ((bot.isBotsRole || bot.isManagedByBot) &&
          before.any(
            (r) => was[bot.id]! > was[r.id]! && now[bot.id]! < now[r.id]!,
          ))
        bot,
  ];
}
