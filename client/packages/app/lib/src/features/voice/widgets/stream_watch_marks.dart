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

/// One button per stream of [person]'s the viewer is not watching; empty when there is none.
///
/// They say their words until [StreamWatchMark.asIcon] makes them an eye alone.
List<StreamWatchMark> streamWatchMarks(WidgetRef ref, VoiceParticipant person) {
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
        paired: held.length > 1,
        own: person.isLocal,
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
    required this.paired,
    required this.onWatch,
    this.own = false,
    this.iconOnly = false,
  });

  /// The button itself, for tests to find.
  static Key keyFor(String identity, {required bool screenShare}) =>
      ValueKey('watch-${screenShare ? 'screen' : 'camera'}:$identity');

  /// The chip's one button for both of a person's streams.
  static Key choiceKeyFor(String identity) =>
      ValueKey('watch-choice:$identity');

  /// The height of one button.
  static const double height = AppSpacing.s24;

  /// The widest worded button, "Watch" alone and then with what it watches.
  static const double wordRoom = 72;
  static const double pairedWordRoom = 112;

  final String identity;
  final String name;
  final bool screenShare;

  /// Whether the same person has a second unwatched stream to tell apart.
  final bool paired;

  /// The viewer's own stream, hidden from their own stage: it is shown again, not watched.
  final bool own;

  final bool iconOnly;
  final VoidCallback onWatch;

  StreamWatchMark asIcon() => _copy(iconOnly: true);

  /// This button, running [then] ahead of its own press.
  StreamWatchMark after(VoidCallback then) => _copy(
    onWatch: () {
      then();
      onWatch();
    },
  );

  StreamWatchMark _copy({bool? iconOnly, VoidCallback? onWatch}) =>
      StreamWatchMark(
        identity: identity,
        name: name,
        screenShare: screenShare,
        paired: paired,
        own: own,
        iconOnly: iconOnly ?? this.iconOnly,
        onWatch: onWatch ?? this.onWatch,
      );

  /// The width an [iconOnly] button takes; two need the kind beside the eye.
  double get iconWidth => paired ? AppSpacing.s40 : AppSpacing.s24;

  String get _words {
    final verb = own ? 'Show' : 'Watch';
    return !paired
        ? verb
        : screenShare
        ? '$verb screen'
        : '$verb camera';
  }

  String get _label {
    final what = screenShare ? 'screen' : 'camera';
    return own ? 'Show your $what' : "Watch $name's $what";
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final label = _label;
    Widget glyph(IconData icon) => Icon(icon, size: 14, color: tokens.accent);
    final pill = Container(
      height: height,
      constraints: BoxConstraints(minWidth: iconOnly ? iconWidth : 0),
      padding: EdgeInsets.symmetric(horizontal: iconOnly ? 0 : AppSpacing.s8),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.control),
        border: Border.all(color: tokens.accent),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: AppSpacing.s4,
        children: [
          glyph(AppIcons.watch),
          if (!iconOnly)
            Text(
              _words,
              maxLines: 1,
              // The pill's height is fixed, and larger text would be cut by it.
              textScaler: MediaQuery.textScalerOf(
                context,
              ).clamp(maxScaleFactor: 1.4),
              style: AppText.caption.copyWith(color: tokens.textPrimary),
            )
          else if (paired)
            glyph(screenShare ? AppIcons.screenShare : AppIcons.camera),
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
          builder: (context, focused, hovered) => pill,
        ),
      ),
    );
  }
}
