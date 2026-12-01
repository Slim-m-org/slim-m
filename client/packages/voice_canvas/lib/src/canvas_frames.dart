// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Frames (decision 0145): titled boxes that hold other objects. This file is the geometry every
/// surface agrees on, and the membership walks a drag, a delete and a drop are decided by.
library;

import 'dart:math' as math;
import 'dart:ui';

import 'canvas_document.dart';

/// Frames nested in each other, outermost included; the server refuses a deeper chain.
const int maxFrameDepth = 8;

/// Objects one outermost frame may hold, nested ones included, so one move fits an `ops/batch`.
const int maxFrameSubtree = 198;

const double _minTitleScreenPx = 12;
const double _maxTitleWorld = 256;

/// The text size a frame title paints at, in world units: 16 until the board is zoomed out far enough
/// that it would be a smudge, then doubled until it reads. Stepped, so a zoom never relays out the title.
double frameTitleWorldSize(double zoom) {
  var size = 16.0;
  while (size * zoom < _minTitleScreenPx && size < _maxTitleWorld) {
    size *= 2;
  }
  return size;
}

/// How tall the strip holding a frame's title is, in world units, never more than half the frame.
double frameTitleBandHeight(double frameHeight, double zoom) =>
    math.min(frameTitleWorldSize(zoom) * 1.6, frameHeight * 0.5);

/// Whether [world] lands on a frame the way a person grabs one: its title strip or its border.
/// The body stays open, so a drag across it still draws a box or picks objects up inside.
bool frameGrabbedAt(
    CanvasStroke frame, Offset world, double zoom, double slop) {
  final box = Rect.fromLTWH(frame.x, frame.y, frame.w, frame.h);
  if (!box.inflate(slop).contains(world)) return false;
  final band = frameTitleBandHeight(frame.h, zoom);
  if (world.dy <= box.top + band + slop) return true;
  final edge = slop + 2 / zoom;
  return world.dx - box.left <= edge ||
      box.right - world.dx <= edge ||
      box.bottom - world.dy <= edge;
}

/// The membership walks over one document, answered from the frames it holds now.
class CanvasFrames {
  CanvasFrames(this.document) : _members = document.frameMembers();

  final CanvasDocument document;
  final Map<String, List<String>> _members;

  /// Every object below [roots], however deep, never the roots themselves.
  Set<String> descendantsOf(Iterable<String> roots) {
    final found = <String>{};
    final queue = [...roots];
    while (queue.isNotEmpty) {
      for (final child in _members[queue.removeLast()] ?? const <String>[]) {
        if (found.add(child)) queue.add(child);
      }
    }
    return found;
  }

  /// [roots] and everything below them.
  Set<String> withDescendants(Iterable<String> roots) => {
        ...roots,
        ...descendantsOf(roots),
      };

  /// The frames [id] sits in, innermost first.
  List<String> ancestorsOf(String id) {
    final chain = <String>[];
    var current = document.frameOf(id);
    while (current != null && chain.length < maxFrameDepth + 1) {
      if (chain.contains(current)) break;
      chain.add(current);
      current = document.frameOf(current);
    }
    return chain;
  }

  int _frameLevels(String id) {
    var deepest = 0;
    for (final child in _members[id] ?? const <String>[]) {
      if (document.kindOf(child) == CanvasObjectKind.frame) {
        deepest = math.max(deepest, _frameLevels(child));
      }
    }
    return 1 + deepest;
  }

  /// Whether [objectId] may sit in [frameId] under the server's limits: not in itself or what it holds,
  /// no deeper than [maxFrameDepth], and no more than [maxFrameSubtree] under the outermost frame.
  /// [isFrame] says what a not yet placed object is; a placed one is read from the document.
  bool canHold(String frameId, String objectId, {bool? isFrame}) {
    if (frameId == objectId) return false;
    final chain = [frameId, ...ancestorsOf(frameId)];
    if (chain.contains(objectId)) return false;
    isFrame ??= document.kindOf(objectId) == CanvasObjectKind.frame;
    if (chain.length + (isFrame ? _frameLevels(objectId) : 0) > maxFrameDepth) {
      return false;
    }
    final held = descendantsOf([chain.last]);
    if (held.contains(objectId)) return true;
    final added = 1 + (isFrame ? descendantsOf([objectId]).length : 0);
    return held.length + added <= maxFrameSubtree;
  }

  /// The frame a dropped [box] lands in: the innermost one holding its centre that may take [objectId],
  /// never one of [exclude]. Null when it lands on bare board.
  String? dropTarget(
    String objectId,
    Rect box, {
    Set<String> exclude = const {},
    bool? isFrame,
  }) {
    final centre = box.center;
    String? best;
    var bestLevel = 0;
    for (final id in document.liveFrameIds) {
      if (id == objectId || exclude.contains(id)) continue;
      final bounds = document.objectBounds(id);
      if (bounds == null) continue;
      if (!Rect.fromLTWH(bounds.x, bounds.y, bounds.w, bounds.h)
          .contains(centre)) {
        continue;
      }
      final level = 1 + ancestorsOf(id).length;
      if (level <= bestLevel || !canHold(id, objectId, isFrame: isFrame)) {
        continue;
      }
      best = id;
      bestLevel = level;
    }
    return best;
  }
}
