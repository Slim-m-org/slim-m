// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rules by which the macOS and Windows engine takes or refuses a semantics
/// update, after its `accessibility_bridge.cc` and `ax_tree.cc`.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart' show Matrix4, MatrixUtils;

class EngineSemanticsTree {
  final children = <int, List<int>>{};
  final labels = <int, String>{};

  /// Every field of a node as it was last sent, by the builder's own names.
  final sent = <int, Map<Symbol, dynamic>>{};
  final _parents = <int, int>{};

  /// Every refusal, in the engine's own words.
  final refusals = <String>[];

  void commit(
    Map<int, List<int>> update, [
    Map<int, String> names = const {},
    Map<int, Map<Symbol, dynamic>> fields = const {},
  ]) {
    labels.addAll(names);
    sent.addAll(fields);
    if (!_removeMoved(update)) return;
    final error = _refusal(update);
    if (error != null) {
      refusals.add(error);
      return;
    }
    final created = <int>{};
    for (final MapEntry(key: id, value: next) in _parentsFirst(update)) {
      for (final child in children[id] ?? const <int>[]) {
        if (!next.contains(child)) _destroy(child);
      }
      for (final child in next) {
        if (!children.containsKey(child)) {
          children[child] = const [];
          _parents[child] = id;
          created.add(child);
        }
      }
      children[id] = List.of(next);
    }
    final pending = created.difference(update.keys.toSet());
    if (pending.isNotEmpty) {
      refusals.add(
        'Nodes left pending by the update: ${pending.join(' ')} '
        '${[for (final id in pending) labels[id]]}',
      );
    }
  }

  /// The bridge first takes every node that moves from its old parent, in no set order.
  bool _removeMoved(Map<int, List<int>> update) {
    final moved = {
      for (final MapEntry(key: id, value: next) in update.entries)
        for (final child in next)
          if (_parents[child] case final old? when old != id) child,
    };
    for (final id in moved) {
      for (int? at = _parents[id]; at != null; at = _parents[at]) {
        if (!moved.contains(at)) continue;
        refusals.add('${_parents[id]} will not be in the tree (nested move)');
        return false;
      }
    }
    for (final id in moved) {
      final old = _parents[id]!;
      children[old] = [...children[old]!]..remove(id);
      _destroy(id);
    }
    return true;
  }

  String? _refusal(Map<int, List<int>> update) {
    final exists = children.keys.toSet();
    void drop(int id) {
      if (!exists.remove(id)) return;
      (update[id] ?? children[id] ?? const <int>[]).forEach(drop);
    }

    for (final MapEntry(key: id, value: next) in _parentsFirst(update)) {
      if (!exists.contains(id) && (id != 0 || children.isNotEmpty)) {
        return '$id will not be in the tree and is not the new root '
            '"${labels[id]}"';
      }
      if (next.toSet().length != next.length) return '$id has duplicate child';
      final before = children[id] ?? const <int>[];
      before.where((child) => !next.contains(child)).forEach(drop);
      for (final child in next) {
        if (before.contains(child) && exists.contains(child)) continue;
        if (!exists.add(child)) return '$child would have two parents';
      }
    }
    return null;
  }

  Iterable<MapEntry<int, List<int>>> _parentsFirst(
    Map<int, List<int>> update,
  ) sync* {
    final listed = {for (final next in update.values) ...next};
    final done = <int>{};
    Iterable<MapEntry<int, List<int>>> walk(int id) sync* {
      final next = update[id];
      if (next == null || !done.add(id)) return;
      yield MapEntry(id, next);
      for (final child in next) {
        yield* walk(child);
      }
    }

    for (final id in update.keys) {
      if (!listed.contains(id)) yield* walk(id);
    }
    for (final id in update.keys) {
      yield* walk(id);
    }
  }

  /// Where a screen reader is told [id] is: `AXTree::RelativeToTreeBounds`,
  /// for which every node with children cuts off what is below it.
  ui.Rect boundsOf(int id, {bool clipped = true}) {
    var box = sent[id]![#rect] as ui.Rect;
    int? at = id;
    while (at != null) {
      box = MatrixUtils.transformRect(
        Matrix4.fromFloat64List(sent[at]![#transform] as Float64List),
        box,
      );
      at = _parents[at];
      if (at == null) break;
      final container = sent[at]![#rect] as ui.Rect;
      box = box.shift(container.topLeft);
      if (clipped) box = _clip(box, container);
    }
    return box;
  }

  /// What Windows answers a pointer with: the first child whose box, cut off
  /// by nothing, holds the point (`flutter_platform_node_delegate_windows.cc`).
  int at(ui.Offset point) {
    var id = 0;
    while (true) {
      final under = children[id]!.where(
        (child) => boundsOf(child, clipped: false).contains(point),
      );
      if (under.isEmpty) return id;
      id = under.first;
    }
  }

  ui.Rect _clip(ui.Rect box, ui.Rect container) {
    final inside = box.intersect(container);
    if (inside.width > 0 && inside.height > 0) return inside;
    var ui.Rect(:left, :top, :width, :height) = box;
    if (left >= container.width) {
      (left, width) = (container.right - 1, 1);
    } else if (box.right <= 0) {
      (left, width) = (container.left, 1);
    }
    if (top >= container.height) {
      (top, height) = (container.bottom - 1, 1);
    } else if (box.bottom <= 0) {
      (top, height) = (container.top, 1);
    }
    return ui.Rect.fromLTWH(left, top, width, height);
  }

  void _destroy(int id) {
    final gone = children.remove(id);
    _parents.remove(id);
    gone?.forEach(_destroy);
  }
}

/// Passes an update on, and tells [onBuilt] its children, words and fields per node.
class EngineTreeBuilder implements ui.SemanticsUpdateBuilder {
  EngineTreeBuilder(this._to, this.onBuilt);

  final ui.SemanticsUpdateBuilder _to;
  final void Function(
    Map<int, List<int>> update,
    Map<int, String> names,
    Map<int, Map<Symbol, dynamic>> fields,
  )
  onBuilt;
  final _update = <int, List<int>>{};
  final _names = <int, String>{};
  final _fields = <int, Map<Symbol, dynamic>>{};

  @override
  ui.SemanticsUpdate build() {
    onBuilt(_update, _names, _fields);
    return _to.build();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final named = invocation.namedArguments;
    if (invocation.memberName == #updateNode) {
      final id = named[#id] as int;
      _update[id] = List.of(named[#childrenInTraversalOrder] as Int32List);
      _fields[id] = Map.of(named);
      _names[id] = '${named[#label]}${named[#value]}${named[#tooltip]}';
      return Function.apply(_to.updateNode, const [], named);
    }
    return Function.apply(_to.updateCustomAction, const [], named);
  }
}
