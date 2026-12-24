// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A column of equal-height rows that builds only those near the viewport.
///
/// A plain box rather than a sliver, so it can sit under the rail's one
/// selection marker layer, which a lazy sliver list cannot.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// How far past the viewport rows stay built, so Tab always has a next row.
const double _overscan = 300;

class WindowedColumn extends StatefulWidget {
  const WindowedColumn({
    super.key,
    required this.count,
    required this.itemExtent,
    required this.itemBuilder,
    this.alwaysBuild,
  });

  final int count;
  final double itemExtent;

  /// Must give each row a key, since rows move within the column.
  final IndexedWidgetBuilder itemBuilder;

  /// Built wherever the viewport is: the selected row reports its own place.
  final int? alwaysBuild;

  @override
  State<WindowedColumn> createState() => _WindowedColumnState();
}

class _WindowedColumnState extends State<WindowedColumn> {
  ScrollPosition? _position;
  (int, int)? _window;

  /// A focused row is never dropped, or scrolling would lose the keyboard.
  int? _focused;

  /// Kept until the parent rebuilds, so a moving window leaves standing rows alone.
  final _rows = <int, Widget>{};

  @override
  void didUpdateWidget(WindowedColumn oldWidget) {
    super.didUpdateWidget(oldWidget);
    _rows.clear();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (identical(position, _position)) return;
    _position?.removeListener(_onScroll);
    _position = position?..addListener(_onScroll);
  }

  @override
  void dispose() {
    _position?.removeListener(_onScroll);
    super.dispose();
  }

  void _onScroll() {
    // A layout correcting the offset notifies too, and may not set state.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _updateAfterFrame();
    } else {
      _update();
    }
  }

  void _updateAfterFrame() =>
      WidgetsBinding.instance.addPostFrameCallback((_) => _update());

  (int, int) _windowFor(double top, double height) {
    final first = ((top - _overscan) / widget.itemExtent).floor();
    final end = ((top + height + _overscan) / widget.itemExtent).ceil();
    final from = first.clamp(0, widget.count);
    return (from, end.clamp(from, widget.count));
  }

  void _update() {
    final position = _position;
    if (!mounted || position == null || !position.hasViewportDimension) return;
    final box = context.findRenderObject();
    if (box == null || !box.attached) return;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final start = viewport.getOffsetToReveal(box, 0).offset;
    final next = _windowFor(
      position.pixels - start,
      position.viewportDimension,
    );
    if (next != _window) setState(() => _window = next);
  }

  @override
  Widget build(BuildContext context) {
    var (from, end) = (0, widget.count);
    if (_position != null) {
      final guess = _windowFor(0, MediaQuery.sizeOf(context).height);
      (from, end) = _window ?? guess;
      from = math.min(from, widget.count);
      end = math.min(end, widget.count);
      _updateAfterFrame();
    }
    final built = <int>{
      for (var i = from; i < end; i++) i,
      for (final i in [widget.alwaysBuild, _focused])
        if (i != null && i >= 0 && i < widget.count) i,
    }.toList()..sort();
    _rows.removeWhere((i, _) => !built.contains(i));

    var next = 0;
    final children = <Widget>[];
    for (final i in built) {
      if (i > next) {
        children.add(SizedBox(height: (i - next) * widget.itemExtent));
      }
      children.add(_rows[i] ??= _row(context, i));
      next = i + 1;
    }
    if (next < widget.count) {
      children.add(SizedBox(height: (widget.count - next) * widget.itemExtent));
    }
    // The fixed box and boundary keep a moving window from repainting the rail around it.
    return SizedBox(
      width: double.infinity,
      height: widget.count * widget.itemExtent,
      child: RepaintBoundary(
        // Focus nodes attach in the order rows are first built, which scrolling shuffles.
        child: FocusTraversalGroup(
          policy: OrderedTraversalPolicy(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }

  Widget _row(BuildContext context, int index) {
    final row = widget.itemBuilder(context, index);
    return SizedBox(
      key: row.key,
      height: widget.itemExtent,
      child: FocusTraversalOrder(
        order: NumericFocusOrder(index.toDouble()),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          includeSemantics: false,
          onFocusChange: (has) {
            if (has) {
              _focused = index;
            } else if (_focused == index) {
              _focused = null;
            }
          },
          child: row,
        ),
      ),
    );
  }
}
