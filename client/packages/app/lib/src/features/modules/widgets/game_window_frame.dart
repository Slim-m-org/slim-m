// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small game window's own parts, all outside the page's rectangle: the
/// fill and border, a title bar that drags it, and a grip on every side and corner.
/// The page lies between them, so nothing here is ever covered by it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../desktop/desktop_window_port.dart' show ResizeEdge;
import '../providers/game_window_geometry.dart';

/// What lies behind the page: the window's fill, border and shadow.
class GameWindowBackdrop extends StatelessWidget {
  const GameWindowBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderStrong),
        borderRadius: BorderRadius.circular(AppRadii.card),
        boxShadow: AppShadows.canvasTile,
      ),
      child: const SizedBox.expand(),
    );
  }
}

/// The title bar and the grips, laid over the window's whole rectangle.
class GameWindowChrome extends StatefulWidget {
  const GameWindowChrome({
    super.key,
    required this.rect,
    required this.region,
    required this.title,
    required this.onChanged,
    required this.onInteracting,
    required this.onBig,
    required this.onLeave,
  });

  final Rect rect;
  final Size region;
  final String title;
  final ValueChanged<Rect> onChanged;
  final ValueChanged<bool> onInteracting;
  final VoidCallback onBig;
  final VoidCallback onLeave;

  @override
  State<GameWindowChrome> createState() => _GameWindowChromeState();
}

class _GameWindowChromeState extends State<GameWindowChrome> {
  static const double _corner = 14;

  Rect? _origin;
  Offset _downAt = Offset.zero;
  ResizeEdge? _edge;

  /// In this layer's own coordinates, which differ from the window's when the interface is scaled.
  Offset _inLayer(Offset global) =>
      (context.findRenderObject()! as RenderBox).globalToLocal(global);

  void _begin(PointerDownEvent event, ResizeEdge? edge) {
    _origin = widget.rect;
    _downAt = _inLayer(event.position);
    _edge = edge;
    widget.onInteracting(true);
  }

  void _move(PointerMoveEvent event) {
    final origin = _origin;
    if (origin == null) return;
    final delta = _inLayer(event.position) - _downAt;
    final edge = _edge;
    widget.onChanged(
      edge == null
          ? dragged(origin, delta, widget.region)
          : resized(origin, edge, delta, widget.region),
    );
  }

  void _end(PointerEvent _) {
    if (_origin == null) return;
    _origin = null;
    widget.onInteracting(false);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final rect = widget.rect;
    return Stack(
      children: [
        Positioned.fromRect(
          rect: rect,
          child: Stack(
            children: [
              Positioned(
                left: gameWindowBorder,
                right: gameWindowBorder,
                top: 0,
                height: gameWindowTitleHeight,
                child: Row(
                  children: [
                    Expanded(child: _titleBar(tokens)),
                    AppIconButton(
                      icon: AppIcons.expand,
                      semanticLabel: 'Make it big',
                      tooltip: 'Make it big',
                      size: AppIconButtonSize.sm,
                      onPressed: widget.onBig,
                    ),
                    AppIconButton(
                      icon: AppIcons.signOut,
                      semanticLabel: 'Leave game',
                      tooltip: 'Leave game',
                      size: AppIconButtonSize.sm,
                      onPressed: widget.onLeave,
                    ),
                  ],
                ),
              ),
              for (final grip in ResizeEdge.values) _grip(grip),
            ],
          ),
        ),
      ],
    );
  }

  Widget _titleBar(AppTokens tokens) => MouseRegion(
    cursor: SystemMouseCursors.move,
    child: Listener(
      key: const Key('game-window-title'),
      behavior: HitTestBehavior.opaque,
      onPointerDown: (e) => _begin(e, null),
      onPointerMove: _move,
      onPointerUp: _end,
      onPointerCancel: _end,
      // The bar is a fixed height, so big text would be clipped by it.
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Row(
          children: [
            const SizedBox(width: AppSpacing.s4),
            Icon(
              AppIcons.playing,
              size: AppSizes.icon16,
              color: tokens.textSecondary,
            ),
            const SizedBox(width: AppSpacing.s8),
            Expanded(
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(
                  color: tokens.textPrimary,
                  fontWeight: AppWeights.semi,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _grip(ResizeEdge edge) {
    const t = gameWindowBorder;
    const c = _corner;
    // Edges run between the corners, so a corner and its neighbours never overlap.
    final (left, top, right, bottom, width, height) = switch (edge) {
      ResizeEdge.top => (c, 0.0, c, null, null, t),
      ResizeEdge.bottom => (c, null, c, 0.0, null, t),
      ResizeEdge.left => (0.0, c, null, c, t, null),
      ResizeEdge.right => (null, c, 0.0, c, t, null),
      ResizeEdge.topLeft => (0.0, 0.0, null, null, c, c),
      ResizeEdge.topRight => (null, 0.0, 0.0, null, c, c),
      ResizeEdge.bottomLeft => (0.0, null, null, 0.0, c, c),
      ResizeEdge.bottomRight => (null, null, 0.0, 0.0, c, c),
    };
    return Positioned(
      key: Key('game-window-grip-${edge.name}'),
      left: left,
      top: top,
      right: right,
      bottom: bottom,
      width: width,
      height: height,
      child: MouseRegion(
        cursor: _cursor(edge),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (e) => _begin(e, edge),
          onPointerMove: _move,
          onPointerUp: _end,
          onPointerCancel: _end,
          child: const SizedBox.expand(),
        ),
      ),
    );
  }

  static MouseCursor _cursor(ResizeEdge edge) => switch (edge) {
    ResizeEdge.top || ResizeEdge.bottom => SystemMouseCursors.resizeUpDown,
    ResizeEdge.left || ResizeEdge.right => SystemMouseCursors.resizeLeftRight,
    ResizeEdge.topLeft ||
    ResizeEdge.bottomRight => SystemMouseCursors.resizeUpLeftDownRight,
    ResizeEdge.topRight ||
    ResizeEdge.bottomLeft => SystemMouseCursors.resizeUpRightDownLeft,
  };
}
