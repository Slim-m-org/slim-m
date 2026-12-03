// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which panel fills the phone composer's keyboard space: the photo strip, the
/// emoji picker or the GIF picker, one at a time.
///
/// A panel leaves in two steps when the keyboard returns. The request clears
/// at once, but the panel stays in the leaving slot until the keyboard has
/// filled its space, so the composer never drops to the screen edge and back.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart' show kCompactWidth;

enum ComposerPanel { photos, emoji, gif }

@immutable
class ComposerPanelRequest {
  const ComposerPanelRequest(this.panel, {this.gifQuery = ''});

  final ComposerPanel panel;

  /// What the GIF tab searches for as it opens, as `/gif cats` asks.
  final String gifQuery;

  /// A `/gif` with words hands focus straight to the picker's own search field.
  bool get focusesSearch => panel == ComposerPanel.gif && gifQuery.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is ComposerPanelRequest &&
      other.panel == panel &&
      other.gifQuery == gifQuery;

  @override
  int get hashCode => Object.hash(panel, gifQuery);
}

/// The panel asked for, or null when the keyboard space belongs to the keyboard.
final composerPanelProvider = StateProvider.autoDispose
    .family<ComposerPanelRequest?, String>((ref, channelId) => null);

/// The panel still covering the keyboard space while the keyboard rises to take it.
final composerPanelLeavingProvider = StateProvider.autoDispose
    .family<ComposerPanelRequest?, String>((ref, channelId) => null);

/// Whether a panel owns the space under the composer, so nothing above may reserve the home-indicator inset.
final composerPanelOccupiedProvider = Provider.autoDispose.family<bool, String>(
  (ref, channelId) =>
      ref.watch(composerPanelProvider(channelId)) != null ||
      ref.watch(composerPanelLeavingProvider(channelId)) != null,
);

/// Whether a panel owns the space under the composer at this [width]; a wide window draws none, so it reserves nothing.
bool watchComposerPanelOpen(WidgetRef ref, String channelId, double width) =>
    ref.watch(composerPanelOccupiedProvider(channelId)) &&
    width < kCompactWidth;

/// The height the soft keyboard last settled at, so a panel can take its place.
final lastKeyboardHeightProvider = StateProvider<double>((ref) => 0);

/// Opens [request] where the keyboard was, replacing any panel already there.
void openComposerPanel(
  WidgetRef ref,
  String channelId,
  ComposerPanelRequest request,
) {
  if (!request.focusesSearch) FocusManager.instance.primaryFocus?.unfocus();
  ref.read(composerPanelLeavingProvider(channelId).notifier).state = null;
  ref.read(composerPanelProvider(channelId).notifier).state = request;
}

/// Closes the panel with nothing taking its place.
void closeComposerPanel(WidgetRef ref, String channelId) {
  ref.read(composerPanelProvider(channelId).notifier).state = null;
  ref.read(composerPanelLeavingProvider(channelId).notifier).state = null;
}

/// The keyboard is coming back: the open panel stays put until it has filled the space.
void handComposerPanelToKeyboard(WidgetRef ref, String channelId) {
  final open = ref.read(composerPanelProvider(channelId));
  if (open == null) return;
  ref.read(composerPanelLeavingProvider(channelId).notifier).state = open;
  ref.read(composerPanelProvider(channelId).notifier).state = null;
}

/// How tall a panel is with no keyboard height known yet: the photo strip's own rule.
double fallbackPanelHeight(double screenHeight, double edge) =>
    (screenHeight * 0.42).clamp(240.0, 400.0) + edge;
