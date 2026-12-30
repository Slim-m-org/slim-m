// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a camera or screen-share tile shows, split so ink paints between the video body (`CanvasPresenceBackdrop`) and the name badge (`CanvasPresenceLayer`).
/// Purely visual; interaction lives in `canvas_presence_tile.dart`.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../messages/widgets/media_label.dart';
import '../../voice/widgets/call_facts.dart';
import 'canvas_presence_geometry.dart' show presenceScreenLabel;

/// A camera tile's live video in its tile chrome. A tile only exists while the
/// camera is on, so there is no avatar fallback here: people without a feed
/// are in the dock's roster instead (decision 0086).
class CanvasPresenceBubble extends StatelessWidget {
  const CanvasPresenceBubble({super.key, required this.cameraView});

  final Widget cameraView;

  @override
  Widget build(BuildContext context) => _TileChrome(
    body: DecoratedBox(
      decoration: const BoxDecoration(color: Color(0xFF000000)),
      child: cameraView,
    ),
  );
}

/// A screen-share tile's live video in its tile chrome.
class CanvasScreenShareBubble extends StatelessWidget {
  const CanvasScreenShareBubble({super.key, required this.view});

  final Widget view;

  @override
  Widget build(BuildContext context) => _TileChrome(
    body: DecoratedBox(
      decoration: const BoxDecoration(color: Color(0xFF000000)),
      child: view,
    ),
  );
}

/// The name and mic state over a camera tile's corner.
class CanvasCameraBadge extends StatelessWidget {
  const CanvasCameraBadge({super.key, required this.participant});

  final VoiceParticipant participant;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final name = participant.isLocal
        ? '${participant.name} (you)'
        : participant.name;
    final away = participant.awayWord;
    final glyph = participant.callGlyph;
    return _BadgeCorner(
      child: MediaLabelChip(
        label: away == null ? name : '$name, ${away.toLowerCase()}',
        icon: glyph ?? AppIcons.mic,
        iconColor: glyph == null && away == null
            ? tokens.accent
            : tokens.textSecondary,
      ),
    );
  }
}

/// A screen share's name badge, shown on hover so a permanent chip does not crowd the video.
/// [PointerRevealed] reads the mouse tracker, so a pure touch device keeps it always on.
class CanvasScreenShareBadge extends StatelessWidget {
  const CanvasScreenShareBadge({super.key, required this.participant});

  final VoiceParticipant participant;

  @override
  Widget build(BuildContext context) => PointerRevealed(
    interactive: true,
    builder: (context, revealed) => _BadgeCorner(
      child: RevealFade(
        revealed: revealed,
        child: MediaLabelChip(
          icon: AppIcons.screenShare,
          label: presenceScreenLabel(participant),
        ),
      ),
    ),
  );
}

class _BadgeCorner extends StatelessWidget {
  const _BadgeCorner({required this.child});

  final Widget child;

  // Clipped to the tile's rounded edge, as the badge was when it sat inside the video's own clip.
  @override
  Widget build(BuildContext context) => IgnorePointer(
    // The tile's own label already names whose it is.
    child: ExcludeSemantics(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.window),
        child: Stack(children: [Positioned(left: 6, bottom: 6, child: child)]),
      ),
    ),
  );
}

class _TileChrome extends StatelessWidget {
  const _TileChrome({required this.body});

  final Widget body;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      // AppRadii.window with AppShadows.canvasTile: a tile floats over the grid, but permanently, so it takes the resting-tile lift rather than float's picked-up one.
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadii.window),
        boxShadow: AppShadows.canvasTile,
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadii.window),
        child: Container(
          decoration: BoxDecoration(
            color: tokens.surfaceRaised,
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: body,
        ),
      ),
    );
  }
}
