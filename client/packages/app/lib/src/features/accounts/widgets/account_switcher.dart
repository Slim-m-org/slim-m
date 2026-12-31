// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rail header's server switcher: tap the server's name to change server.
/// A menu on a wide window, a sheet on a compact one (desktop-vs-mobile rule 2).
/// See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/anchored_menu.dart';
import '../../../widgets/animated_menu_portal.dart';
import '../../../widgets/context_menu_region.dart';
import '../../../widgets/menu_outcome.dart';
import '../../../widgets/run_guarded.dart';
import '../../messages/widgets/mark_read_action.dart';
import '../providers/account_host.dart';
import '../providers/account_providers.dart';
import 'account_server_label.dart';
import '../../space_list/providers/space_list_providers.dart';
import '../../space_list/widgets/offered_space_row.dart';
import 'account_unread_badge.dart';
import 'sign_out_confirm.dart';

/// Wraps the header's server identity. With no account host it is just [child].
class AccountSwitcherTrigger extends ConsumerStatefulWidget {
  const AccountSwitcherTrigger({super.key, required this.child});

  final Widget child;

  static const Key triggerKey = Key('account_switcher_trigger');

  @override
  ConsumerState<AccountSwitcherTrigger> createState() =>
      _AccountSwitcherTriggerState();
}

class _AccountSwitcherTriggerState
    extends ConsumerState<AccountSwitcherTrigger> {
  final _controller = AnimatedMenuController();

  void _open(BuildContext context) {
    if (MediaQuery.sizeOf(context).width < kCompactWidth) {
      unawaited(
        showAppSheet<void>(
          context,
          bare: true,
          builder: (sheetContext) => SafeArea(
            top: false,
            child: AccountSwitcherMenu(
              onDone: () => dismissAppSheet<void>(sheetContext),
            ),
          ),
        ),
      );
    } else {
      _controller.toggle();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(accountHostProvider) == null) return widget.child;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final elsewhere = ref.watch(
      accountsSnapshotProvider.select((s) => s.unreadElsewhere),
    );
    return AnchoredMenu(
      controller: _controller,
      targetAnchor: Alignment.bottomLeft,
      followerAnchor: Alignment.topLeft,
      menu: AccountSwitcherMenu(onDone: _controller.hide),
      child: Semantics(
        button: true,
        label: 'Switch Space',
        excludeSemantics: true,
        onTap: () => _open(context),
        child: GestureDetector(
          key: AccountSwitcherTrigger.triggerKey,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            AppHaptics.selection();
            _open(context);
          },
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(child: widget.child),
                if (elsewhere.any)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.s8,
                    ),
                    child: AccountUnreadBadge(unread: elsewhere),
                  ),
                Icon(
                  AppIcons.serverSwitcher,
                  size: AppSizes.icon16,
                  color: tokens.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The servers this device is signed into, and the ways to add or leave one.
class AccountSwitcherMenu extends ConsumerWidget {
  const AccountSwitcherMenu({super.key, required this.onDone});

  final VoidCallback onDone;

  static const Key addKey = Key('account_switcher_add');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final host = ref.watch(accountHostProvider);
    final snapshot = ref.watch(accountsSnapshotProvider);
    final keeper = ref.watch(spaceListProvider);
    return AppSheetMenu(
      width: 300,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: AppMenuLabel('Spaces'),
        ),
        for (final entry in snapshot.entries)
          _ServerRow(
            entry: entry,
            onSelect: () {
              onDone();
              unawaited(host?.switchTo(entry.account.origin));
            },
            onSignOut: () {
              // The menu's own context goes with it; the navigator outlives it for the question.
              final navigator = Navigator.of(context);
              onDone();
              unawaited(_signOut(navigator.context, host, entry));
            },
          ),
        if (host != null && keeper != null) ...[
          for (final space in keeper.signedOutElsewhere)
            OfferedSpaceRow(
              space: space,
              keeper: keeper,
              host: host,
              onDone: onDone,
              removedElsewhere: true,
            ),
          for (final space in keeper.offered)
            OfferedSpaceRow(
              space: space,
              keeper: keeper,
              host: host,
              onDone: onDone,
            ),
          SpaceListState(keeper),
        ],
        const AppMenuDivider(),
        AppMenuItem(
          key: addKey,
          label: 'Add a Space',
          leading: AppIcons.add,
          onTap: () {
            onDone();
            unawaited(host?.beginAdd());
          },
        ),
      ],
    );
  }
}

/// Asks first while [entry]'s own store holds an unsent message, not the store on screen.
Future<void> _signOut(
  BuildContext context,
  AccountHost? host,
  AccountEntry entry,
) async {
  await askAndSignOut(
    context,
    entry.container.read,
    ({required deleteTrial}) async =>
        await host?.signOut(entry.account.origin, deleteTrial: deleteTrial) ??
        true,
  );
}

class _ServerRow extends StatelessWidget {
  const _ServerRow({
    required this.entry,
    required this.onSelect,
    required this.onSignOut,
  });

  final AccountEntry entry;
  final VoidCallback onSelect;
  final VoidCallback onSignOut;

  String get _subtitle {
    if (!entry.signedIn) return 'Signed out';
    if (entry.inCall) return 'In a call';
    return entry.account.serverUrl.host;
  }

  @override
  Widget build(BuildContext context) {
    return ServerIdentity(
      entry: entry,
      builder: (context, name, iconUpdatedAt) => _MarkReadMenu(
        entry: entry,
        child: AppListRow(
          label: name,
          subtitle: _subtitle,
          selected: entry.active,
          stateDescription: entry.active ? 'Current Space' : null,
          leading: ServerIconTile(
            entry: entry,
            name: name,
            iconUpdatedAt: iconUpdatedAt,
            size: AppSizes.icon20,
          ),
          trailing: entry.active
              ? null
              : AccountUnreadBadge(unread: entry.unread),
          trailingExtra: AppIconButton(
            icon: AppIcons.signOut,
            semanticLabel: entry.signedIn
                ? 'Sign out of $name'
                : 'Remove $name',
            size: AppIconButtonSize.sm,
            onPressed: onSignOut,
          ),
          onTap: onSelect,
        ),
      ),
    );
  }
}

/// Right-click or long-press on a server: "Mark as read" clears it without switching to it.
class _MarkReadMenu extends StatelessWidget {
  const _MarkReadMenu({required this.entry, required this.child});

  final AccountEntry entry;
  final Widget child;

  static const itemKey = Key('account_switcher_mark_read');

  Future<void> _markRead(BuildContext context) async {
    final failure = await runGuarded(
      whatFailed: 'mark this server read',
      action: () => markAccountRead(entry.container),
    );
    if (failure != null && context.mounted) showMenuFailure(context, failure);
  }

  @override
  Widget build(BuildContext context) {
    if (!entry.signedIn) return child;
    return ContextMenuRegion(
      // AppListRow is already its own tab stop; see ContextMenuFocus.ownsFocusNode.
      ownsFocusNode: false,
      itemsBuilder: (menuContext, close) => [
        AppMenuItem(
          key: itemKey,
          label: 'Mark as read',
          leading: AppIcons.check,
          onTap: entry.unread.any
              ? () {
                  close();
                  unawaited(_markRead(context));
                }
              : null,
        ),
      ],
      child: child,
    );
  }
}
