// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call mini-player's card: the feed's video, its name, and the controls
/// that fit where it sits. Floats over the pane or docks in the rail.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/call_share_memory.dart';
import '../providers/call_mini_player.dart';
import '../providers/popout_window.dart';
import '../providers/share_watch.dart';
import '../providers/voice_controller.dart';
import 'focusable_video_press.dart';
import '../../../widgets/name_label.dart';

/// Whether the mini-player is on screen and where; exposed for tests.
const miniPlayerKey = Key('call_mini_player');

class MiniPlayerCard extends ConsumerWidget {
  const MiniPlayerCard({
    super.key,
    required this.feed,
    required this.onReturn,
    required this.onHide,
  });

  final MiniPlayerFeed feed;

  final VoidCallback onReturn;
  final VoidCallback onHide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final controller = ref.read(voiceControllerProvider.notifier);
    final view = switch (feed.kind) {
      FeedKind.screenShare => controller.screenShareViewFor(feed.identity),
      FeedKind.camera => controller.cameraViewFor(feed.identity),
    };
    final hide = AppIconButton(
      icon: AppIcons.dismiss,
      semanticLabel: 'Hide the mini-player',
      tooltip: 'Hide the mini-player',
      onPressed: onHide,
    );
    final stop = feed.kind == FeedKind.screenShare
        ? AppIconButton(
            icon: AppIcons.tileHide,
            semanticLabel: 'Hide stream',
            tooltip: 'Hide stream',
            onPressed: () =>
                ref.read(shareWatchProvider.notifier).stop(feed.identity),
          )
        : null;
    final popOut = ref.watch(popOutSupportedProvider)
        ? AppIconButton(
            icon: AppIcons.popOut,
            semanticLabel: 'Pop out',
            tooltip: 'Pop out',
            onPressed: () => ref.read(popOutFeedsProvider.notifier).open(feed),
          )
        : null;
    final label = switch (feed.kind) {
      FeedKind.screenShare => remoteShareLabel(
        feed.name,
        ref.watch(shareSurfaceProvider(feed.identity)),
      ),
      FeedKind.camera => feed.name,
    };

    return DecoratedBox(
      key: miniPlayerKey,
      decoration: BoxDecoration(
        color: tokens.surfaceSunken,
        borderRadius: BorderRadius.circular(AppRadii.card),
        border: Border.all(color: tokens.borderSubtle),
        boxShadow: AppShadows.canvasTile,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.card - 1),
        child: Column(
          children: [
            Expanded(
              child: FocusableVideoPress(
                semanticLabel: 'Return to the call',
                onPressed: onReturn,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(
                      color: Colors.black,
                      child: IgnorePointer(child: view),
                    ),
                    const _LabelScrim(),
                    // Mute and leave live in the call bar beside the card wherever it sits.
                    Positioned(
                      top: 0,
                      right: 0,
                      // The video is any colour, so the buttons carry their own dark backing in either theme.
                      child: Theme(
                        data: forcedDarkTheme,
                        child: DecoratedBox(
                          decoration: const BoxDecoration(
                            color: Color(0x8C000000),
                            borderRadius: BorderRadius.only(
                              bottomLeft: Radius.circular(AppRadii.card),
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [?popOut, ?stop, hide],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: AppSpacing.s8,
                      right: AppSpacing.s8,
                      bottom: AppSpacing.s4,
                      child: NameLabel(
                        label,
                        style: AppText.micro.copyWith(color: Colors.white),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Keeps the white name line legible over a bright picture.
class _LabelScrim extends StatelessWidget {
  const _LabelScrim();

  @override
  Widget build(BuildContext context) => const Positioned(
    left: 0,
    right: 0,
    bottom: 0,
    height: 28,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x00000000), Color(0xB3000000)],
          ),
        ),
      ),
    ),
  );
}
