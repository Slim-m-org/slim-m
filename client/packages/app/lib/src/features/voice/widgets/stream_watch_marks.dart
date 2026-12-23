// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small "Watch" button a person carries while the viewer is not watching
/// their screen or camera. It stands in for a tile, so the streams that are
/// watched get the whole stage.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../providers/share_watch.dart';

/// The tile width one button needs to carry its word without covering the avatar.
const double _wordedMarkRoom = 224;

/// One button per stream of [person]'s the viewer is not watching; empty when there is none.
///
/// With less than [room] for their words they draw the glyph alone.
List<Widget> streamWatchMarks(
  WidgetRef ref,
  VoiceParticipant person, {
  required double room,
}) {
  final held = [
    for (final screenShare in const [true, false])
      if ((screenShare ? person.isScreenSharing : person.isCameraOn) &&
          streamUnwatched(ref, person.identity, screenShare: screenShare))
        screenShare,
  ];
  return [
    for (final screenShare in held)
      StreamWatchMark(
        identity: person.identity,
        name: person.name,
        screenShare: screenShare,
        compact: room < held.length * _wordedMarkRoom,
        onWatch: () =>
            watchStream(ref, person.identity, screenShare: screenShare),
      ),
  ];
}

class StreamWatchMark extends StatelessWidget {
  const StreamWatchMark({
    super.key,
    required this.identity,
    required this.name,
    required this.screenShare,
    required this.compact,
    required this.onWatch,
  });

  static Key keyFor(String identity, {required bool screenShare}) =>
      ValueKey('watch-${screenShare ? 'screen' : 'camera'}:$identity');

  final String identity;
  final String name;
  final bool screenShare;
  final bool compact;
  final VoidCallback onWatch;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final label = screenShare ? "Watch $name's screen" : "Watch $name's camera";
    final pill = Container(
      height: AppSpacing.s24,
      constraints: const BoxConstraints(minWidth: AppSpacing.s24),
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : AppSpacing.s8),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.full),
        border: Border.all(color: tokens.accent),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: AppSpacing.s4,
        children: [
          Icon(
            screenShare ? AppIcons.screenShare : AppIcons.camera,
            size: 12,
            color: tokens.accent,
          ),
          if (!compact)
            Text(
              'Watch',
              style: AppText.caption.copyWith(color: tokens.textPrimary),
            ),
        ],
      ),
    );
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: AppTouchHitArea(
        child: FocusableTapTarget(
          key: keyFor(identity, screenShare: screenShare),
          semanticLabel: label,
          onTap: onWatch,
          ringRadius: AppRadii.full,
          builder: (context, focused, hovered) => pill,
        ),
      ),
    );
  }
}
