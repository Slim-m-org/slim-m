// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call dock laid over a full screen video: the same controls the call
/// screen docks, folded behind a handle so nothing covers the picture until a
/// pointer nears the bottom edge or the handle is pressed. Over a bot's own
/// stream the bot's player is the card's top row, and the dock comes up with
/// the view's other controls until its handle folds it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/dock_collapse.dart';
import '../../../widgets/dock_height_reporter.dart';
import '../../../widgets/floating_dock_card.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'dock_solo_controls.dart';
import 'bot_call_controls.dart';
import 'call_leave_button.dart';
import 'stream_controls_reveal.dart' show HoverHold;

class FullscreenVideoDock extends ConsumerWidget {
  const FullscreenVideoDock({
    super.key,
    required this.identity,
    required this.awake,
    required this.onHold,
    required this.onHeight,
  });

  /// Whose stream is on the stage; a bot's player shows only over its own.
  final String identity;

  /// Whether the view's other controls are up.
  final bool awake;

  /// Keeps the view's controls up while a finger is on the dock.
  final ValueChanged<bool> onHold;

  /// Told how much of the bottom edge the dock takes now, its handle included.
  final ValueChanged<double> onHeight;

  static const Key dockKey = Key('fullscreen_video_dock');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(voiceControllerProvider.notifier);
    final voice = ref.watch(voiceFlagsProvider);
    final channelId = voice.channelId;
    final groups = [
      if (channelId != null)
        for (final group in botCallGroupsFor(ref, channelId))
          if (group.bot.botUserId == identity) group,
    ];
    return DockCollapse(
      collapsible: true,
      awake: awake && groups.isNotEmpty,
      handleShown: awake,
      builder: (context, revealed) => DockHeightReporter(
        foldedHeight: revealed ? null : dockHandleHeight,
        extraHeight: dockHandleHeight,
        onHeight: onHeight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.s12,
            0,
            AppSpacing.s12,
            AppSpacing.s12,
          ),
          child: LayoutBuilder(
            builder: (context, box) => HoverHold(
              onHold: onHold,
              child: Listener(
                onPointerDown: (_) => onHold(true),
                onPointerUp: (_) => onHold(false),
                onPointerCancel: (_) => onHold(false),
                // A tap between two buttons is not a tap on the video behind.
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: () {},
                  child: FloatingDockCard(
                    key: dockKey,
                    trailing: CallLeaveButton(controller: controller),
                    hugsWidth: true,
                    rows: [
                      if (channelId != null && groups.isNotEmpty)
                        BotCallControls(channelId: channelId, groups: groups),
                      ...callRowsWithExtras(
                        context,
                        ref,
                        CallRowOptions(
                          width: box.maxWidth,
                          controller: controller,
                          voice: voice,
                          ownsShortcuts: false,
                          // A hint over a folded dock points at nothing, and counts as seen.
                          hints: revealed,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
