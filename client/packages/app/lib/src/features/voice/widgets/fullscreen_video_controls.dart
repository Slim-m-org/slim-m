// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call dock laid over a full screen video: the same controls the call
/// screen docks, folded behind a handle so nothing covers the picture until a
/// pointer nears the bottom edge or the handle is pressed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/dock_collapse.dart';
import '../../../widgets/floating_dock_card.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import 'bot_call_controls.dart';
import 'call_leave_button.dart';
import 'voice_call_controls.dart';

class FullscreenVideoDock extends ConsumerWidget {
  const FullscreenVideoDock({super.key});

  static const Key dockKey = Key('fullscreen_video_dock');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(voiceControllerProvider.notifier);
    final voice = ref.watch(voiceFlagsProvider);
    return DockCollapse(
      collapsible: true,
      builder: (context, revealed) => Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s12,
          0,
          AppSpacing.s12,
          AppSpacing.s12,
        ),
        child: FloatingDockCard(
          key: dockKey,
          trailing: CallLeaveButton(controller: controller),
          hugsWidth: true,
          rows: [
            CallControls(
              controller: controller,
              voice: voice,
              ownsShortcuts: false,
            ),
          ],
        ),
      ),
    );
  }
}

/// The call dock's own bot player (play, skip, seek, captions, audio), laid over a full screen stream.
///
/// Empty unless [identity], whose stream this is, is a bot that offers controls. [onHold] keeps the stage's controls up while a finger is on it.
class FullscreenPlayerControls extends ConsumerWidget {
  const FullscreenPlayerControls({
    super.key,
    required this.identity,
    required this.onHold,
  });

  final String identity;
  final ValueChanged<bool> onHold;

  static const Key playerKey = Key('fullscreen_video_player');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channelId = ref.watch(voiceFlagsProvider.select((v) => v.channelId));
    if (channelId == null) return const SizedBox.shrink();
    final groups = [
      for (final group in botCallGroupsFor(ref, channelId))
        if (group.bot.botUserId == identity) group,
    ];
    if (groups.isEmpty) return const SizedBox.shrink();
    return Listener(
      onPointerDown: (_) => onHold(true),
      onPointerUp: (_) => onHold(false),
      onPointerCancel: (_) => onHold(false),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s12),
        child: FloatingDockCard(
          key: playerKey,
          hugsWidth: true,
          rows: [BotCallControls(channelId: channelId, groups: groups)],
        ),
      ),
    );
  }
}
