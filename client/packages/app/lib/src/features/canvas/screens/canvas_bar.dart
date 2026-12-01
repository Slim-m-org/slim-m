// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas pane's own minimal identity strip.
///
/// This used to be the canvas's entire toolbar - five tools, undo, the
/// overflow menu and close, all pinned across the top with the interactive
/// controls pushed to the far corner. The owner reported the flow did not
/// work: the controls sat far from the hand doing the drawing, and opening
/// the canvas during a call made the call's own controls disappear outright.
/// Both are fixed by moving every interactive control into `CanvasCallDock`,
/// a floating card near the bottom of the pane - see that file's own doc for
/// the full reasoning. What is left here is purely identity: an icon, a
/// label, and the screen-reader landmark `canvas_pane_semantics_test.dart`
/// already depends on. Nothing here is a button.
///
/// The label used to say only "Canvas", dropped as a side effect of that
/// same pass rather than a considered choice: with several voice channels
/// each carrying their own canvas, alt-tabbing back gave no way to tell
/// which one this was, unlike the voice call header beside it. [channelId]
/// resolves the channel's own name through `channelByIdProvider`, the same
/// row `CallChannelName` reads, so a DM's canvas names its peer the
/// identical way `_DmCallBar` already does.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../widgets/floating_dock_card.dart' show DockVerticalDivider;
import '../../channels/providers/channel_by_id_provider.dart';
import '../../voice/widgets/call_header_facts.dart';
import 'canvas_bar_actions.dart';

/// Below this the header keeps its actions and drops the call's count and timer.
const _tightWidth = 520.0;

class CanvasBar extends ConsumerWidget {
  const CanvasBar({
    super.key,
    required this.channelId,
    this.trailing,
    this.edit,
  });

  final String channelId;

  /// Join call, undo, the overflow and close at phone width; null where the dock has them.
  final Widget? trailing;

  /// Undo, redo, the overflow and the canvas toggle ahead of the pointer-width actions; null where [trailing] holds them.
  final Widget? edit;

  @override
  Widget build(BuildContext context, WidgetRef ref) => LayoutBuilder(
    builder: (context, box) => _bar(context, ref, box.maxWidth < _tightWidth),
  );

  Widget _bar(BuildContext context, WidgetRef ref, bool tight) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final channel = ref.watch(channelByIdProvider(channelId)).valueOrNull;
    final isDm = channel?.kind == 'dm';
    final board = channel?.isCanvasChannel ?? false;
    final phoneControls = trailing;
    final compact = phoneControls != null;
    final line = CallHeaderLine(
      channelId: channelId,
      // A canvas channel is its board, so its name needs no mode beside it.
      mode: board ? null : 'Canvas',
      stacked: compact,
      showFacts: !tight,
      // A phone gives the glyph's width to the title; the back arrow and the board already say what this is.
      leading: compact
          ? Semantics(
              label: board ? 'Canvas channel' : 'Canvas',
              child: const SizedBox.shrink(),
            )
          : Padding(
              padding: const EdgeInsets.only(right: AppSpacing.s8),
              child: Icon(
                AppIcons.canvas,
                size: AppSizes.icon16,
                color: tokens.textSecondary,
              ),
            ),
    );
    final edit = this.edit;
    final actions =
        phoneControls ??
        Row(
          mainAxisSize: MainAxisSize.min,
          spacing: AppSpacing.s8,
          children: [
            if (edit != null) ...[edit, const DockVerticalDivider()],
            CanvasBarActions(channelId: channelId, isDm: isDm),
          ],
        );
    return Container(
      height: compact ? AppSizes.rowTouch + AppSpacing.s8 : AppSizes.headerBar,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? AppSizes.paneGutterCompact : AppSizes.paneGutter,
      ),
      alignment: Alignment.centerLeft,
      // Raised off the drawing surface so the strip reads as a pane header, not canvas.
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
      ),
      child: Row(
        children: [
          // A canvas channel has no close, so a phone leaves it the way any channel is left.
          if (board && compact) const _BackToChannels(),
          Expanded(child: line),
          const SizedBox(width: AppSpacing.s8),
          actions,
        ],
      ),
    );
  }
}

class _BackToChannels extends StatelessWidget {
  const _BackToChannels();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: AppSpacing.s8),
    child: AppIconButton(
      icon: AppIcons.back,
      semanticLabel: 'Back to channels',
      tooltip: 'Back to channels',
      onPressed: () => context.go(Routes.channels),
    ),
  );
}
