// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas dock at phone width: two small floating cards instead of one
/// tall panel stacking three toolbars.
///
/// The tools get a card of their own, the call controls another, each one row
/// that hugs its content. Undo, the overflow and close are not here: they sit
/// in the canvas header (`CanvasCompactEditGroup`), where a phone has the
/// room that the bottom edge lacks - five tools with the pen's caret already
/// fill a 360dp row, so there was never space for them beside the tools.
/// Layout follows width, never platform (docs/design/desktop-vs-mobile.md,
/// the one rule): this is the compact branch of the same dock, not a mobile
/// copy of it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../widgets/floating_dock_card.dart';
import '../../voice/widgets/bot_call_chips.dart';
import '../../voice/widgets/call_leave_button.dart';
import '../../voice/widgets/dock_solo_controls.dart';
import '../widgets/canvas_join_call.dart';

import 'canvas_call_dock.dart';
import 'canvas_dock_data.dart';
import 'canvas_hidden_tiles.dart';
import 'canvas_dock_group.dart';
import 'canvas_dock_toggle.dart';
import 'canvas_tools_row.dart';

class CanvasCompactDock extends StatelessWidget {
  const CanvasCompactDock({super.key, required this.canvas, this.call});

  final CallDockData? call;
  final CanvasDockData canvas;

  @override
  Widget build(BuildContext context) {
    final call = this.call;
    final showTools = canvas.showsTools;
    final card = showTools || canvas.fullscreen;
    // Stretched to the wider card, so the two read as one stack and not two offset pills.
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (card)
            FloatingDockCard(
              rows: [
                if (showTools)
                  CanvasToolsRow(
                    data: canvas,
                    part: CanvasToolsRowPart.toolsOnly,
                  ),
                // The header that holds undo, the overflow and the way out is gone in fullscreen, so they move here.
                if (canvas.fullscreen)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CanvasToolsRow(
                        data: canvas,
                        part: CanvasToolsRowPart.editOnly,
                      ),
                      const CanvasDockGroupDivider(),
                      CanvasDockExitFullscreen(
                        onPressed: canvas.onToggleFullscreen,
                      ),
                    ],
                  ),
              ],
            ),
          if (card && call != null) const SizedBox(height: AppSpacing.s8),
          if (call != null)
            Consumer(
              builder: (context, ref, _) => FloatingDockCard(
                trailing: CallLeaveButton(controller: call.controller),
                rows: [
                  ...callRowsWithExtras(
                    context,
                    ref,
                    CallRowOptions(
                      // IntrinsicWidth above rules out a LayoutBuilder; the dock sits inside the pane's s12 margin.
                      width:
                          MediaQuery.sizeOf(context).width - 2 * AppSpacing.s12,
                      controller: call.controller,
                      voice: call.voice,
                      besideTools: true,
                      toggle: botCallItemFor(ref, call.channelId),
                      hints: false,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Join call, undo, the overflow menu and close, drawn in the header at phone width.
class CanvasCompactEditGroup extends StatelessWidget {
  const CanvasCompactEditGroup({
    super.key,
    required this.canvas,
    this.chatChannelId,
    this.joinChannelId,
  });

  final CanvasDockData canvas;

  /// The voice channel whose chat the overflow can open; null where there is none.
  final String? chatChannelId;

  /// The canvas channel whose call this offers to join; null where the bar has none.
  final String? joinChannelId;

  @override
  Widget build(BuildContext context) {
    final close = canvas.onClose;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (joinChannelId case final id?)
          CanvasJoinCall(channelId: id, compact: true),
        CanvasToolsRow(
          data: canvas,
          part: CanvasToolsRowPart.editOnly,
          overflowOpensBelow: true,
          chatChannelId: chatChannelId,
        ),
        if (close != null) ...[
          const CanvasDockGroupDivider(),
          CanvasDockToggle(open: true, onPressed: close),
        ],
      ],
    );
  }
}

/// [CanvasCompactEditGroup] as the phone header carries it, rebuilt when the
/// hidden set changes so a tile hidden later gets its Show row there too.
class CanvasCompactBarGroup extends StatefulWidget {
  const CanvasCompactBarGroup({
    super.key,
    required this.tileOverrides,
    required this.canvas,
    required this.channelId,
  });

  final CanvasPresenceTileOverrides tileOverrides;
  final CanvasDockData Function() canvas;
  final String channelId;

  @override
  State<CanvasCompactBarGroup> createState() => _CanvasCompactBarGroupState();
}

class _CanvasCompactBarGroupState extends State<CanvasCompactBarGroup> {
  late HiddenTileKeys _hiddenTiles = HiddenTileKeys(widget.tileOverrides);

  @override
  void didUpdateWidget(covariant CanvasCompactBarGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tileOverrides != widget.tileOverrides) {
      _hiddenTiles.dispose();
      _hiddenTiles = HiddenTileKeys(widget.tileOverrides);
    }
  }

  @override
  void dispose() {
    _hiddenTiles.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _hiddenTiles,
    builder: (context, _) => CanvasCompactEditGroup(
      canvas: widget.canvas(),
      chatChannelId: widget.channelId,
      joinChannelId: widget.channelId,
    ),
  );
}
