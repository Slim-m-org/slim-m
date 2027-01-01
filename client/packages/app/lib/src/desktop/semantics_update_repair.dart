// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Makes every semantics update one the macOS and Windows engine accepts.
///
/// Why, and when this can go: `docs/os_backlog/macos_backlog.md`.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'semantics_overlay_room.dart';

typedef _Send =
    void Function(
      ui.SemanticsUpdateBuilder to,
      Int32List children,
      ui.Rect rect,
      Float64List transform,
    );

typedef SemanticsNodeUpdate = ({
  Int32List children,
  SemanticsPlace place,
  _Send send,
});

const _root = 0;

/// What to send: [detach] first and on its own when it is not empty, then [nodes].
///
/// A [missing] node was listed but never sent. A [misplaced] one has a new parent,
/// but its data still gives its place within the old one.
typedef RepairedUpdate = ({
  Map<int, List<int>> detach,
  Map<int, List<int>> nodes,
  Set<int> missing,
  Set<int> misplaced,
});

/// One view's tree as the engine holds it, and the last data seen per node.
class SemanticsTreeRepair {
  final _known = <int, SemanticsNodeUpdate>{};
  final _children = <int, List<int>>{};
  final _parents = <int, int>{};
  final _room = OverlayRoom();

  void send(int id, List<int> children, ui.SemanticsUpdateBuilder to) {
    final (:place, :send, children: _) = _known[id]!;
    send(
      to,
      Int32List.fromList(children),
      _room.rect(id, place.rect),
      _room.transform(id, place.transform),
    );
  }

  /// Takes over [update]; [isAlive] says whether the framework still has a node.
  RepairedUpdate plan(
    Map<int, SemanticsNodeUpdate> update, {
    required bool Function(int id) isAlive,
  }) {
    // Kept while unlisted but alive: the framework may list one again without sending it.
    _known.removeWhere((id, _) => !_children.containsKey(id) && !isAlive(id));
    _known.addAll(update);
    final nodes = <int, List<int>>{};
    final missing = <int>{};
    final misplaced = <int>{};
    final moved = <int>{};
    final children = <int, List<int>>{};
    final parents = <int, int>{};
    final reached = {_root};

    final pending = [(id: _root, isNew: !_children.containsKey(_root))];
    while (pending.isNotEmpty) {
      final (:id, :isNew) = pending.removeLast();
      final data = _known[id];
      if (data == null) continue;
      final kept = <int>[];
      for (final child in data.children) {
        if (!_known.containsKey(child)) {
          missing.add(child);
        } else if (reached.add(child)) {
          kept.add(child);
          parents[child] = id;
          final before = _parents[child];
          if (before != null && before != id) moved.add(child);
          if (before != id && !update.containsKey(child)) misplaced.add(child);
          pending.add((id: child, isNew: isNew || before != id));
        }
      }
      children[id] = kept;
      if (isNew || update.containsKey(id) || !_same(kept, _children[id])) {
        nodes[id] = kept;
      }
    }

    final detach = _detachFirst(moved);
    _children
      ..clear()
      ..addAll(children);
    _parents
      ..clear()
      ..addAll(parents);
    final refit = _room.fit(
      {for (final e in update.entries) e.key: e.value.place},
      parents: _parents,
      children: _children,
      placeOf: (id) => _known[id]!.place,
    );
    for (final id in refit) {
      nodes[id] ??= _children[id]!;
    }
    return (
      detach: detach,
      nodes: nodes,
      missing: missing,
      misplaced: misplaced,
    );
  }

  /// The engine cannot move a node out of a subtree that moves as well, so then all of them leave first.
  Map<int, List<int>> _detachFirst(Set<int> moved) {
    bool isInMoved(int? id) {
      for (var at = id; at != null; at = _parents[at]) {
        if (moved.contains(at)) return true;
      }
      return false;
    }

    if (!moved.any((id) => isInMoved(_parents[id]))) return const {};
    return {
      for (final id in moved)
        if (!isInMoved(_parents[id]))
          _parents[id]!: [
            for (final child in _children[_parents[id]]!)
              if (!moved.contains(child)) child,
          ],
    };
  }

  static bool _same(List<int> a, List<int>? b) {
    if (b == null || a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Collects an update and hands it over repaired.
class RepairingSemanticsUpdateBuilder implements ui.SemanticsUpdateBuilder {
  RepairingSemanticsUpdateBuilder({required this.create, required this.repair});

  final ui.SemanticsUpdateBuilder Function() create;

  /// Fills the builder that is sent, after sending what has to go before it.
  final void Function(
    Map<int, SemanticsNodeUpdate> update,
    ui.SemanticsUpdateBuilder to,
  )
  repair;

  final _nodes = <int, SemanticsNodeUpdate>{};
  late final _to = create();

  @override
  void updateCustomAction({
    required int id,
    String? label,
    String? hint,
    int overrideId = -1,
  }) => _to.updateCustomAction(
    id: id,
    label: label,
    hint: hint,
    overrideId: overrideId,
  );

  @override
  ui.SemanticsUpdate build() {
    repair(_nodes, _to);
    return _to.build();
  }

  @override
  void updateNode({
    required int id,
    required ui.SemanticsFlags flags,
    required int actions,
    required int maxValueLength,
    required int currentValueLength,
    required int textSelectionBase,
    required int textSelectionExtent,
    required int platformViewId,
    required int scrollChildren,
    required int scrollIndex,
    required int traversalParent,
    required double scrollPosition,
    required double scrollExtentMax,
    required double scrollExtentMin,
    required ui.Rect rect,
    required String identifier,
    required String label,
    required List<ui.StringAttribute> labelAttributes,
    required String value,
    required List<ui.StringAttribute> valueAttributes,
    required String increasedValue,
    required List<ui.StringAttribute> increasedValueAttributes,
    required String decreasedValue,
    required List<ui.StringAttribute> decreasedValueAttributes,
    required String hint,
    required List<ui.StringAttribute> hintAttributes,
    required String tooltip,
    required ui.TextDirection? textDirection,
    required Float64List transform,
    required Float64List hitTestTransform,
    required Int32List childrenInTraversalOrder,
    required Int32List childrenInHitTestOrder,
    required Int32List additionalActions,
    int headingLevel = 0,
    String linkUrl = '',
    ui.SemanticsRole role = ui.SemanticsRole.none,
    required List<String>? controlsNodes,
    ui.SemanticsValidationResult validationResult =
        ui.SemanticsValidationResult.none,
    ui.SemanticsHitTestBehavior hitTestBehavior =
        ui.SemanticsHitTestBehavior.defer,
    required ui.SemanticsInputType inputType,
    required ui.Locale? locale,
    required String minValue,
    required String maxValue,
  }) => _nodes[id] = (
    children: childrenInTraversalOrder,
    // A node with a traversal parent of its own is what an overlay draws.
    place: (
      rect: rect,
      transform: transform,
      overlaid: traversalParent != -1,
      speaks: actions != 0 || '$label$value$hint$tooltip'.isNotEmpty,
    ),
    send: (to, children, rect, transform) => to.updateNode(
      id: id,
      flags: flags,
      actions: actions,
      maxValueLength: maxValueLength,
      currentValueLength: currentValueLength,
      textSelectionBase: textSelectionBase,
      textSelectionExtent: textSelectionExtent,
      platformViewId: platformViewId,
      scrollChildren: scrollChildren,
      scrollIndex: scrollIndex,
      traversalParent: traversalParent,
      scrollPosition: scrollPosition,
      scrollExtentMax: scrollExtentMax,
      scrollExtentMin: scrollExtentMin,
      rect: rect,
      identifier: identifier,
      label: label,
      labelAttributes: labelAttributes,
      value: value,
      valueAttributes: valueAttributes,
      increasedValue: increasedValue,
      increasedValueAttributes: increasedValueAttributes,
      decreasedValue: decreasedValue,
      decreasedValueAttributes: decreasedValueAttributes,
      hint: hint,
      hintAttributes: hintAttributes,
      tooltip: tooltip,
      textDirection: textDirection,
      transform: transform,
      hitTestTransform: hitTestTransform,
      childrenInTraversalOrder: children,
      childrenInHitTestOrder: childrenInHitTestOrder,
      additionalActions: additionalActions,
      headingLevel: headingLevel,
      linkUrl: linkUrl,
      role: role,
      controlsNodes: controlsNodes,
      validationResult: validationResult,
      hitTestBehavior: hitTestBehavior,
      inputType: inputType,
      locale: locale,
      minValue: minValue,
      maxValue: maxValue,
    ),
  );
}
