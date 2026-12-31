// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What stands in for the preview of our own share where it would show the app inside itself.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart' show ShareSurface;

import '../providers/own_share_preview.dart';
import '../providers/voice_flags.dart';
import 'share_paused_notice.dart' show shareStallOf;
import 'unwatched_feed.dart';
import 'video_state_card.dart';

const showOwnShareLabel = 'Show preview';
const hideOwnShareLabel = 'Hide preview';

/// Where a preview stands, when that is not a page of the main window.
enum OwnSharePlace {
  /// Its own window, on a monitor nobody can name, whose picture takes no presses.
  popOut,

  /// The board's backdrop: the tile above it carries the panel.
  canvas,
}

class OwnSharePlaceScope extends InheritedWidget {
  const OwnSharePlaceScope({
    super.key,
    required this.place,
    required super.child,
  });

  final OwnSharePlace place;

  static OwnSharePlace? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<OwnSharePlaceScope>()?.place;

  @override
  bool updateShouldNotify(OwnSharePlaceScope oldWidget) =>
      place != oldWidget.place;
}

/// Draws [child], the preview of our own share, only where it cannot mirror.
class OwnShareGate extends ConsumerWidget {
  const OwnShareGate({
    super.key,
    required this.identity,
    required this.name,
    required this.child,
  });

  final String identity;
  final String name;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preview = ref.watch(ownSharePreviewProvider);
    final place = OwnSharePlaceScope.maybeOf(context);
    final wholeScreen =
        ref.watch(ownShareSurfaceProvider) == ShareSurface.screen;
    final adrift = place == OwnSharePlace.popOut && wholeScreen;
    if (preview.draws && !adrift) return child;
    if (place == OwnSharePlace.canvas) return const UnwatchedFeedFill();
    return OwnSharePanel(
      identity: identity,
      name: name,
      pressable: place == null,
      adrift: adrift,
    );
  }
}

/// Says that we share, why there is no preview, and offers it where it may be fine.
class OwnSharePanel extends ConsumerWidget {
  const OwnSharePanel({
    super.key,
    required this.identity,
    required this.name,
    this.pressable = true,
    this.adrift = false,
    this.overFill = false,
  });

  final String identity;
  final String name;
  final bool pressable;

  /// Stands on a monitor nobody can name, so it claims nothing about it.
  final bool adrift;

  /// Drawn over a fill the caller already paints; see [VideoStateCard.transparent].
  final bool overFill;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preview = ref.watch(ownSharePreviewProvider);
    final unsure = adrift || preview == OwnSharePreview.mayMirror;
    final window = ref.watch(ownShareSurfaceProvider) != ShareSurface.screen;
    final stall = ref.watch(voiceFlagsProvider.select(shareStallOf));
    final offers = pressable && unsure;
    return VideoStateCard(
      icon: AppIcons.screenShare,
      title: stall?.label ?? _title(window: window, unsure: unsure),
      subtitle: stall != null
          ? null
          : unsure
          ? 'The preview may show inside itself.'
          : 'A preview would show inside itself.',
      identity: identity,
      name: name,
      actionLabel: offers ? showOwnShareLabel : null,
      onAction: offers
          ? () => ref.read(ownShareAnywayProvider.notifier).show()
          : null,
      transparent: overFill,
    );
  }

  static String _title({required bool window, required bool unsure}) {
    if (window) {
      return unsure
          ? "You're sharing a window"
          : "You're sharing the slim-m window";
    }
    return unsure ? "You're sharing a screen" : "You're sharing this screen";
  }
}
