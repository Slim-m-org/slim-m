// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The underlined tabs of a settings page (a page of Space settings, a role, a module).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:slimm_design_system/design_system.dart';

/// The line under the tabs, which the content's gap is measured from.
const settingsTabRuleKey = Key('settings-tab-rule');

/// Arrow keys, Home and End walk the tabs, Enter and Space open one: opening
/// may ask about unsaved changes, so moving the focus alone opens nothing.
class SettingsTabStrip<T> extends StatefulWidget {
  const SettingsTabStrip({
    super.key,
    required this.tabs,
    required this.selected,
    required this.onSelected,
    this.inset = AppSpacing.s24,
    this.ruleInset = 0,
  });

  /// The content's own side inset, which the labels line up with.
  final double inset;

  /// How far the line under the tabs stays from both sides.
  final double ruleInset;

  /// Label per tab, in display order.
  final List<(T, String)> tabs;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  State<SettingsTabStrip<T>> createState() => _SettingsTabStripState<T>();
}

class _SettingsTabStripState<T> extends State<SettingsTabStrip<T>> {
  final _nodes = <T, FocusNode>{};

  FocusNode _node(T tab) => _nodes.putIfAbsent(tab, FocusNode.new);

  @override
  void initState() {
    super.initState();
    _showSelected();
  }

  @override
  void didUpdateWidget(SettingsTabStrip<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected) _showSelected();
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// A link may open the last tab of a strip wider than the phone.
  void _showSelected() => WidgetsBinding.instance.addPostFrameCallback((_) {
    final tab = _nodes[widget.selected]?.context;
    if (!mounted || tab == null || !tab.mounted) return;
    unawaited(
      Scrollable.ensureVisible(
        tab,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ),
    );
  });

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final last = widget.tabs.length - 1;
    final at = widget.tabs.indexWhere((tab) => _node(tab.$1).hasFocus);
    if (at < 0) return KeyEventResult.ignored;
    final next = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowRight => at == last ? 0 : at + 1,
      LogicalKeyboardKey.arrowLeft => at == 0 ? last : at - 1,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => last,
      _ => null,
    };
    if (next == null) return KeyEventResult.ignored;
    _node(widget.tabs[next].$1).requestFocus();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onKey,
          child: Padding(
            // Less the focus ring's 4 per side, so the labels line up with the cards below.
            padding: EdgeInsets.symmetric(
              horizontal: widget.inset - AppSpacing.s4,
            ),
            // Scrolls rather than wraps: several labels plus a live count may not fit a phone's width.
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Semantics(
                  role: SemanticsRole.tabBar,
                  container: true,
                  explicitChildNodes: true,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: AppSpacing.s12,
                    children: [
                      for (final (tab, label) in widget.tabs)
                        _label(context, tab, label),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        Container(
          key: settingsTabRuleKey,
          height: 1,
          margin: EdgeInsets.symmetric(horizontal: widget.ruleInset),
          color: tokens.borderSubtle,
        ),
      ],
    );
  }

  Widget _label(BuildContext context, T tab, String label) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final isSelected = widget.selected == tab;
    return Semantics(
      role: SemanticsRole.tab,
      container: true,
      child: FocusableTapTarget(
        focusNode: _node(tab),
        onTap: () => widget.onSelected(tab),
        semanticLabel: label,
        selected: isSelected,
        builder: (context, focused, hovered) => DecoratedBox(
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: isSelected ? tokens.accent : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Padding(
            // The focus ring's own gap and stroke take the other four.
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.s8),
            child: ExcludeSemantics(
              child: Text(
                label,
                style: AppText.ui.copyWith(
                  color: isSelected ? tokens.textPrimary : tokens.textSecondary,
                  fontWeight: isSelected
                      ? AppWeights.medium
                      : AppWeights.regular,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
