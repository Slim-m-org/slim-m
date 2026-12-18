// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The chrome every keyboard-space panel shares: a full-width sunken surface
/// under a hairline that reaches the screen's bottom edge. Its top row, which
/// each panel fills with its own controls, closes it on a swipe down.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:slimm_design_system/design_system.dart';

/// The gap between the composer and a panel, where its bottom padding sits with no panel open.
const double composerPanelGap = AppSpacing.s8;

/// How far, or how fast, a downward drag must go to close the panel.
const double _closeDistance = 80;
const double _closeVelocity = 700;

/// Lets a scrollable inside the panel hand its overscroll to the panel's own swipe-down.
class ComposerPanelDrag extends InheritedWidget {
  const ComposerPanelDrag({
    super.key,
    required this.dragBy,
    required this.dragEnd,
    required this.dragging,
    required super.child,
  });

  final void Function(double dy) dragBy;
  final void Function(double velocity) dragEnd;
  final bool Function() dragging;

  static ComposerPanelDrag? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ComposerPanelDrag>();

  @override
  bool updateShouldNotify(ComposerPanelDrag oldWidget) => false;
}

/// Wraps a panel's top row so a swipe down on it closes the panel.
typedef ComposerPanelRowWrapper = Widget Function(Widget row);

/// The panel's top row: [child] with a swipe-down-to-close zone behind it.
class ComposerPanelTopRow extends StatelessWidget {
  const ComposerPanelTopRow({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final drag = ComposerPanelDrag.maybeOf(context);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragUpdate: drag == null
          ? null
          : (d) => drag.dragBy(d.delta.dy),
      onVerticalDragEnd: drag == null
          ? null
          : (d) => drag.dragEnd(d.primaryVelocity ?? 0),
      child: child,
    );
  }
}

/// Hands a vertical scrollable's pull past its top to the panel's swipe-down.
///
/// Wrap the panel's grid; the grid scrolls as usual, and a downward drag that
/// starts at its top pulls the panel instead, closing it past the threshold.
class ComposerPanelScrollHandoff extends StatelessWidget {
  const ComposerPanelScrollHandoff({
    super.key,
    required this.child,
    this.onScroll,
  });

  final Widget child;

  /// Sees every vertical scroll notification too, for a grid that also pages.
  final void Function(ScrollNotification n)? onScroll;

  @override
  Widget build(BuildContext context) {
    final drag = ComposerPanelDrag.maybeOf(context);
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.axis != Axis.vertical) return false;
        onScroll?.call(n);
        if (drag != null) _handOff(n, drag);
        return false;
      },
      // A bouncing grid would stretch under the finger while the panel also moves.
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(
          context,
        ).copyWith(physics: const ClampingScrollPhysics()),
        child: child,
      ),
    );
  }

  void _handOff(ScrollNotification n, ComposerPanelDrag drag) {
    final atTop = n.metrics.pixels <= n.metrics.minScrollExtent;
    final pulled = drag.dragging();
    if (n is OverscrollNotification && n.dragDetails != null && atTop) {
      if (n.overscroll < 0) _afterLayout(() => drag.dragBy(-n.overscroll));
    } else if (n is ScrollUpdateNotification &&
        n.dragDetails != null &&
        pulled &&
        (n.scrollDelta ?? 0) > 0) {
      _afterLayout(() => drag.dragBy(-(n.scrollDelta ?? 0)));
    } else if (n is ScrollEndNotification && pulled) {
      final velocity = n.dragDetails?.primaryVelocity ?? 0;
      _afterLayout(() => drag.dragEnd(velocity));
    }
  }

  /// Runs [change] now, or after this frame when a notification arrives mid-layout.
  static void _afterLayout(VoidCallback change) {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      change();
      return;
    }
    SchedulerBinding.instance.addPostFrameCallback((_) => change());
  }
}

class ComposerPanelFrame extends StatefulWidget {
  const ComposerPanelFrame({
    super.key,
    required this.height,
    required this.closeLabel,
    required this.onClose,
    required this.child,
  });

  /// The panel's height, home-indicator strip included.
  final double height;
  final String closeLabel;
  final VoidCallback onClose;
  final Widget child;

  /// The frame itself, so a test can read where the panel ends.
  static const frameKey = Key('composer-panel-frame');

  @override
  State<ComposerPanelFrame> createState() => _ComposerPanelFrameState();
}

class _ComposerPanelFrameState extends State<ComposerPanelFrame>
    with SingleTickerProviderStateMixin {
  /// How far a swipe-down has pulled the panel.
  double _drag = 0;

  /// Springs a short pull back to rest.
  late final AnimationController _settle =
      AnimationController(vsync: this, duration: AppMotion.base)..addListener(
        () => setState(() => _drag = _settleFrom * (1 - _settle.value)),
      );
  double _settleFrom = 0;

  @override
  void dispose() {
    _settle.dispose();
    super.dispose();
  }

  void _dragBy(double dy) {
    if (!mounted) return;
    _settle.stop();
    setState(() => _drag = (_drag + dy).clamp(0, double.infinity));
  }

  void _dragEnd(double velocity) {
    if (!mounted) return;
    if (_drag >= _closeDistance || velocity >= _closeVelocity) {
      AppHaptics.selection();
      widget.onClose();
      return;
    }
    _settleFrom = _drag;
    unawaited(_settle.forward(from: 0));
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ComposerPanelDrag(
      dragBy: _dragBy,
      dragEnd: _dragEnd,
      dragging: () => _drag > 0,
      child: Transform.translate(
        offset: Offset(0, _drag),
        child: Container(
          key: ComposerPanelFrame.frameKey,
          height: widget.height,
          decoration: BoxDecoration(
            color: tokens.surfaceSunken,
            border: Border(top: BorderSide(color: tokens.borderSubtle)),
          ),
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            label: widget.closeLabel,
            onDismiss: widget.onClose,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
