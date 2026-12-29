// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one floating dock a voice call and the canvas share, so opening the
/// canvas during a call no longer costs the call its own controls.
///
/// Before this, a call's controls (`CallControls`) lived in a full-width bar
/// at the bottom of `VoiceScreen`, and the canvas's own controls
/// (`CanvasBar`, now `CanvasToolsRow`) lived in a full-width bar at the top
/// of `CanvasPane` - and opening the canvas swapped `VoiceScreen` out
/// entirely (`ConversationPane`'s stage ternary), taking the call's controls
/// with it. The owner reported this directly: "we should still have call
/// controls while in the canvas."
///
/// [CanvasCallDock] is the fix: one [FloatingDockCard], built with whichever
/// of [call] and [canvas] apply right now, so the exact same card renders a
/// call alone, a canvas alone, or both together. Nothing here decides
/// *whether* a call is active in this channel - `canvas_pane.dart` already
/// reads that off `voiceControllerProvider` for the presence layer, and
/// passes the same answer here.
///
/// **One order, always (decision 0047): tools, edit, call, leave.** The call
/// controls never scroll - a call nobody can mute or leave is the one failure
/// this dock must never produce - and leave sits alone after a divider at the
/// far edge. The canvas toggle sits after share in the call group, so it is in
/// the same slot whether the canvas is open or not. The canvas's five tools
/// keep their own scroll-and-fade strip (decision 0004), which only scrolls
/// when even the hugged width does not fit.
///
/// **A narrow pane stacks rows in one card; a wide one draws one.** One row
/// needs [_oneRowMinWidth]; from [_twoRowMinWidth] the canvas (tools, undo,
/// redo, more) takes one row and the call group the other; only below that do
/// the five tools get a row of their own, so the eraser never scrolls out of
/// reach. The thresholds are measured, not [kCompactWidth]: between them the
/// combined row would overflow and scroll.
///
/// **The gaps either side of the divider shrank from [AppSpacing.s12] to
/// [AppSpacing.s8], the same compaction pass as `FloatingDockCard`'s own
/// inset and `voice_call_controls.dart`'s control size.** Nothing here
/// bounds a touch target - the row stays two rows below [kCompactWidth]
/// regardless, so a phone never sees this branch at all - so there was
/// nothing stopping the gap from tightening alongside everything else.
library;

import '../widgets/canvas_clear_scope.dart' show CanvasScopedClear;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../providers/armed_stamp.dart' show canvasStampsSupportedProvider;
import '../../voice/widgets/bot_call_controls.dart';
import '../../voice/widgets/dock_item.dart';
import '../../voice/widgets/call_leave_button.dart';
import '../../voice/widgets/dock_solo_controls.dart';
import '../../voice/widgets/voice_call_controls.dart';
import '../../voice/providers/voice_controller.dart';
import '../../voice/providers/voice_flags.dart';
import '../../../widgets/floating_dock_card.dart';
import '../providers/canvas_edge_style.dart';
import '../providers/canvas_toggle_refocus.dart';
import 'canvas_compact_dock.dart';
import 'canvas_dock_toggle.dart';
import 'canvas_dock_group.dart';
import 'canvas_dock_tools.dart';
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

/// The narrowest pane each layout fits, measured with one armed options caret out;
/// a finger's buttons are wider but carry their own gaps.
///
/// [oneRow]: the tools and the call side by side, else two rows. [twoRows]: tools
/// and undo, redo and more on one row; the call group beside it must also pass
/// [callRowFitFor], and anything narrower gives the five tools a row of their
/// own. [optionalTool]: one tool button and its gap, for each of the stamp and
/// connect tools the server offers.
typedef _DockRoom = ({double oneRow, double twoRows, double optionalTool});

const _DockRoom _pointerRoom = (oneRow: 790, twoRows: 410, optionalTool: 34);
const _DockRoom _touchRoom = (oneRow: 808, twoRows: 454, optionalTool: 44);

enum _DockLayout { oneRow, twoRows, stacked }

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
  /// the overflow and close move to the header (`CanvasCompactEditGroup`).
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final call = this.call;
    final canvas = this.canvas;
    if (compact && canvas != null) {
      return CanvasCompactDock(call: call, canvas: canvas);
    }
    if (call == null) {
      return LayoutBuilder(
        builder: (context, constraints) => FloatingDockCard(
          rows: constraints.maxWidth >= kCompactWidth
              ? [_inlineCanvasRow(canvas!)]
              : _stackedCanvasRows(canvas!),
        ),
      );
    }
    final leave = CallLeaveButton(controller: call.controller);
    final bots = botCallControlsFor(ref, call.channelId);
    if (canvas == null) {
      return LayoutBuilder(
        // Distinct from the canvas branch below, or the open/close swap reuses a stale layout.
        key: const ValueKey('call-only'),
        builder: (context, constraints) => FloatingDockCard(
          trailing: leave,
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
      );
    }
    final room = AppTouchTargets.of(context) ? _touchRoom : _pointerRoom;
    final stamp =
        (ref.watch(canvasStampsSupportedProvider) ? room.optionalTool : 0) +
        (ref.watch(canvasEdgesSupportedProvider) ? room.optionalTool : 0);
    final toggle = _toggle(
      canvas,
      ref.read(canvasToggleRefocusProvider.notifier),
    );
    final inline = dockInlineCount(
      context,
      ref,
      CallRowOptions(
        width: 0,
        controller: call.controller,
        voice: call.voice,
        handInRow: false,
        toggle: toggle,
      ),
    );
    // The baseline row holds one optional button, More; each pinned one widens it.
    final extra =
        (inline.count > 1 ? inline.count - 1 : 0) * dockButtonExtent(context) +
        (inline.musicCaret
            ? dockExtraExtent(context) - dockButtonExtent(context)
            : 0.0) +
        stamp;
    return LayoutBuilder(
      key: const ValueKey('call-and-canvas'),
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final callFits =
            callRowFitFor(
              context,
              ref,
              CallRowOptions(
                width: width,
                controller: call.controller,
                voice: call.voice,
                handInRow: false,
                toggle: toggle,
              ),
              extras: dockExtras(
                ref,
                alone: soloMusicInDock(context, ref),
                toggle: toggle,
              ),
            ) ==
            DockFit.pinned;
        final layout = width >= room.oneRow + extra
            ? _DockLayout.oneRow
            : width >= room.twoRows + stamp && callFits
            ? _DockLayout.twoRows
            : _DockLayout.stacked;
        return FloatingDockCard(
          trailing: leave,
          rows: [
            ?bots,
            ..._dockRows(context, ref, canvas, call, layout, width),
          ],
        );
      },
    );
  }

  static Widget _inlineCanvasRow(CanvasDockData canvas) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(child: CanvasDockToolsRow(canvas: canvas)),
      ..._toggleAfterGap(canvas),
    ],
  );

  /// Tools on their own row so the eraser never scrolls out of reach; undo,
  /// the overflow and the canvas toggle share the row beneath.
  /// Tools and call controls in one row, two rows, or stacked, by available width.
  List<Widget> _dockRows(
    BuildContext context,
    WidgetRef ref,
    CanvasDockData canvas,
    CallDockData call,
    _DockLayout layout,
    double width,
  ) {
    if (layout == _DockLayout.oneRow) {
      return [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: CanvasDockToolsRow(canvas: canvas)),
            const CanvasDockSectionDivider(),
            _callRow(
              context,
              ref,
              call,
              toggle: _toggle(
                canvas,
                ref.read(canvasToggleRefocusProvider.notifier),
              ),
            ),
          ],
        ),
      ];
    }
    if (layout == _DockLayout.twoRows) {
      return [
        CanvasDockToolsRow(canvas: canvas),
        ...callRowsWithExtras(
          context,
          ref,
          CallRowOptions(
            width: width,
            controller: call.controller,
            voice: call.voice,
            handInRow: false,
            toggle: _toggle(
              canvas,
              ref.read(canvasToggleRefocusProvider.notifier),
            ),
            hints: false,
          ),
        ),
      ];
    }
    return [
      ..._stackedCanvasRows(canvas),
      ...callRowsWithExtras(
        context,
        ref,
        CallRowOptions(
          width: width,
          controller: call.controller,
          voice: call.voice,
          handInRow: false,
          hints: false,
        ),
      ),
    ];
  }

  static List<Widget> _stackedCanvasRows(CanvasDockData canvas) {
    return [
      if (canvas.showsTools)
        CanvasDockToolsRow(canvas: canvas, part: CanvasToolsRowPart.toolsOnly),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CanvasDockToolsRow(canvas: canvas, part: CanvasToolsRowPart.editOnly),
          ..._toggleAfterGap(canvas),
        ],
      ),
    ];
  }

  static Widget _callRow(
    BuildContext context,
    WidgetRef ref,
    CallDockData call, {
    DockItem? toggle,
  }) => CallControls(
    controller: call.controller,
    voice: call.voice,
    hints: false,
    extras: dockExtras(
      ref,
      alone: soloMusicInDock(context, ref),
      toggle: toggle,
    ),
  );

  static DockItem? _toggle(
    CanvasDockData canvas, [
    StateController<bool>? refocus,
  ]) {
    if (canvas.fullscreen) {
      return exitFullscreenItem(canvas.onToggleFullscreen);
    }
    final close = canvas.onClose;
    return close == null
        ? null
        : canvasToggleItem(open: true, onPressed: close, refocus: refocus);
  }

  static List<Widget> _toggleAfterGap(CanvasDockData canvas) => [
    if (_toggle(canvas) case final toggle?) ...[
      const CanvasDockGroupDivider(),
      toggle.inline,
    ],
  ];
}
