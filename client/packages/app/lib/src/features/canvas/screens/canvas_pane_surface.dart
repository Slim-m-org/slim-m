// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas pane's drawing layers, bottom to top: grid, focused feed, call-tile video,
/// ink surface, object menu, module tiles, call-tile controls, note editor and edge indicators.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../providers/canvas_rights.dart';
import 'canvas_comment_badges.dart';
import 'canvas_edge_layer.dart';
import 'canvas_frame_layer.dart';
import 'canvas_focused_fit.dart';
import 'canvas_forbidden_message.dart';
import 'canvas_board_keys.dart';
import 'canvas_board_object_semantics.dart';
import 'canvas_module_tile_layer.dart';
import 'canvas_object_context_menu.dart';
import 'canvas_pane_surface_actions.dart';
import '../providers/canvas_comments.dart';
import '../providers/canvas_note_style.dart';
import '../widgets/canvas_comments_sheet.dart';
import '../providers/canvas_pen_style.dart';
import 'canvas_presence_frame.dart';
import 'canvas_presence_layer.dart';
import 'canvas_selection_semantics.dart';
import 'canvas_board_overview.dart';
import 'canvas_tool_wheel_layer.dart';
import 'canvas_world_edge_glow.dart';
import 'canvas_zoom_indicator.dart';
import 'canvas_stamp_placement.dart';
import '../providers/armed_stamp.dart';

/// Lays out the layers; the pane body owns the state and passes it in.
class CanvasPaneSurface extends StatelessWidget {
  const CanvasPaneSurface({
    super.key,
    required this.actions,
    required this.channelId,
    required this.callParticipants,
    required this.canManage,
    required this.cursorColors,
    required this.cursors,
    required this.document,
    required this.error,
    this.truncated = false,
    required this.noteEditor,
    required this.noteSpans,
    required this.textSpans,
    required this.noteSpansRevision,
    required this.pen,
    required this.remoteDrafts,
    required this.selfBubbleHidden,
    required this.selfId,
    required this.shapeKind,
    required this.tileOverrides,
    this.viewMode,
    required this.tool,
    required this.tokens,
    required this.menuRequests,
    required this.toolWheel,
    required this.presenceFrames,
    this.focusedTileKey,
    this.boardFocusNode,
    this.readOnly = false,
  });

  final CanvasPaneSurfaceActions actions;
  final String channelId;
  final List<VoiceParticipant> callParticipants;
  final bool canManage;
  final List<Color> cursorColors;
  final CanvasCursors? cursors;
  final CanvasDocument document;
  final String? error;

  /// Whether the region read was capped, so some ink is not drawn at this zoom.
  final bool truncated;
  final Widget? noteEditor;
  final NoteSpanBuilder? noteSpans;
  final NoteSpanBuilder? textSpans;
  final int noteSpansRevision;
  final CanvasPenStyle pen;
  final RemoteStrokeDrafts? remoteDrafts;
  final bool selfBubbleHidden;
  final String? selfId;
  final CanvasShapeKind shapeKind;
  final CanvasPresenceTileOverrides tileOverrides;
  final CanvasViewMode? viewMode;
  final CanvasTool tool;
  final AppTokens tokens;
  final CanvasObjectMenuRequests menuRequests;
  final CanvasToolWheelController toolWheel;
  final CanvasPresenceFrameResolver presenceFrames;

  /// The call tile whose feed fills the pane under the ink, if any.
  final String? focusedTileKey;

  /// Focus node for [CanvasBoardKeys] so the pane can return focus to the board.
  final FocusNode? boardFocusNode;

  /// A spectator: no object menu, no tool wheel, and call tiles arranged only in the personal view.
  final bool readOnly;

  void _openComments(BuildContext context, String objectId) =>
      showCanvasComments(
        context,
        channelId: channelId,
        objectId: objectId,
        canWrite: !readOnly,
        canModerate: canManage,
      );

  @override
  Widget build(BuildContext context) => CanvasBoardKeys(
    document: document,
    tool: tool,
    onOpenActions: menuRequests.request,
    onEditObject: readOnly ? null : actions.onEditNote,
    onOpenToolWheel: readOnly ? () {} : toolWheel.requestOpen,
    onPlaceNote: actions.onNotePlace,
    onPlaceText: actions.onTextPlace,
    onPlaceFrame: actions.onFramePlace == null
        ? null
        : (world) => actions.onFramePlace!(world),
    onPlaceShape: (world) => actions.onShapePlace(world, null),
    onShowActivityLog: actions.onShowActivityLog,
    focusNode: boardFocusNode,
    child: Stack(
      children: [
        // Below everything, including CanvasPresenceBackdrop - a grid line must never paint over a sent-to-back tile's own video, the bug this ordering fixes.
        CanvasGridLayer(
          document: document,
          line: tokens.borderSubtle,
          letterbox: tokens.surfaceSunken,
          sharedOutline: tokens.borderStrong,
        ),
        if (focusedTileKey case final key?)
          CanvasFocusedFit(
            document: document,
            tileKey: key,
            participants: callParticipants,
            overrides: tileOverrides,
            resolver: presenceFrames,
            hideSelfCamera: selfBubbleHidden,
            onLost: () => actions.onFocusTile?.call(null),
          ),
        // Before CanvasSurface, so every tile's video sits under the ink, drafts and cursors; its controls stay in the layer above.
        CanvasPresenceBackdrop(
          document: document,
          participants: callParticipants,
          cameraViewFor: actions.cameraViewFor,
          screenShareViewFor: actions.screenShareViewFor,
          overrides: tileOverrides,
          hideSelfCamera: selfBubbleHidden,
          resolver: presenceFrames,
        ),
        CanvasSurface(
          document: document,
          ink: AppCanvasColors.annotation,
          inkColors: canvasPenInkByKey,
          penInk: pen.color,
          strokeWidth: pen.width,
          // AppTokens.stripe: its own doc reserves it for exactly this state.
          placeholderFill: tokens.stripe,
          placeholderIcon: tokens.textDisabled,
          // AppShadows.float: its own doc names a dragged canvas object as exactly what this token is for.
          elevationShadow: AppShadows.float,
          selectionOutline: tokens.accentFill,
          selectionHandleFill: tokens.surfaceRaised,
          selectionHandleBorder: tokens.accentFill,
          touchHandles: AppTouchTargets.of(context),
          noteColor: AppCanvasColors.note,
          edgeInk: tokens.textSecondary,
          edgeLabelFill: tokens.surfaceRaised,
          shapeColor: AppCanvasColors.shape,
          notePalette: canvasNotePalette(tokens),
          noteSpans: noteSpans,
          textSpans: textSpans,
          noteSpansRevision: noteSpansRevision,
          onStroke: actions.onStroke,
          tool: tool,
          onErase: actions.onErase,
          onEraseEnd: actions.onEraseEnd,
          onEraseCancel: actions.onEraseCancel,
          onSelectStart: actions.onSelectStart,
          onSelectDrag: actions.onSelectDrag,
          onSelectEnd: actions.onSelectEnd,
          onSelectCancel: actions.onSelectCancel,
          onSelectTap: actions.onSelectTap,
          grabsHandleAt: actions.grabsHandleAt,
          onNotePlace: actions.onNotePlace,
          onTextPlace: actions.onTextPlace,
          onFramePlace: actions.onFramePlace,
          onSelectLongPress: actions.onSelectLongPress,
          onShapePlace: actions.onShapePlace,
          onStampPlace: actions.stamping?.place,
          onStampDrag: actions.stamping?.drag,
          shapeKind: shapeKind,
          cursors: cursors,
          cursorColors: cursorColors,
          cursorLabelFontFamily: AppFonts.sans,
          // Zero under reduce motion, which keeps the stepped positions.
          cursorGlide: AppMotion.reduced(context, cursorGlideDuration),
          onPointerMoved: actions.onPointerMoved,
          onPointerLeft: actions.onPointerLeft,
          remoteDrafts: remoteDrafts,
          onDraftPoint: actions.onDraftPoint,
          onDraftEnded: actions.onDraftEnded,
          onDraftCancel: actions.onDraftCancel,
          gestureController: actions.gestureController,
        ),
        Consumer(
          builder: (context, ref, _) => CanvasObjectContextMenu(
            document: document,
            canManage: canManage,
            selfId: selfId,
            requests: menuRequests,
            tool: tool,
            onBringToFront: actions.onBringToFront,
            onSendToBack: actions.onSendToBack,
            onDeleteSelected: actions.onDeleteSelected,
            onAddNoteAt: actions.onNotePlace,
            onEditNote: actions.onEditNote,
            onStyleNote: actions.onStyleNote,
            canDraw: !readOnly && !canvasErrorBlocksDrawing(error),
            readOnly: readOnly,
            onRecenter: actions.onRecenter,
            onToolChanged: actions.onToolChanged,
            wheel: toolWheel,
            onComment: ref.watch(canvasCommentsEnabledProvider)
                ? (id) => _openComments(context, id)
                : null,
          ),
        ),
        if (!readOnly)
          CanvasEdgeLayer(
            channelId: channelId,
            document: document,
            canManage: canManage,
            selfId: selfId,
            boardFocus: boardFocusNode,
          ),
        if (!readOnly)
          CanvasFrameLayer(
            channelId: channelId,
            document: document,
            canManage: canManage,
            selfId: selfId,
            boardFocus: boardFocusNode,
          ),
        // Above the menu's hit catcher, so a tile's scene takes its own taps; its header lets them through to the board.
        CanvasModuleTileLayer(document: document),
        Builder(
          builder: (context) => CanvasCommentBadges(
            channelId: channelId,
            document: document,
            onOpen: (id) => _openComments(context, id),
          ),
        ),
        if (actions.stamping case final stamping?)
          Positioned.fill(
            child: CanvasStampGhost(document: document, placement: stamping),
          ),
        if (!readOnly)
          Consumer(
            builder: (context, ref, _) => CanvasToolWheelLayer(
              stamps: ref.watch(canvasStampsSupportedProvider),
              document: document,
              controller: toolWheel,
              tool: tool,
              shapeKind: shapeKind,
              canDraw: !canvasErrorBlocksDrawing(error),
              isObjectAt: (world) =>
                  hitTestTopmost(
                    document,
                    world,
                    allowed: (stroke) => canvasOwns(
                      stroke.authorId,
                      manageCanvas: canManage,
                      selfId: selfId,
                    ),
                  ) !=
                  null,
              onToolChanged: actions.onToolChanged,
            ),
          ),
        CanvasBoardObjectSemantics(
          document: document,
          onOpenActions: menuRequests.request,
        ),
        CanvasSelectionSemantics(
          document: document,
          onOpenActions: menuRequests.request,
        ),
        // Last, on top of CanvasObjectContextMenu's hit catcher - see canvas_presence_tile.dart's own doc for why a right-click on a tile is absorbed rather than reaching an object underneath it.
        CanvasPresenceLayer(
          document: document,
          participants: callParticipants,
          overrides: tileOverrides,
          onCommit: actions.onCommitTile,
          onVideoInterest: actions.onVideoInterest,
          hideSelfCamera: selfBubbleHidden,
          tool: tool,
          participantMenuItemsBuilder: actions.participantMenuItemsBuilder,
          unwatchedTileCard: actions.unwatchedTileCard,
          resolver: presenceFrames,
          focusedKey: focusedTileKey,
          onFocus: actions.onFocusTile,
          onPointerMoved: actions.onPointerMoved,
          readOnly: readOnly,
        ),
        // Topmost and non-interactive - see its own doc for why a pan or a tile drag stopping at worldLimit otherwise looks like nothing happened.
        CanvasWorldEdgeGlow(
          document: document,
          tileOverrides: tileOverrides,
          tokens: tokens,
        ),
        // Below the zoom cluster and the dock, in the corner both leave free.
        CanvasBoardOverview(document: document, tokens: tokens),
        CanvasZoomIndicator(
          document: document,
          tokens: tokens,
          viewMode: viewMode,
          onFit: actions.onRecenter,
          onBringIn: actions.onBringIntoBoard,
          truncated: truncated,
        ),
        // Above the readouts: a style bar slid to the top left would otherwise sit under them.
        ?noteEditor,
      ],
    ),
  );
}
