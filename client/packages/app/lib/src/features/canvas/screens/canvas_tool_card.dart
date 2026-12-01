// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas tools as a vertical card on the board's left edge (decision 0148).
///
/// Every tool's options open as a flyout to its right, from a tab on the card's edge.
/// A short window scrolls the card; it never reaches the call pill at the foot.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/dock_reservation.dart';
import '../../../widgets/control_flyout_tab.dart';
import 'canvas_call_dock.dart';
import 'canvas_dock_group.dart';
import 'canvas_tool_buttons.dart';

/// Clear of the board's top-left chips (who is here, view and zoom), which the card must never cover.
const canvasToolCardTopClear = 96.0;

const canvasToolCardKey = Key('canvas-tool-card-body');

/// The card floated over the board's left edge, level with the middle of the room the chips and the call pill leave.
class CanvasToolCardOverlay extends ConsumerWidget {
  const CanvasToolCardOverlay({super.key, required this.canvas});

  final CanvasDockData canvas;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!canvas.showsTools) return const SizedBox.shrink();
    final reserved = ref.watch(bottomDockReservationProvider);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.s12,
        canvasToolCardTopClear,
        0,
        // The pill's own margin, then the same gap again above it.
        reserved > 0 ? reserved + 2 * AppSpacing.s12 : AppSpacing.s12,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: CanvasToolCard.widthOf(context),
          child: ListView(
            shrinkWrap: true,
            // Translucent, so a drag on the card's own padding still reaches the board beneath.
            hitTestBehavior: HitTestBehavior.translucent,
            padding: EdgeInsets.zero,
            children: [CanvasToolCard(canvas: canvas)],
          ),
        ),
      ),
    );
  }
}

class CanvasToolCard extends StatelessWidget {
  const CanvasToolCard({super.key, required this.canvas});

  final CanvasDockData canvas;

  /// The card and the tab column beside it.
  static double widthOf(BuildContext context) =>
      AppSpacing.s4 + canvasDockCellWidth(context) + flyoutTabWidth(context);

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      // Absorbed so a right-click on the card never opens the menu of a canvas object beneath it.
      onSecondaryTapUp: (_) {},
      excludeFromSemantics: true,
      child: Stack(
        key: canvasToolCardKey,
        children: [
          Positioned.fill(
            right: flyoutTabWidth(context) - AppSpacing.s4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: tokens.surfaceRaised,
                borderRadius: BorderRadius.circular(AppRadii.window),
                border: Border.all(color: tokens.borderSubtle),
                boxShadow: AppShadows.canvasTile,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s4,
              AppSpacing.s4,
              0,
              AppSpacing.s4,
            ),
            child: CanvasToolButtons(
              axis: Axis.vertical,
              tool: canvas.tool,
              onToolChanged: canvas.onToolChanged,
              canDraw: canvas.canDraw,
              shapeKind: canvas.shapeKind,
              onShapeKindChanged: canvas.onShapeKindChanged,
              pen: canvas.pen,
              onPenChanged: canvas.onPenChanged,
            ),
          ),
        ],
      ),
    );
  }
}
