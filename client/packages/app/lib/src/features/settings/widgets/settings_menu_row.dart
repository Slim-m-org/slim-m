// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A settings row with all its actions in one menu, which the kebab, a
/// right-click and a long-press open (`docs/design/desktop-vs-mobile.md`, rule 1).
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/context_menu_region.dart';

class SettingsMenuRow extends StatefulWidget {
  const SettingsMenuRow({
    super.key,
    required this.semanticLabel,
    required this.itemsBuilder,
    required this.builder,
  });

  /// The kebab's accessible name, such as "Manage helper".
  final String semanticLabel;

  /// [anchor] is the kebab, for a popover that one of the items opens.
  final List<Widget> Function(VoidCallback close, BuildContext anchor)
  itemsBuilder;

  /// Lays the row out around its kebab.
  final Widget Function(BuildContext context, Widget kebab) builder;

  @override
  State<SettingsMenuRow> createState() => _SettingsMenuRowState();
}

class _SettingsMenuRowState extends State<SettingsMenuRow> {
  final _menu = GlobalKey<ContextMenuRegionState>();
  final _kebab = GlobalKey();

  /// Lets a second press on the kebab count as inside the open menu, so it closes it.
  final _menuGroup = Object();

  // Anchored under the button: the region's own default would land at the row's left edge, a screen away from it.
  Offset? _below() {
    final box = _kebab.currentContext?.findRenderObject() as RenderBox?;
    return box?.localToGlobal(Offset(0, box.size.height));
  }

  @override
  Widget build(BuildContext context) => ContextMenuRegion(
    key: _menu,
    itemsBuilder: (_, close) =>
        widget.itemsBuilder(close, _kebab.currentContext ?? context),
    // The kebab is already this row's tab stop.
    ownsFocusNode: false,
    menuWidth: 240,
    tapRegionGroupId: _menuGroup,
    child: widget.builder(
      context,
      TapRegion(
        groupId: _menuGroup,
        child: AppIconButton(
          key: _kebab,
          icon: AppIcons.moreVertical,
          semanticLabel: widget.semanticLabel,
          size: AppIconButtonSize.sm,
          onPressed: () => _menu.currentState?.toggle(at: _below()),
        ),
      ),
    ),
  );
}
