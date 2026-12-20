// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call mini-player: a remote screen share or camera that keeps playing,
/// in a small draggable card, once you leave the channel the call is in.
///
/// It floats only on phones, over the routed pane and never the shell around
/// it; wider windows dock it in the rail (`RailMiniPlayer`). That pane ends
/// above the voice strip and the keyboard, so neither can be covered by
/// construction; the composer sits inside the pane, so the
/// bottom corners rest above [miniPlayerComposerReserve] instead. The card
/// renders `VoiceController.screenShareViewFor`/`cameraViewFor` - the same view
/// the call screen and fullscreen route show - so moving presentation is a
/// reparent and never a second subscription. It stays off a voice channel's own
/// page, whose centred "Switch to this call" it would cover. See docs/decisions/0040.
library;

export 'mini_player_card.dart' show miniPlayerKey;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../composer/providers/composer_extent.dart';
import '../../modules/providers/running_game.dart' show gameBarReserveProvider;
import '../providers/call_mini_player.dart';
import '../providers/mini_player_shown.dart';
import '../../channels/providers/channel_by_id_provider.dart';
import '../providers/voice_flags.dart';
import '../../../routing/routes.dart';
import '../screens/dm_call_pane.dart';
import 'mini_player_card.dart';
import '../../channels/widgets/channel_rail.dart';
import '../../../widgets/floating_clearance.dart';

/// Room kept clear at the bottom of the pane for a one-line composer and its
/// typing line; a draft that grows it is measured, see [composerExtentProvider].
const miniPlayerComposerReserve = 104.0;

const _playerWidth = 192.0;

typedef _Fit = ({Size player, MiniPlayerInsets insets});

/// Wraps the routed [child] and floats the player over it while a call has a
/// feed to show and the user is somewhere other than the call.
class CallMiniPlayerHost extends ConsumerStatefulWidget {
  const CallMiniPlayerHost({
    super.key,
    required this.child,
    this.keyboardUp = false,
  });

  final Widget child;

  /// Read by the shell, above the scaffold: the scaffold strips the inset from
  /// the pane it hands down, so the host cannot see the keyboard itself.
  final bool keyboardUp;

  @override
  ConsumerState<CallMiniPlayerHost> createState() => _CallMiniPlayerHostState();
}

class _CallMiniPlayerHostState extends ConsumerState<CallMiniPlayerHost> {
  /// Set only while a finger holds the card; null means resting in a corner.
  Offset? _dragOrigin;

  @override
  Widget build(BuildContext context) {
    final selected = selectedChannelId(context);

    final callChannel = ref.watch(
      voiceFlagsProvider.select((f) => f.channelId),
    );
    final feed = ref.watch(miniPlayerShownFeedProvider(selected));
    // A voice channel page offers the call itself, centred, where a corner card would sit on its button.
    final onVoicePage =
        selected != null &&
        ref.watch(
              channelByIdProvider(selected).select((c) => c.valueOrNull?.kind),
            ) ==
            'voice';
    final visible = feed != null && !onVoicePage && !widget.keyboardUp;

    return LayoutBuilder(
      builder: (context, box) {
        final region = box.biggest;
        final fit = visible ? _fit(region) : null;
        return Stack(
          fit: StackFit.expand,
          children: [
            FloatingClearance(
              bottom: math.max(
                ref.watch(gameBarReserveProvider),
                fit == null ? 0 : _bottomClearance(fit),
              ),
              child: widget.child,
            ),
            if (fit != null) _positioned(region, fit, feed!, callChannel),
          ],
        );
      },
    );
  }

  /// How far a card resting in a bottom corner reaches above the composer.
  double _bottomClearance(_Fit fit) {
    final corner = ref.watch(miniPlayerCornerProvider);
    final bottom =
        corner == MiniPlayerCorner.bottomLeft ||
        corner == MiniPlayerCorner.bottomRight;
    if (!bottom) return 0;
    final above = fit.insets.bottom + fit.player.height;
    return math.max(0, above - ref.watch(composerExtentProvider));
  }

  /// The card's size and keep-out insets, or null where it does not fit.
  /// The call strip right below carries the controls, so the card is only its video.
  _Fit? _fit(Size region) {
    const player = Size(_playerWidth, _playerWidth * 9 / 16);
    final insets = MiniPlayerInsets(
      top: 12,
      bottom:
          math.max(
            miniPlayerComposerReserve,
            ref.watch(composerExtentProvider) + AppSpacing.s12,
          ) +
          ref.watch(gameBarReserveProvider),
    );
    if (region.width < player.width + 2 * insets.side ||
        region.height < player.height + insets.top + insets.bottom) {
      return null;
    }
    return (player: player, insets: insets);
  }

  Widget _positioned(
    Size region,
    _Fit fit,
    MiniPlayerFeed feed,
    String? callChannel,
  ) {
    final (:player, :insets) = fit;
    final corner = ref.watch(miniPlayerCornerProvider);
    final origin = _dragOrigin ?? cornerOrigin(corner, region, player, insets);
    return Stack(
      children: [
        AnimatedPositioned(
          duration: _dragOrigin != null
              ? Duration.zero
              : AppMotion.reduced(context, AppMotion.base),
          curve: AppMotion.entrance,
          left: origin.dx,
          top: origin.dy,
          width: player.width,
          height: player.height,
          child: GestureDetector(
            onPanStart: (_) => setState(() {
              _dragOrigin = cornerOrigin(corner, region, player, insets);
            }),
            onPanUpdate: (d) => setState(() {
              final next = (_dragOrigin ?? origin) + d.delta;
              _dragOrigin = Offset(
                next.dx.clamp(0, region.width - player.width),
                next.dy.clamp(0, region.height - player.height),
              );
            }),
            onPanEnd: (d) {
              final landed = nearestCorner(
                _dragOrigin ?? origin,
                d.velocity.pixelsPerSecond,
                region,
                player,
                insets,
              );
              moveMiniPlayer(ref, landed);
              setState(() => _dragOrigin = null);
            },
            // A grab cursor is the only sign on a pointer that the card moves.
            child: MouseRegion(
              cursor: _dragOrigin == null
                  ? SystemMouseCursors.grab
                  : SystemMouseCursors.grabbing,
              child: MiniPlayerCard(
                feed: feed,
                onReturn: () => _returnToCall(callChannel),
                onHide: () =>
                    ref.read(miniPlayerDismissedProvider.notifier).state = true,
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _returnToCall(String? channelId) =>
      returnToMiniPlayerCall(context, ref, channelId);
}

/// Opens the call's own channel from the card, whichever place holds it.
void returnToMiniPlayerCall(
  BuildContext context,
  WidgetRef ref,
  String? channelId,
) {
  if (channelId == null) return;
  // Same line as the voice strip's back button; see RailCallSummary.
  ref.read(dmCallOpenProvider.notifier).state = channelId;
  context.go(Routes.channel(channelId));
}
