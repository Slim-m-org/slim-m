// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two overlays `CanvasPaneBody` floats over the drawing surface: who else
/// is here, and the call-and-canvas dock.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../providers/dock_reservation.dart';
import '../../../widgets/dock_height_reporter.dart';
import '../../voice/providers/call_captions.dart';
import '../../voice/widgets/call_captions_strip.dart';
import '../../voice/widgets/hold_music_badge.dart';
import 'canvas_call_dock.dart';
import '../../../widgets/dock_collapse.dart';
import 'canvas_hidden_tiles.dart';
import 'canvas_follow_status.dart';
import 'canvas_follow_targets.dart';
import 'canvas_presence_roster.dart';
import 'canvas_summon_request.dart';
import 'canvas_view_relay.dart';

/// The follow outline when a [relay] is wired, else the plain roster; the chip and summon card are [CanvasPeerStrip].
class CanvasPeerControls extends StatelessWidget {
  const CanvasPeerControls({
    super.key,
    required this.participants,
    required this.cursors,
    required this.relay,
    required this.selfId,
    this.onAcceptSummon,
  });

  /// Runs when the person accepts a summon; the pane leaves full screen first.
  final VoidCallback? onAcceptSummon;

  final List<VoiceParticipant> participants;
  final CanvasCursors? cursors;
  final CanvasViewRelay? relay;
  final String? selfId;

  @override
  Widget build(BuildContext context) {
    final relay = this.relay;
    final cursors = this.cursors;
    if (relay == null) {
      return CanvasPresenceRoster(
        callParticipants: participants,
        cursors: cursors,
      );
    }
    if (cursors == null) return const SizedBox.shrink();
    return CanvasFollowOutline(participants: participants);
  }
}

/// The follow chip and any summon request, in the pane's chrome above the board.
class CanvasPeerStrip extends StatelessWidget {
  const CanvasPeerStrip({
    super.key,
    required this.participants,
    required this.cursors,
    required this.relay,
    required this.selfId,
    this.onAcceptSummon,
  });

  /// Runs when the person accepts a summon; the pane leaves full screen first.
  final VoidCallback? onAcceptSummon;

  final List<VoiceParticipant> participants;
  final CanvasCursors? cursors;
  final CanvasViewRelay? relay;
  final String? selfId;

  @override
  Widget build(BuildContext context) {
    final relay = this.relay;
    if (relay == null || cursors == null) return const SizedBox.shrink();
    return CanvasFollowStrip(
      participants: participants,
      below: CanvasSummonRequestCard(
        relay: relay,
        nameOf: _nameOf,
        onAccept: onAcceptSummon ?? () => unawaited(relay.acceptSummon()),
      ),
    );
  }

  String? _nameOf(String userId) => canvasFollowTargets(
    cursors: cursors?.all ?? const [],
    participants: participants,
    selfId: selfId,
  ).where((t) => t.id == userId).firstOrNull?.name;
}

const canvasCallDockKey = Key('canvas-call-dock');

/// The widest the captions strip grows over a canvas, a comfortable reading line.
const canvasCaptionsMaxWidth = 720.0;

/// The dock pinned to the bottom edge, height-reported so the surface can
/// keep its own controls clear of it.
class CanvasDockOverlay extends StatefulWidget {
  const CanvasDockOverlay({
    super.key,
    required this.call,
    required this.canvas,
    required this.tileOverrides,
    required this.compact,
  });

  final CallDockData? call;

  /// Read inside the hidden-tile listener, so a hide or show reaches the dock's restore list.
  final CanvasDockData Function() canvas;
  final CanvasPresenceTileOverrides tileOverrides;
  final bool compact;

  @override
  State<CanvasDockOverlay> createState() => _CanvasDockOverlayState();
}

class _CanvasDockOverlayState extends State<CanvasDockOverlay> {
  late HiddenTileKeys _hidden;

  @override
  void initState() {
    super.initState();
    _hidden = HiddenTileKeys(widget.tileOverrides);
  }

  @override
  void didUpdateWidget(covariant CanvasDockOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tileOverrides != widget.tileOverrides) {
      _hidden.dispose();
      _hidden = HiddenTileKeys(widget.tileOverrides);
    }
  }

  @override
  void dispose() {
    _hidden.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canvas = widget.canvas;
    // Above phone width the dock is the call's pill alone, so a canvas with no call has none.
    if (!widget.compact && widget.call == null) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.bottomCenter,
      // The margin lives inside the collapse region, so a pointer at the very edge still reaches it.
      child: DockCollapse(
        collapsible: canvas().fullscreen,
        builder: (context, revealed) => Padding(
          padding: EdgeInsets.fromLTRB(
            AppSpacing.s12,
            // Flush in fullscreen, so the handle tab sits on the dock's top edge.
            canvas().fullscreen ? 0 : AppSpacing.s12,
            AppSpacing.s12,
            AppSpacing.s12,
          ),
          child: DockHeightReporter(
            foldedHeight: revealed ? null : dockHandleHeight,
            extraHeight: canvas().fullscreen ? dockHandleHeight : 0,
            // Nothing else here rebuilds for a tile hide or show.
            child: ListenableBuilder(
              listenable: _hidden,
              builder: (context, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Inside the reported height, so the fitted board and its tiles stay above the captions.
                  if (widget.call case final call?)
                    _CanvasCaptions(channelId: call.channelId),
                  CanvasCallDock(
                    key: canvasCallDockKey,
                    call: widget.call,
                    canvas: canvas(),
                    compact: widget.compact,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Captions over the dock at a reading width, laid out only while they show,
/// so the dock keeps its own width the rest of the time.
class _CanvasCaptions extends ConsumerWidget {
  const _CanvasCaptions({required this.channelId});

  final String channelId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(captionsShownProvider(channelId))) {
      return const SizedBox.shrink();
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: canvasCaptionsMaxWidth),
      child: SizedBox(
        width: double.infinity,
        child: CallCaptionsStrip(
          channelId: channelId,
          gap: const EdgeInsets.only(bottom: AppSpacing.s8),
        ),
      ),
    );
  }
}

/// The music badge, lifted above whatever dock height is currently reserved.
class CanvasMusicBadge extends ConsumerWidget {
  const CanvasMusicBadge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reserved = ref.watch(bottomDockReservationProvider);
    return HoldMusicBadgeOverlay(
      // The dock's own bottom margin is outside what it reports.
      fallbackBottom: reserved + AppSpacing.s12 + AppSpacing.s8,
      dockHeight: reserved > 0 ? reserved : null,
    );
  }
}
