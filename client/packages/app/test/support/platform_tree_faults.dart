// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the Windows and macOS engines refuse in a semantics tree; see docs/design/screen-reader-tree.md.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every node no parent lists in reading order, or more than one does. One such node freezes the platform's whole tree.
List<String> platformTreeFaults(WidgetTester tester) {
  final faults = <String>[];
  void visitOwner(PipelineOwner owner) {
    final root = owner.semanticsOwner?.rootSemanticsNode;
    if (root != null) faults.addAll(_faultsUnder(root));
    owner.visitChildren(visitOwner);
  }

  visitOwner(tester.binding.rootPipelineOwner);
  return faults;
}

List<String> _faultsUnder(SemanticsNode root) {
  final kept = <SemanticsNode>{};
  void keep(SemanticsNode node) {
    if (node.isMergedIntoParent || !kept.add(node)) return;
    node.visitChildren((child) {
      keep(child);
      return true;
    });
  }

  final parents = <SemanticsNode, List<int>>{};
  void list(SemanticsNode node) {
    for (final child in node.debugListChildrenInOrder(
      DebugSemanticsDumpOrder.traversalOrder,
    )) {
      final listedBy = parents.putIfAbsent(child, () => [])..add(node.id);
      if (listedBy.length == 1) list(child);
    }
  }

  keep(root);
  list(root);
  return [
    for (final node in kept)
      if (node != root && !parents.containsKey(node))
        'node ${node.id} "${_label(node)}" is under no parent',
    for (final MapEntry(key: node, value: listedBy) in parents.entries)
      if (listedBy.length > 1)
        'node ${node.id} "${_label(node)}" is under $listedBy',
  ];
}

String _label(SemanticsNode node) {
  final labels = <String>[];
  void visit(SemanticsNode at) {
    if (at.label.isNotEmpty) labels.add(at.label);
    at.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(node);
  return labels.join(' / ');
}
