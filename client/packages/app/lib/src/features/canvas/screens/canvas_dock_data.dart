// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the canvas half of the dock shows and does, passed whole to the tools row and its overflow menu.
library;

import 'package:flutter/foundation.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../providers/canvas_pen_style.dart';
import '../widgets/canvas_clear_scope.dart' show CanvasScopedClear;

/// One camera or screen-share tile this viewer has hidden on their own
/// canvas - the overflow menu's own recovery list names it by [label]
/// rather than the raw `'camera:<identity>'` key, and hands [key] straight
/// back to `CanvasPresenceTileOverrides.setHidden` on tap.
class CanvasHiddenTile {
  const CanvasHiddenTile({required this.key, required this.label});

  final String key;
  final String label;
}

/// The canvas half of the dock: what [CanvasToolsRow] and its overflow menu read.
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
    this.channelId,
  });

  /// The board's channel, so the stamp picker offers only what may be sent there.
  final String? channelId;

  final CanvasTool tool;
  final ValueChanged<CanvasTool> onToolChanged;

  /// False while the pane's error is one a place would fail the same way as
  /// (`canvasErrorBlocksDrawing`) - see below
  /// for which tools this disarms and why.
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

  /// [onToggleToolsHidden], which a spectator is not offered.
  VoidCallback? get offeredToolsToggle => readOnly ? null : onToggleToolsHidden;

  /// The tool strip shows unless the activity log replaced the board, the tools are folded away, or this viewer only watches.
  bool get showsTools => !activityLogOpen && !toolsHidden && !readOnly;
}
