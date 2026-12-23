// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The palette's committed filters, one chip each under the search field.
/// A chip is its own remove button, reached by Left from the field's start.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/removable_filter_chip.dart';
import '../../messages/providers/message_search_query.dart';
import 'palette_filter_suggestions.dart';

class PaletteFilterChips extends StatefulWidget {
  const PaletteFilterChips({
    super.key,
    required this.filters,
    required this.onRemove,
    required this.onExit,
    this.touch = false,
  });

  final List<SearchFilter> filters;
  final ValueChanged<SearchFilter> onRemove;

  /// Right past the last chip, or removing the only one, goes back to the field.
  final VoidCallback onExit;
  final bool touch;

  @override
  State<PaletteFilterChips> createState() => PaletteFilterChipsState();
}

/// Left arrow at the start of the field focuses the last chip; Left and Right
/// move between chips; Backspace or Delete removes the focused one.
class PaletteFilterChipsState extends State<PaletteFilterChips> {
  final List<FocusNode> _nodes = [];

  /// Takes focus onto the last chip, if there is one.
  void focusLast() => _focus(widget.filters.length - 1);

  void _focus(int index) {
    if (index < 0 || index >= _nodes.length) return widget.onExit();
    _nodes[index].requestFocus();
  }

  void _syncNodes() {
    while (_nodes.length < widget.filters.length) {
      _nodes.add(FocusNode(debugLabel: 'palette-filter-${_nodes.length}'));
    }
    while (_nodes.length > widget.filters.length) {
      _nodes.removeLast().dispose();
    }
  }

  KeyEventResult _onKey(int index, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      _focus(index == 0 ? 0 : index - 1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      _focus(index + 1);
    } else if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete) {
      widget.onRemove(widget.filters[index]);
      // After the rebuild, so the chip before the removed one still exists to take focus.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => mounted ? _focus(index - 1) : null,
      );
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _syncNodes();
    return Wrap(
      spacing: AppSpacing.s8,
      runSpacing: AppSpacing.s8,
      children: [
        for (final (i, filter) in widget.filters.indexed)
          Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: (_, event) => _onKey(i, event),
            child: RemovableFilterChip(
              key: ValueKey('palette-filter-${filter.typed}'),
              icon: searchKeyIcon(filter.key),
              name: filter.key.word,
              value: filter.label ?? filter.value,
              semanticLabel:
                  'Remove filter ${filter.key.word}: '
                  '${filter.label ?? filter.value}',
              focusNode: _nodes[i],
              touch: widget.touch,
              onRemove: () => widget.onRemove(filter),
            ),
          ),
      ],
    );
  }
}
