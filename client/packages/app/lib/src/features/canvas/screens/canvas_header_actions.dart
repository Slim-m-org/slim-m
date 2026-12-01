// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the dock no longer holds at any width: undo, redo, the canvas overflow and the canvas toggle (decision 0148).
///
/// They sit in the canvas header; a window with no header (fullscreen, or too short for one) floats them in a card at the top right.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/floating_dock_card.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../../members/widgets/member_list_toggle.dart';
import '../widgets/canvas_join_call.dart';
import 'canvas_call_dock.dart';
import 'canvas_dock_group.dart';
import 'canvas_dock_toggle.dart';
import 'canvas_dock_tools.dart';
import 'canvas_tools_row.dart';

/// Join call (phone only), undo, redo, the overflow menu and the way out: close, or leave fullscreen.
class CanvasHeaderEditGroup extends StatelessWidget {
  const CanvasHeaderEditGroup({
    super.key,
    required this.canvas,
    this.chatChannelId,
    this.joinChannelId,
  });

  final CanvasDockData canvas;

  /// The voice channel whose chat the overflow can open; null where there is none.
  final String? chatChannelId;

  /// The canvas channel whose call this offers to join; null where the bar has its own Join call.
  final String? joinChannelId;

  @override
  Widget build(BuildContext context) {
    final close = canvas.onClose;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (joinChannelId case final id?)
          CanvasJoinCall(channelId: id, compact: true),
        CanvasDockToolsRow(
          canvas: canvas,
          part: CanvasToolsRowPart.editOnly,
          overflowOpensBelow: true,
          chatChannelId: chatChannelId,
        ),
        if (canvas.fullscreen) ...[
          const CanvasDockGroupDivider(),
          CanvasDockExitFullscreen(onPressed: canvas.onToggleFullscreen),
        ] else if (close != null) ...[
          const CanvasDockGroupDivider(),
          CanvasDockToggle(open: true, onPressed: close),
        ],
      ],
    );
  }
}

/// The header's actions in a card at the pane's top right, for a window without a header.
///
/// [withMembers] keeps the member-list toggle a short window loses with its header.
class CanvasCornerActions extends ConsumerWidget {
  const CanvasCornerActions({
    super.key,
    required this.canvas,
    required this.channelId,
    this.withMembers = false,
  });

  final CanvasDockData canvas;
  final String channelId;
  final bool withMembers;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDm =
        ref.watch(channelByIdProvider(channelId)).valueOrNull?.kind == 'dm';
    final members = withMembers && !isDm && MemberListToggle.fits(context);
    return Positioned(
      top: AppSpacing.s8,
      right: AppSpacing.s8,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s8,
        children: [
          FloatingDockCard(
            rows: [
              CanvasHeaderEditGroup(canvas: canvas, chatChannelId: channelId),
            ],
          ),
          if (members) const MemberListToggle(),
        ],
      ),
    );
  }
}
