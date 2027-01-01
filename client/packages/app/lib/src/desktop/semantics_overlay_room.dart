// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps what an overlay draws outside its anchor from being cut off there.
///
/// Why: `docs/os_backlog/macos_backlog.md`.
library;

import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'package:flutter/widgets.dart' show Matrix4, MatrixUtils;

/// Where a node is, as the framework gave it, and whether it [speaks]: has words or actions.
typedef SemanticsPlace = ({
  Rect rect,
  Float64List transform,
  bool overlaid,
  bool speaks,
});

/// The macOS and Windows engine cuts every node off at the box of each node above it,
/// and an overlay hangs under its anchor. So those boxes are widened to hold it.
class OverlayRoom {
  final _overlaid = <int>{};
  var _wider = <int, Rect>{};
  var _shifts = <int, Offset>{};

  /// Takes note of [update]; [parents], [children] and [placeOf] give the tree as it will be.
  /// Returns the nodes that have to be told anew because of the room made or taken back.
  Set<int> fit(
    Map<int, SemanticsPlace> update, {
    required Map<int, int> parents,
    required Map<int, List<int>> children,
    required SemanticsPlace Function(int id) placeOf,
  }) {
    for (final MapEntry(key: id, value: place) in update.entries) {
      place.overlaid ? _overlaid.add(id) : _overlaid.remove(id);
    }
    _overlaid.removeWhere((id) => !parents.containsKey(id));
    if (_overlaid.isEmpty && _wider.isEmpty) return const {};

    // A box in [id]'s terms, in its parent's: the engine counts from the parent's corner.
    Rect up(int id, Rect box) => MatrixUtils.transformRect(
      Matrix4.fromFloat64List(placeOf(id).transform),
      box,
    ).shift(placeOf(parents[id]!).rect.topLeft);

    // The overlay's own node is often as large as the window, so room is made for what it holds.
    Rect? held(int id) {
      final place = placeOf(id);
      final below = children[id] ?? const <int>[];
      // A hover toolbar stays attached, empty and as large as the pane, once it has been shown.
      if (below.isEmpty) return place.speaks ? place.rect : null;
      Rect? all;
      for (final child in below) {
        final it = placeOf(child);
        final isGroup = children[child]?.isNotEmpty ?? false;
        // A named group, or one smaller than the overlay, is kept whole.
        final own = isGroup && (it.speaks || it.rect.size != place.rect.size)
            ? it.rect
            : held(child);
        if (own == null) continue;
        final box = up(child, own);
        all = all?.expandToInclude(box) ?? box;
      }
      return all;
    }

    final wider = <int, Rect>{};
    for (final id in _overlaid) {
      final first = held(id);
      if (first == null) continue;
      var box = first;
      for (var at = id; parents[at] != _root && parents[at] != null;) {
        box = up(at, box);
        at = parents[at]!;
        final now = wider[at] ?? placeOf(at).rect;
        final next = now.expandToInclude(box);
        if (next != now) wider[at] = next;
      }
    }
    final shifts = <int, Offset>{
      for (final MapEntry(key: id, value: rect) in wider.entries)
        if (placeOf(id).rect.topLeft - rect.topLeft case final by
            when by != Offset.zero)
          for (final child in children[id]!) child: by,
    };
    final changed = {
      for (final id in {..._wider.keys, ...wider.keys})
        if (_wider[id] != wider[id]) id,
      for (final id in {..._shifts.keys, ...shifts.keys})
        if (_shifts[id] != shifts[id]) id,
    }..removeWhere((id) => !children.containsKey(id));
    _wider = wider;
    _shifts = shifts;
    return changed;
  }

  static const _root = 0;

  /// The box to tell for [id].
  Rect rect(int id, Rect own) => _wider[id] ?? own;

  /// The place to tell for [id], which stays put when its parent's corner moved.
  Float64List transform(int id, Float64List own) {
    final by = _shifts[id];
    if (by == null) return own;
    return Float64List.fromList(own)
      ..[12] += by.dx
      ..[13] += by.dy;
  }
}
