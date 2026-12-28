// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Finds a tappable semantics node that stands for more than one control.
///
/// A `Semantics(button: true)` with no node of its own merges upward, and with
/// no other plain row beside it the whole page becomes one button that a
/// screen reader reads out and a tap anywhere on it presses. Give such a row
/// `container: true`.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Taller than any row, card or tile that is one control.
const _tallest = 200.0;

/// How much a control's own row may add to its height: insets and a caption.
const _slack = 48.0;

/// What is wrong in the current frame, one line for each node.
List<String> swallowedControls(WidgetTester tester) {
  final controls = <SemanticsNode, List<RenderBox>>{};
  final problems = <String>{};
  for (final element in tester.allElements) {
    final widget = element.widget;
    if (widget is! Semantics) continue;
    final says = widget.properties;
    final control =
        (says.button ?? false) ||
        (says.slider ?? false) ||
        (says.textField ?? false) ||
        says.toggled != null ||
        says.checked != null;
    final box = element.renderObject;
    if (!control || box is! RenderBox || !box.attached || !box.hasSize) {
      continue;
    }
    final node = _nodeOf(box);
    if (node != null && !_excluded(element)) (controls[node] ??= []).add(box);
  }
  for (final MapEntry(key: node, value: boxes) in controls.entries) {
    if (!node.getSemanticsData().hasAction(SemanticsAction.tap)) continue;
    final apart = [
      for (final box in boxes)
        if (!boxes.any((other) => other != box && _within(box, other))) box,
    ];
    final height = node.rect.height;
    final own = apart.map((b) => b.size.height).reduce((a, b) => a > b ? a : b);
    final label = node.label.replaceAll('\n', ' / ');
    if (apart.length > 1) {
      problems.add('"$label" is ${apart.length} controls in one node');
    } else if (height > _tallest || height > own + _slack) {
      problems.add(
        '"$label" is ${height.round()} high, its control ${own.round()}',
      );
    }
  }
  return problems.toList();
}

/// The node [box] ended up in: its own, or the nearest one above.
///
/// Null once that node left the tree: a page a modal covers keeps the nodes it had before.
SemanticsNode? _nodeOf(RenderObject box) {
  for (RenderObject? at = box; at != null; at = at.parent) {
    if (at.debugSemantics case final node?) return node.attached ? node : null;
  }
  return null;
}

bool _within(RenderObject box, RenderObject ancestor) {
  for (RenderObject? at = box.parent; at != null; at = at.parent) {
    if (at == ancestor) return true;
  }
  return false;
}

/// Hidden on purpose: behind an exclusion, off stage, or another control's.
bool _excluded(Element element) {
  var hidden = false;
  element.visitAncestorElements((above) {
    final widget = above.widget;
    hidden =
        (widget is ExcludeSemantics && widget.excluding) ||
        (widget is Semantics && widget.excludeSemantics) ||
        (widget is Offstage && widget.offstage);
    return !hidden;
  });
  return hidden;
}
