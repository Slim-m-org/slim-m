// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The floating dock of the canvas pane: the call's controls, and at phone width the canvas tools too.
///
/// Above [kCompactWidth] the dock is the call pill and nothing else (decision 0148): the same
/// pill the call stage shows, so opening the canvas changes nothing about it. The tools are a
/// vertical card at the board's left edge (`CanvasToolCardOverlay`) and undo, redo, the overflow and
/// the canvas toggle are in the header (`CanvasHeaderEditGroup`). A canvas with no call has no dock.
///
/// Below it the dock is [CanvasCompactDock]: the tools and the call get a card each (decisions
/// 0047 point 11, 0004). Layout follows width, never platform (docs/design/desktop-vs-mobile.md).
library;

import '../widgets/canvas_clear_scope.dart' show CanvasScopedClear;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../voice/widgets/bot_call_controls.dart';
import '../../voice/widgets/call_dock_hint.dart' show DockHintLine;
import '../../voice/widgets/call_leave_button.dart';
import '../../voice/screens/dock_solo_controls.dart';
import '../../voice/providers/voice_controller.dart';
import '../../voice/providers/voice_flags.dart';
import '../../../widgets/floating_dock_card.dart';
import 'canvas_compact_dock.dart';
import '../providers/canvas_pen_style.dart';
import 'canvas_tools_row.dart';

/// The call half of the dock: exactly what `CallControls` already needs.
class CallDockData {
  const CallDockData({
    required this.voice,
    required this.controller,
    required this.channelId,
  });

  final VoiceFlags voice;
  final VoiceController controller;

  /// The call's channel, whose bots may add a row of controls.
  final String channelId;
}

// CanvasHiddenTile lives in canvas_tools_row.dart, imported below - defining it there rather than here avoids a two-way import with CanvasOverflowMenu, its only other user.

/// The canvas half of the dock: exactly what [CanvasToolsRow] already needs.
class CanvasDockData {
  const CanvasDockData({
    required this.tool,
    required this.onToolChanged,
    required this.canDraw,
    required this.canUndo,
    required this.onUndo,
    required this.canRedo,
    required this.onRedo,
    required this.canManage,
    required this.onClear,
    this.scopedClear,
    this.onAddImageFile,
    required this.selection,
    required this.onBringToFront,
    required this.onSendToBack,
    required this.onDeleteSelected,
    required this.activityLogOpen,
    required this.onToggleActivityLog,
    required this.shapeKind,
    required this.onShapeKindChanged,
    required this.pen,
    required this.onPenChanged,
    this.onClose,
    required this.hasSelfBubble,
    required this.selfBubbleHidden,
    required this.onToggleSelfBubbleHidden,
    required this.hiddenTiles,
    required this.onShowTile,
    required this.fullscreen,
    required this.onToggleFullscreen,
    this.toolsHidden = false,
    this.onToggleToolsHidden,
    this.readOnly = false,
  });

  final CanvasTool tool;
  final ValueChanged<CanvasTool> onToolChanged;

  /// False while the pane's error is one a place would fail the same way as
  /// (`canvasErrorBlocksDrawing`) - see `canvas_tools_row.dart`'s own doc for
  /// which tools this disarms and why.
  final bool canDraw;
  final bool canUndo;
  final VoidCallback onUndo;
  final bool canRedo;
  final VoidCallback onRedo;
  final bool canManage;
  final Future<void> Function() onClear;
  final CanvasScopedClear? scopedClear;

  /// Picks an image file to place; null where the canvas cannot place one.
  final VoidCallback? onAddImageFile;
  final ValueListenable<String?> selection;
  final ValueChanged<String> onBringToFront;
  final ValueChanged<String> onSendToBack;
  final ValueChanged<String> onDeleteSelected;
  final bool activityLogOpen;
  final VoidCallback onToggleActivityLog;
  final CanvasShapeKind shapeKind;
  final ValueChanged<CanvasShapeKind> onShapeKindChanged;
  final CanvasPenStyle pen;
  final ValueChanged<CanvasPenStyle> onPenChanged;

  /// Null where the canvas cannot be closed, which leaves the dock without its toggle.
  final VoidCallback? onClose;

  /// Whether the caller is on this channel's call at all, and the overflow
  /// menu's own hide toggle for it - see `canvas_tools_row.dart`'s own doc
  /// on why the menu item is absent rather than merely disabled when this
  /// is false.
  final bool hasSelfBubble;
  final bool selfBubbleHidden;
  final VoidCallback onToggleSelfBubbleHidden;

  /// Every remote camera or screen-share tile hidden on this viewer's own
  /// canvas right now, and the recovery action for each - a hide must stay
  /// reversible without leaving the call.
  final List<CanvasHiddenTile> hiddenTiles;
  final ValueChanged<String> onShowTile;

  /// Whether the pane has dropped its chrome, and the control that flips it.
  /// While true the dock's close button becomes the way back out.
  final bool fullscreen;
  final VoidCallback onToggleFullscreen;

  /// Whether this viewer folded the drawing tools away, and the overflow's way to flip it; null offers no toggle.
  final bool toolsHidden;
  final VoidCallback? onToggleToolsHidden;

  /// A spectator without `USE_CANVAS`: no tools, no undo, nothing in the overflow that edits.
  final bool readOnly;

  /// The tool strip shows unless the activity log replaced the board, the tools are folded away, or this viewer only watches.
  bool get showsTools => !activityLogOpen && !toolsHidden && !readOnly;
}

/// [call] whenever this device is connected to a call in [channelId], or is
/// auto-rejoining one there, null otherwise - the one question
/// `canvas_pane.dart` has to ask before it can hand this dock a call section at all. Read fresh on
/// every build rather than cached, since a call joined or left while the
/// canvas stays open must show up here on the very next frame.
CallDockData? callDockDataFor(
  VoiceFlags voice,
  VoiceController controller,
  String channelId,
) {
  if (!voice.inCallStageFor(channelId)) return null;
  return CallDockData(
    voice: voice,
    controller: controller,
    channelId: channelId,
  );
}

/// The call's pill at pointer width: bots' controls above the call row, Leave last. Nothing without a call.
class CanvasCallDock extends ConsumerWidget {
  const CanvasCallDock({
    super.key,
    this.call,
    this.canvas,
    this.compact = false,
  }) : assert(
         call != null || canvas != null,
         'a dock with neither a call nor a canvas has nothing to show',
       );

  final CallDockData? call;
  final CanvasDockData? canvas;

  /// A phone-width pane: the tools and the call get a card each, and undo,
  /// the overflow and close move to the header (`CanvasHeaderEditGroup`).
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final call = this.call;
    final canvas = this.canvas;
    if (compact && canvas != null) {
      return CanvasCompactDock(call: call, canvas: canvas);
    }
    if (call == null) return const SizedBox.shrink();
    final bots = botCallControlsFor(ref, call.channelId);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const DockHintLine(),
        LayoutBuilder(
          builder: (context, constraints) => FloatingDockCard(
            trailing: CallLeaveButton(controller: call.controller),
            rows: [
              ?bots,
              ...callRowsWithExtras(
                context,
                ref,
                CallRowOptions(
                  width: constraints.maxWidth,
                  controller: call.controller,
                  voice: call.voice,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
