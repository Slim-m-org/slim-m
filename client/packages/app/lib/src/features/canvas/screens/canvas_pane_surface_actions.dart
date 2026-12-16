// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The callbacks the pane's drawing layers invoke.
library;

import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_presence_geometry.dart';
import 'canvas_stamp_placement.dart';

/// Immutable bundle of what [CanvasPaneSurface] reports back to the pane.
@immutable
class CanvasPaneSurfaceActions {
  const CanvasPaneSurfaceActions({
    this.onDraftEnded,
    this.onDraftCancel,
    this.gestureController,
    this.onDraftPoint,
    this.onPointerLeft,
    this.onPointerMoved,
    required this.onShapePlace,
    this.stamping,
    required this.onNotePlace,
    this.onTextPlace,
    this.onFramePlace,
    this.onSelectLongPress,
    this.onSelectTap,
    this.grabsHandleAt,
    this.onEraseCancel,
    this.onSelectCancel,
    required this.onSelectEnd,
    required this.onSelectDrag,
    required this.onSelectStart,
    required this.onEraseEnd,
    required this.onErase,
    required this.onStroke,
    required this.onCommitTile,
    required this.onVideoInterest,
    required this.onBringToFront,
    required this.onSendToBack,
    required this.onDeleteSelected,
    this.onEditNote,
    this.onStyleNote,
    required this.onRecenter,
    required this.onToolChanged,
    required this.onBringIntoBoard,
    this.onShowActivityLog,
    this.participantMenuItemsBuilder,
    this.unwatchedTileCard,
    this.onFocusTile,
    required this.cameraViewFor,
    required this.screenShareViewFor,
  });

  final VoidCallback? onDraftEnded;
  final VoidCallback? onDraftCancel;
  final CanvasGestureController? gestureController;
  final DraftPointAdded? onDraftPoint;
  final VoidCallback? onPointerLeft;
  final PointerMoved? onPointerMoved;
  final ShapePlaced onShapePlace;

  /// The board's Stamp tool, which places the armed stamp and previews a drag.
  final CanvasStampPlacement? stamping;
  final NotePlaced onNotePlace;
  final ValueChanged<Offset>? onTextPlace;

  /// The Frame tool's placement: a tap names where a default frame goes, a drag the box it sized.
  final NotePlaced? onFramePlace;
  final ValueChanged<Offset>? onSelectLongPress;
  final void Function(Offset world, PointerDeviceKind kind)? onSelectTap;
  final bool Function(Offset world, PointerDeviceKind kind)? grabsHandleAt;
  final VoidCallback onSelectEnd;
  final ValueChanged<Offset> onSelectDrag;
  final ValueChanged<Offset> onSelectStart;
  final VoidCallback onEraseEnd;
  final VoidCallback? onEraseCancel;
  final VoidCallback? onSelectCancel;
  final ValueChanged<Offset> onErase;
  final StrokeCommitted onStroke;
  final void Function(String key, Rect rect) onCommitTile;
  final void Function(Set<String>? tileKeys) onVideoInterest;
  final ValueChanged<String> onBringToFront;
  final ValueChanged<String> onSendToBack;
  final ValueChanged<String> onDeleteSelected;

  final ValueChanged<String>? onEditNote;
  final ValueChanged<String>? onStyleNote;
  final VoidCallback onRecenter;
  final ValueChanged<CanvasTool> onToolChanged;
  final VoidCallback onBringIntoBoard;

  /// Opens the text activity log from the board's own key.
  final VoidCallback? onShowActivityLog;
  final List<Widget> Function(
    BuildContext context,
    VoiceParticipant participant,
    VoidCallback close,
  )?
  participantMenuItemsBuilder;
  final UnwatchedTileCardBuilder? unwatchedTileCard;
  final ValueChanged<String?>? onFocusTile;
  final CameraViewBuilder cameraViewFor;
  final ScreenShareViewBuilder screenShareViewFor;
}
