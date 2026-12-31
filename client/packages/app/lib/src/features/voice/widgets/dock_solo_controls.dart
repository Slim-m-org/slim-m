// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a dock's call row carries the controls that are not part of every call:
/// soundboard, transcript, the music button while alone, and the canvas toggle.
///
/// They draw in the More menu unless the person pinned them to the dock. The
/// row is always one line and never shrinks a control: as width runs out it
/// gives up pinned places, then the carets, then the camera and share buttons
/// (both move into More). Mute, deafen, More and leave always stay ([DockFit]).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../audio/hold_music_player.dart' show holdMusicAvailableProvider;
import '../providers/call_solo.dart';
import '../providers/camera_switch.dart';
import '../providers/hold_music_actions.dart';
import '../providers/raised_hands.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_settings_controller.dart';
import '../../../widgets/floating_dock_card.dart' show dockCardSidePadding;
import 'dock_item.dart';
import 'dock_items.dart';
import 'voice_call_controls.dart';
import 'hold_music_dock_toggle.dart';
import 'raise_hand_button.dart';
import 'call_availability.dart';

/// Whether the music button belongs in the dock: alone in the call and too narrow for the floating badge.
bool soloMusicInDock(BuildContext context, WidgetRef ref) {
  final available = ref.watch(holdMusicAvailableProvider);
  final alone = ref.watch(callAloneProvider);
  final badgeAside = ref.watch(holdMusicBadgeAsideProvider);
  return available && alone && (badgeAside || !holdMusicBadgeFits(context));
}

/// One dock button's width with its focus-ring reserve and the gap before it.
double dockButtonExtent(BuildContext context) {
  final touch = AppTouchTargets.of(context);
  final hitTarget = touch ? AppSizes.rowTouch : AppSizes.rowPointer;
  final chip = AppSizes.controlMd > hitTarget ? AppSizes.controlMd : hitTarget;
  return chip + 2 * (focusRingGap + focusRingWidth) + dockButtonGap(context);
}

/// The music button's width: a [dockButtonExtent] and its options caret at pointer density.
double dockExtraExtent(BuildContext context) {
  final caret = AppTouchTargets.of(context) ? 0.0 : AppSpacing.s24;
  return dockButtonExtent(context) + caret;
}

/// The music item while alone, then [toggle]: what a dock adds beside the call's own controls.
List<DockItem> dockExtras(
  WidgetRef ref, {
  required bool alone,
  DockItem? toggle,
}) => [
  if (alone)
    DockItem(
      id: 'music',
      name: 'Music',
      inline: const HoldMusicDockToggle(),
      entries: holdMusicMenuOptions(ref),
    ),
  ?toggle,
];

/// What [callRowsWithExtras] lays out beside the call row.
class CallRowOptions {
  const CallRowOptions({
    required this.width,
    required this.controller,
    required this.voice,
    this.toggle,
    this.hints = true,
    this.ownsShortcuts = true,
    this.besideTools = false,
  });

  final double width;
  final VoiceController controller;
  final VoiceFlags voice;

  /// The canvas toggle, or the bots' controls: one more optional item.
  final DockItem? toggle;

  /// See [CallControls.hints].
  final bool hints;

  /// See [CallControls.ownsShortcuts].
  final bool ownsShortcuts;

  /// Whether a canvas's tools share the card, where the hand has a pin of its own ([boardHandId]).
  final bool besideTools;

  String get handId => besideTools ? boardHandId : dockHandId;
}

/// The card rows for a call: one call row, with the optional controls inline
/// when they are pinned and [CallRowOptions.width] holds them, in More when
/// not, and without carets when even that does not fit.
List<Widget> callRowsWithExtras(
  BuildContext context,
  WidgetRef ref,
  CallRowOptions options,
) {
  final extras = dockExtras(
    ref,
    alone: soloMusicInDock(context, ref),
    toggle: options.toggle,
  );
  return [
    CallControls(
      controller: options.controller,
      voice: options.voice,
      extras: extras,
      fit: callRowFitFor(context, ref, options, extras: extras),
      pinRoom: callRowPinRoom(context, ref, options, extras: extras),
      hand: callRowHandSlot(context, ref, options, extras: extras),
      handId: options.handId,
      hints: options.hints,
      ownsShortcuts: options.ownsShortcuts,
    ),
  ];
}

/// Whether the row holds [split]'s inline items at [options]'s width.
bool _rowFits(BuildContext context, CallRowOptions options, DockSplit split) {
  final CallRowOptions(:width, :controller, :voice) = options;
  final shareCaret =
      voice.screenSharing && controller.video.screenShareNeedsSource;
  return callRowFits(
    context,
    width,
    optionalCount: split.buttonCount,
    shareCaret: shareCaret,
    musicCaret: split.inline.any((i) => i.id == 'music'),
  );
}

/// Whether the person keeps the hand in this bar, or has it up right now and should not forget it.
bool _handBelongs(WidgetRef ref, CallRowOptions options) {
  final channelId = options.voice.channelId;
  if (channelId == null || !ref.watch(handsOfferedProvider(channelId))) {
    return false;
  }
  final pinned = ref.watch(
    voiceSettingsControllerProvider.select(
      (s) => s.dockPinned.contains(options.handId),
    ),
  );
  return pinned || ref.watch(ownHandRaisedProvider);
}

/// The hand is a button of its own while the row holds it with everything the person pinned.
/// Down, it never pushes one of those out; up, it takes their place and then the carets', so that nobody forgets it.
HandSlot callRowHandSlot(
  BuildContext context,
  WidgetRef ref,
  CallRowOptions options, {
  required List<DockItem> extras,
}) {
  if (!_handBelongs(ref, options)) return HandSlot.more;
  final pinned = ref.watch(
    voiceSettingsControllerProvider.select((s) => s.dockPinned),
  );
  for (final slot in const [HandSlot.row, HandSlot.alone]) {
    final split = splitDockItems(
      _itemsFor(context, ref, options, extras, hand: slot),
      pinned: pinned,
      inlineAllowed: true,
    );
    if (_rowFits(context, options, split)) return slot;
  }
  if (listenOnlyReason(ref, options.voice) != null) return HandSlot.camera;
  if (!ref.watch(ownHandRaisedProvider)) return HandSlot.more;
  final ahead = splitDockItems(
    _itemsFor(context, ref, options, extras, hand: HandSlot.ahead),
    pinned: pinned,
    inlineAllowed: false,
  );
  final fit = _unpinnedFit(context, options, ahead);
  return fit.index < DockFit.noCamera.index ? HandSlot.ahead : HandSlot.more;
}

/// The widest form of the row for [options] that fits.
DockFit callRowFitFor(
  BuildContext context,
  WidgetRef ref,
  CallRowOptions options, {
  required List<DockItem> extras,
}) {
  final items = _itemsFor(context, ref, options, extras);
  final pinned = ref.watch(
    voiceSettingsControllerProvider.select((s) => s.dockPinned),
  );
  if (_rowFits(
    context,
    options,
    splitDockItems(items, pinned: pinned, inlineAllowed: true),
  )) {
    return DockFit.pinned;
  }
  return _unpinnedFit(
    context,
    options,
    splitDockItems(items, pinned: pinned, inlineAllowed: false),
  );
}

/// The widest form that holds [split], whose pinned controls are in More.
DockFit _unpinnedFit(
  BuildContext context,
  CallRowOptions options,
  DockSplit split,
) => _rowFits(context, options, split)
    ? DockFit.moreOnly
    : _narrowFit(context, options, optionalCount: split.buttonCount);

/// Whether every control still in More would land inline if pinned, by the same fit [callRowFitFor] applies.
bool callRowPinRoom(
  BuildContext context,
  WidgetRef ref,
  CallRowOptions options, {
  required List<DockItem> extras,
}) {
  final items = _itemsFor(context, ref, options, extras);
  final pinned = ref.watch(
    voiceSettingsControllerProvider.select((s) => s.dockPinned),
  );
  return [
    for (final item in items)
      if (!item.keepInline && !pinned.contains(item.id)) item,
  ].every(
    (candidate) => _rowFits(
      context,
      options,
      splitDockItems(
        items,
        pinned: [...pinned, candidate.id],
        inlineAllowed: true,
      ),
    ),
  );
}

List<DockItem> _itemsFor(
  BuildContext context,
  WidgetRef ref,
  CallRowOptions options,
  List<DockItem> extras, {
  HandSlot? hand,
}) => buildDockItems(
  context,
  ref,
  voice: options.voice,
  extras: extras,
  canSwitch:
      options.voice.cameraEnabled && canSwitchCamera(ref, options.controller),
  switchCameraButton: const SizedBox.shrink(),
  switchCamera: () {},
  hand: hand ?? callRowHandSlot(context, ref, options, extras: extras),
  handId: options.handId,
);

/// The hand's place in a row that is only drawn where everything pinned fits.
HandSlot roomyHandSlot(WidgetRef ref, CallRowOptions options) =>
    _handBelongs(ref, options) ? HandSlot.row : HandSlot.more;

/// How many optional buttons (More included) the pinned form of [options] draws, and whether the music one carries a caret.
({int count, bool musicCaret}) dockInlineCount(
  BuildContext context,
  WidgetRef ref,
  CallRowOptions options,
) {
  final extras = dockExtras(
    ref,
    alone: soloMusicInDock(context, ref),
    toggle: options.toggle,
  );
  final split = splitDockItems(
    _itemsFor(context, ref, options, extras, hand: roomyHandSlot(ref, options)),
    pinned: ref.watch(
      voiceSettingsControllerProvider.select((s) => s.dockPinned),
    ),
    inlineAllowed: true,
  );
  return (
    count: split.buttonCount,
    musicCaret: split.inline.any((i) => i.id == 'music'),
  );
}

/// Whether the call row plus [optionalCount] optional buttons fit one line at [width]
/// ([musicCaret]: the music button among them carries an options caret;
/// [shareCaret]: share draws its caret even at touch density, to switch source),
/// mirroring [CallDockButton]'s own fixed-size formula rather than measuring
/// real render objects - cheap, and exact, since every control here draws at
/// one of exactly two sizes and nothing here ever wraps text.
///
/// Every button sits inside an [AppFocusRing], whose own `Container` adds
/// `focusRingGap` padding plus its border's own `focusRingGap.dimensions` on
/// every edge, reserved whether or not the ring is drawn - the same
/// measured-not-assumed extra `voice_call_controls_density_test.dart`
/// already found for this same chip.
///
/// [FloatingDockCard]'s own `Container` costs an extra 2dp beyond its
/// declared padding too, for the identical reason: `Border.all()`'s default
/// 1dp width is itself `BoxDecoration.padding`, added on top rather than
/// painted over the declared padding.
bool callRowFits(
  BuildContext context,
  double width, {
  required int optionalCount,
  bool shareCaret = false,
  bool musicCaret = false,
}) {
  final touch = AppTouchTargets.of(context);
  // Measured, not derived: each caret's width less what its primary half gives back, at pointer density only; the mic, camera and share each carry one.
  final carets = touch
      ? (shareCaret ? _touchShareCaret : 0.0)
      : (musicCaret ? 4 : 3) * AppSpacing.s24;
  // mic, deafen, camera, share and leave, then the optional buttons (More included).
  return _rowWidth(context, controlCount: 5 + optionalCount, carets: carets) <=
      width;
}

double _rowWidth(
  BuildContext context, {
  required int controlCount,
  required double carets,
}) {
  final touch = AppTouchTargets.of(context);
  final hitTarget = touch ? AppSizes.rowTouch : AppSizes.rowPointer;
  final chip = AppSizes.controlMd > hitTarget ? AppSizes.controlMd : hitTarget;
  final button = chip + 2 * (focusRingGap + focusRingWidth);
  final cardPadding = dockCardSidePadding(context) * 2 + 2;
  // The divider before leave takes the place of one gap: s4, 1dp, s4.
  const leaveDivider = AppSpacing.s4 * 2 + 1;
  return carets +
      controlCount * button +
      (controlCount - 2) * dockButtonGap(context) +
      leaveDivider +
      cardPadding;
}

/// The widest of the caretless forms that holds one line.
DockFit _narrowFit(
  BuildContext context,
  CallRowOptions options, {
  required int optionalCount,
}) {
  // Share keeps its caret at pointer density.
  final caret = AppTouchTargets.of(context) ? 0.0 : AppSpacing.s24;
  bool fits(int controls, [double carets = 0]) =>
      _rowWidth(context, controlCount: controls, carets: carets) <=
      options.width;
  if (fits(5 + optionalCount, caret)) return DockFit.tight;
  if (fits(5 + optionalCount)) return DockFit.noShareCaret;
  return fits(4 + 1) ? DockFit.noCamera : DockFit.essentials;
}

/// Measured: the share caret's touch hit box plus the wider gap before share, less what the primary gives back.
const _touchShareCaret = AppSizes.rowTouch;
