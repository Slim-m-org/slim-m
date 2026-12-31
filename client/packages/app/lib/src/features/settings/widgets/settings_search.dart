// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Settings search: the field above the settings nav, its results, and the
/// highlight that walks someone from a result to the row it named.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/settings_index.dart';

/// The label of the row a search result just opened, for that row to find.
class SettingsHighlight extends InheritedNotifier<ValueNotifier<String?>> {
  const SettingsHighlight({
    super.key,
    required ValueNotifier<String?> super.notifier,
    required super.child,
  });

  static ValueNotifier<String?>? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsHighlight>()?.notifier;
}

/// Wraps a settings row: when search opens it, scrolls it into view and
/// briefly tints it so the eye lands on the setting it searched for. While it
/// is lit it stays in view, also when something above it loads.
class SettingsHighlightTarget extends StatefulWidget {
  const SettingsHighlightTarget({
    super.key,
    required this.label,
    required this.child,
  });

  final String? label;
  final Widget child;

  @override
  State<SettingsHighlightTarget> createState() =>
      _SettingsHighlightTargetState();
}

class _SettingsHighlightTargetState extends State<SettingsHighlightTarget> {
  static const _hold = Duration(milliseconds: 1400);
  static const _alignment = 0.3;
  bool _lit = false;
  Timer? _fade;

  /// Where the scroll view had to be to show the row, when it was last moved there.
  double? _place;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final highlight = SettingsHighlight.maybeOf(context);
    if (highlight == null || widget.label == null) return;
    if (highlight.value != widget.label || _lit) return;
    _lit = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _follow(Duration.zero);
      _fade = Timer(_hold, () {
        if (!mounted) return;
        setState(() => _lit = false);
        if (highlight.value == widget.label) highlight.value = null;
      });
    });
  }

  /// Looks again after every frame drawn while the row is lit.
  void _follow(Duration _) {
    if (!mounted || !_lit) return;
    final row = context.findRenderObject()!;
    final place = RenderAbstractViewport.maybeOf(
      row,
    )?.getOffsetToReveal(row, _alignment).offset;
    if (_place == null || place != _place) {
      _place = place;
      unawaited(
        Scrollable.ensureVisible(
          context,
          alignment: _alignment,
          duration: AppMotion.reduced(context, AppMotion.base),
        ),
      );
    }
    WidgetsBinding.instance.addPostFrameCallback(_follow);
  }

  @override
  void dispose() {
    _fade?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return AnimatedContainer(
      duration: AppMotion.reduced(context, AppMotion.slow),
      decoration: BoxDecoration(
        color: _lit
            ? tokens.accentSoft
            : tokens.accentSoft.withValues(alpha: 0),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: widget.child,
    );
  }
}

/// The search field over [child] (the nav), swapped for results while typing.
class SettingsSearchArea extends StatefulWidget {
  const SettingsSearchArea({
    super.key,
    required this.controller,
    required this.entries,
    required this.paneLabels,
    required this.onOpen,
    required this.padding,
    required this.child,
  });

  /// Owned by the caller, so typed text outlives a change of layout.
  final TextEditingController controller;
  final List<SettingsEntry> entries;

  /// Pane id to its nav label, so a result can say which section it is in.
  final Map<String, String> paneLabels;
  final ValueChanged<SettingsEntry> onOpen;
  final EdgeInsets padding;
  final Widget child;

  @override
  State<SettingsSearchArea> createState() => _SettingsSearchAreaState();
}

class _SettingsSearchAreaState extends State<SettingsSearchArea> {
  TextEditingController get _controller => widget.controller;
  late List<SettingsEntry> _results = searchSettings(
    _controller.text,
    widget.entries,
  );
  int _cursor = 0;
  final _rowKeys = <int, GlobalKey>{};

  void _search(String query) => setState(() {
    _results = searchSettings(query, widget.entries);
    _cursor = 0;
  });

  void _moveCursor(int step) {
    setState(() => _cursor = (_cursor + step) % _results.length);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _rowKeys[_cursor]?.currentContext;
      if (row != null && row.mounted) unawaited(Scrollable.ensureVisible(row));
    });
  }

  void _clear() {
    _controller.clear();
    _search('');
  }

  void _open(SettingsEntry entry) {
    _clear();
    widget.onOpen(entry);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape && _controller.text.isNotEmpty) {
      _clear();
      return KeyEventResult.handled;
    }
    if (_results.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveCursor(1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _moveCursor(-1);
    } else if (key == LogicalKeyboardKey.enter) {
      _open(_results[_cursor]);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final searching = _controller.text.trim().isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: widget.padding.copyWith(bottom: AppSpacing.s8),
          child: Focus(
            onKeyEvent: _onKey,
            child: AppInput(
              key: const Key('settings-search'),
              controller: _controller,
              placeholder: 'Search settings',
              icon: Icon(
                AppIcons.search,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
              size: AppTouchTargets.of(context)
                  ? AppInputSize.lg
                  : AppInputSize.sm,
              semanticLabel: 'Search settings',
              onChanged: _search,
            ),
          ),
        ),
        Expanded(
          child: !searching
              ? widget.child
              : _results.isEmpty
              ? Padding(
                  padding: widget.padding,
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      'No settings match',
                      style: AppText.caption.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  ),
                )
              : _resultList(),
        ),
      ],
    );
  }

  Widget _resultList() => ListView(
    padding: widget.padding.copyWith(top: 0),
    // Every row stays built so the cursor can scroll to one far below the fold.
    scrollCacheExtent: const ScrollCacheExtent.pixels(100000),
    children: [
      Semantics(
        liveRegion: true,
        label: _results.length == 1 ? '1 result' : '${_results.length} results',
        child: const SizedBox(width: 1, height: 1),
      ),
      for (final (i, entry) in _results.indexed)
        KeyedSubtree(
          key: _rowKeys.putIfAbsent(i, GlobalKey.new),
          child: AppListRow(
            key: ValueKey('settings-result-${entry.pane}-${entry.label}'),
            label: entry.label,
            subtitle: _where(entry),
            selected: i == _cursor,
            onTap: () => _open(entry),
          ),
        ),
    ],
  );

  String _where(SettingsEntry entry) {
    final section = entry.place ?? widget.paneLabels[entry.pane] ?? entry.pane;
    final description = entry.description;
    return description == null ? section : '$section · $description';
  }
}
