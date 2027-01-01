// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A vertical scroll area that says when there is more below: the thumb stays,
/// the last lines fade and a small button pages down. All of it lies over the
/// content, so nothing moves when it comes or goes.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class MoreBelow extends StatefulWidget {
  const MoreBelow({
    super.key,
    required this.surface,
    required this.padding,
    required this.child,
  });

  static const label = 'More below';

  /// How much of the bottom edge the fade and the button lie over.
  static const coverHeight = AppSpacing.s48;

  /// The colour behind the content, which the fade runs into.
  final Color surface;
  final EdgeInsets padding;
  final Widget child;

  @override
  State<MoreBelow> createState() => _MoreBelowState();
}

class _MoreBelowState extends State<MoreBelow> {
  final _controller = ScrollController();
  final _content = GlobalKey();
  bool _more = false;

  @override
  void initState() {
    super.initState();
    // Listening is what keeps the last-input record current.
    focusRingInput.addListener(_ignore);
    FocusManager.instance.addListener(_onFocus);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocus);
    focusRingInput.removeListener(_ignore);
    _controller.dispose();
    super.dispose();
  }

  static void _ignore() {}

  bool _onMetrics(ScrollMetrics metrics, int depth) {
    if (depth != 0) return false;
    final more = metrics.extentAfter > 0.5;
    if (more != _more) setState(() => _more = more);
    return false;
  }

  /// Keyboard traversal stops at the viewport's edge, which is under the cover.
  void _onFocus() {
    if (!focusRingInput.showsRing) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _uncoverFocus())
      ..scheduleFrame();
  }

  void _uncoverFocus() {
    if (!mounted || !_controller.hasClients) return;
    final target = FocusManager.instance.primaryFocus?.context
        ?.findRenderObject();
    final content = _content.currentContext?.findRenderObject();
    if (target is! RenderBox || content is! RenderBox) return;
    var node = target.parent;
    while (node != null && node != content) {
      node = node.parent;
    }
    if (node == null) return;
    final position = _controller.position;
    final rect = MatrixUtils.transformRect(
      target.getTransformTo(content),
      Offset.zero & target.size,
    );
    final bottom = widget.padding.top + rect.bottom - position.pixels;
    final hidden =
        bottom - (position.viewportDimension - MoreBelow.coverHeight);
    if (hidden > 0) _scrollTo(position.pixels + hidden + AppSpacing.s4);
  }

  void _pageDown() {
    final position = _controller.position;
    _scrollTo(
      position.pixels + position.viewportDimension - MoreBelow.coverHeight,
    );
  }

  void _scrollTo(double offset) {
    unawaited(
      _controller.glideTo(
        math.min(offset, _controller.position.maxScrollExtent),
        duration: AppMotion.reduced(context, AppMotion.base),
        curve: Curves.easeOut,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        // Its own group, so the button comes after the content in Tab order.
        FocusTraversalGroup(
          child: NotificationListener<ScrollMetricsNotification>(
            onNotification: (n) => _onMetrics(n.metrics, n.depth),
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: (n) => _onMetrics(n.metrics, n.depth),
              child: Scrollbar(
                controller: _controller,
                thumbVisibility: _more,
                child: ScrollConfiguration(
                  behavior: behavior.copyWith(scrollbars: false),
                  child: SingleChildScrollView(
                    controller: _controller,
                    padding: widget.padding,
                    child: ScrollConfiguration(
                      behavior: behavior,
                      child: KeyedSubtree(key: _content, child: widget.child),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_more)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: MoreBelow.coverHeight,
            child: _Cover(surface: widget.surface, onPressed: _pageDown),
          ),
      ],
    );
  }
}

class _Cover extends StatelessWidget {
  const _Cover({required this.surface, required this.onPressed});

  final Color surface;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final target = AppTouchTargets.of(context)
        ? MoreBelow.coverHeight
        : AppSpacing.s32;
    return Stack(
      alignment: Alignment.bottomCenter,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    surface.withValues(alpha: 0),
                    surface.withValues(alpha: 0.92),
                    surface,
                  ],
                  stops: const [0, 0.65, 1],
                ),
              ),
            ),
          ),
        ),
        // Its own node, or the press would merge into the page around it.
        Semantics(
          container: true,
          child: FocusableTapTarget(
            onTap: onPressed,
            semanticLabel: MoreBelow.label,
            ringRadius: AppRadii.full,
            builder: (context, _, hovered) => SizedBox.square(
              dimension: target,
              child: Center(
                child: Container(
                  width: AppSpacing.s32,
                  height: AppSpacing.s32,
                  decoration: BoxDecoration(
                    color: hovered ? tokens.surfaceSunken : surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: tokens.borderStrong),
                  ),
                  child: Icon(
                    AppIcons.chevronDown,
                    size: AppSizes.icon16,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
