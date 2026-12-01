// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Presents the options of an [AppControlWithOptions]: the anchored menu on a
/// wide layout and the bottom sheet on a compact one, through the same
/// [ContextMenuRegion] every other menu here uses.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'context_menu_region.dart';
import 'control_flyout_tab.dart';
import 'control_menu_entries.dart';
import 'control_slider_row.dart';
import 'control_swatch_row.dart';
import 'hover_reveal.dart';

/// One row of a control's options menu.
class ControlOption extends ControlOptionEntry {
  const ControlOption({
    required this.label,
    this.icon,
    required this.onSelected,
    this.tone = AppMenuItemTone.normal,
    this.selected = false,
    this.keepOpen = false,
    this.value,
  });

  final String label;

  /// The current choice, drawn secondary at the row's end.
  final String? value;
  final IconData? icon;
  final VoidCallback onSelected;
  final AppMenuItemTone tone;

  /// Marks the current value of a pick-one group; [AppMenuItem] adds the check.
  final bool selected;

  /// Leaves the menu open after the pick, for a row that only reveals more rows.
  final bool keepOpen;
}

/// A hairline between groups of rows.
class ControlOptionDivider extends ControlOptionEntry {
  const ControlOptionDivider();
}

/// A heading over the rows that follow it, to tell several pick-one groups
/// in one menu apart.
class ControlOptionHeading extends ControlOptionEntry {
  const ControlOptionHeading(this.text);

  final String text;
}

/// [child] with a caret and long-press that open [options].
///
/// An empty [options] draws [child] alone, so a caller can pass whatever is
/// currently possible without its own branch.
class ControlOptionsMenu extends StatefulWidget {
  const ControlOptionsMenu({
    super.key,
    required this.child,
    required this.options,
    required this.optionsLabel,
    this.active = false,
    this.destructive = false,
    this.caretHeight = AppSizes.controlMd,
    this.opensAbove = true,
    this.showCaret = true,
    this.reserveCaretSlot = false,
    this.menuWidth = 200,
    this.opensBeside = false,
  });

  /// Draws a [ControlFlyoutTab] after [child] and opens the menu to the right, for a control in a vertical card.
  final bool opensBeside;

  /// False opens the options by long press or right-click alone, for a row
  /// with no width to spare for a caret.
  final bool showCaret;

  /// Leaves the caret's room empty while [options] is empty, so siblings keep their place.
  final bool reserveCaretSlot;

  final Widget child;
  final List<ControlOptionEntry> options;
  final String optionsLabel;
  final bool active;

  /// Draws the caret in the danger outline of a destructive primary, such as a muted mic.
  final bool destructive;

  /// The caret's drawn height, matching a primary shorter than a full chip.
  final double caretHeight;

  /// Wider for options with long labels, such as device names.
  final double menuWidth;

  /// Opens the menu above the control; every caller lives in the bottom dock, which a menu must not cover.
  final bool opensAbove;

  @override
  State<ControlOptionsMenu> createState() => _ControlOptionsMenuState();
}

class _ControlOptionsMenuState extends State<ControlOptionsMenu> {
  final _region = GlobalKey<ContextMenuRegionState>();

  /// Keeps the control's focus and press state when options appear or go, as
  /// the share button does on starting a share with the keyboard.
  final _childKey = GlobalKey();

  /// Lets the caret count as inside the open menu's tap region, so a second press closes it.
  final _group = Object();

  @override
  Widget build(BuildContext context) {
    final child = Listener(
      // The primary is outside the caret's group, so its own press closes an open menu here.
      onPointerDown: (_) => _region.currentState?.close(),
      child: KeyedSubtree(key: _childKey, child: widget.child),
    );
    // Looked up now: the menu reports closing from dispose, when this context can no longer be asked.
    final reveal = HoverRevealScope.maybeOf(context);
    if (widget.opensBeside) return _beside(child, reveal);
    if (widget.options.isEmpty) {
      return widget.showCaret && widget.reserveCaretSlot
          ? AppControlWithOptions(
              onOpenOptions: null,
              reserveSlot: true,
              optionsLabel: widget.optionsLabel,
              child: child,
            )
          : child;
    }
    return ContextMenuRegion(
      key: _region,
      // The wrapped control is already a tab stop, and owns the long-press.
      ownsFocusNode: false,
      enableLongPress: !widget.showCaret,
      opensAbove: widget.opensAbove,
      menuWidth: widget.menuWidth,
      tapRegionGroupId: _group,
      onOpenChanged: (open) => reveal?.pin(open),
      itemsBuilder: _items,
      child: widget.showCaret
          ? TapRegion(
              groupId: _group,
              child: AppControlWithOptions(
                active: widget.active,
                destructive: widget.destructive,
                visualHeight: widget.caretHeight,
                optionsLabel: widget.optionsLabel,
                onOpenOptions: () => _region.currentState?.toggle(),
                child: child,
              ),
            )
          : child,
    );
  }

  Widget _beside(Widget child, HoverRevealScope? reveal) {
    if (widget.options.isEmpty) {
      return _sideRow(
        child,
        const ControlFlyoutTab(label: '', onPressed: null),
      );
    }
    return ContextMenuRegion(
      key: _region,
      ownsFocusNode: false,
      opensBeside: true,
      // The tab's hit box runs past its drawn chip; the menu sits a gap off the chip.
      besideGap:
          AppSpacing.s4 -
          (flyoutTabWidth(context) - AppSpacing.s4 - kFlyoutTabChip),
      menuWidth: widget.menuWidth,
      tapRegionGroupId: _group,
      onOpenChanged: (open) => reveal?.pin(open),
      itemsBuilder: _items,
      child: _sideRow(
        child,
        TapRegion(
          groupId: _group,
          child: ControlFlyoutTab(
            label: widget.optionsLabel,
            active: widget.active,
            onPressed: () => _region.currentState?.toggle(),
          ),
        ),
      ),
    );
  }

  Widget _sideRow(Widget child, Widget tab) =>
      Row(mainAxisSize: MainAxisSize.min, children: [child, tab]);

  List<Widget> _items(BuildContext context, VoidCallback close) => [
    for (final entry in widget.options)
      ...controlOptionRows(context, entry, close, widget.menuWidth),
  ];
}

/// The menu rows [entry] draws, shared by every menu that lists control options.
List<Widget> controlOptionRows(
  BuildContext context,
  ControlOptionEntry entry,
  VoidCallback close,
  double menuWidth,
) {
  if (entry is ControlSwatchGroup) {
    return [
      if (entry.heading case final heading?) AppMenuLabel(heading),
      ControlSwatchRow(swatches: entry.swatches, close: close),
    ];
  }
  if (entry is ControlSliderGroup) {
    return [AppMenuLabel(entry.heading), ControlSliderRow(group: entry)];
  }
  if (entry is ControlSubmenu) return [_submenuRow(entry, close, menuWidth)];
  if (entry is ControlSegmented) {
    return [
      AppMenuSegmentedRow(
        label: entry.label,
        note: entry.note,
        options: entry.options,
        selectedIndex: entry.selectedIndex,
        onSelected: entry.onSelected,
      ),
    ];
  }
  if (entry is ControlSwitch) {
    return [
      AppMenuSwitchRow(
        label: entry.label,
        value: entry.value,
        onChanged: entry.onChanged,
      ),
    ];
  }
  if (entry is ControlInline) {
    return [AppMenuControl(child: Builder(builder: entry.builder))];
  }
  if (entry is ControlOptionHeading) return [AppMenuLabel(entry.text)];
  if (entry is ControlOptionDivider) return const [AppMenuDivider()];
  return _itemRows(context, entry as ControlOption, close);
}

Widget _submenuRow(ControlSubmenu entry, VoidCallback close, double menuWidth) {
  final value = entry.value;
  return AppSubmenuItem(
    label: entry.label,
    leading: entry.icon,
    trailing: value == null ? null : AppMenuValue(value),
    panelWidth: menuWidth,
    itemsBuilder: (context) => [
      if (entry.panel case final panel?)
        panel(context, close)
      else
        for (final option in entry.options)
          ..._itemRows(context, option, close),
    ],
  );
}

List<Widget> _itemRows(
  BuildContext context,
  ControlOption option,
  VoidCallback close,
) => [
  AppMenuItem(
    label: option.label,
    leading: option.icon,
    tone: option.tone,
    selected: option.selected,
    trailing: option.value == null ? null : AppMenuValue(option.value!),
    onTap: () {
      if (!option.keepOpen) close();
      option.onSelected();
    },
  ),
];
