// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The overlay's state, what this desktop can host, and the seams under the
/// controller that a test replaces.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart' show PortalMonitor, portalSharedMonitor;

import 'portal_screen.dart';

/// The native overlay behind its seam; a test supplies a fake.
final screenOverlayProvider = Provider<ScreenOverlay>(
  (ref) => const ChannelScreenOverlay(),
);

/// What this desktop can host, asked once; unsupported anywhere but a Linux or Windows desktop.
final screenOverlaySupportProvider = FutureProvider<OverlaySupport>((
  ref,
) async {
  if (!isLinuxHost && !isWindowsHost) return const OverlaySupport.unsupported();
  return ref.watch(screenOverlayProvider).support();
});

/// Whether the setting is worth offering here.
final screenOverlaySupportedProvider = Provider<bool>(
  (ref) =>
      ref.watch(screenOverlaySupportProvider).valueOrNull?.supported ?? false,
);

class ScreenOverlayState {
  const ScreenOverlayState({
    this.active = false,
    this.consenting = false,
    this.aspect,
  });

  /// Whether the overlay window is on the sharer's screen.
  final bool active;

  /// Whether viewers are told they may draw, which also shows their marks on the sharer's own preview.
  final bool consenting;

  /// The shared screen's width over its height, when known.
  final double? aspect;

  ScreenOverlayState copyWith({bool? active, double? Function()? aspect}) =>
      ScreenOverlayState(
        active: active ?? this.active,
        consenting: consenting,
        aspect: aspect == null ? this.aspect : aspect(),
      );
}

/// Whether this host is Windows, where the overlay windows are excluded from capture; a provider so a test can switch it.
final overlayHostIsWindowsProvider = Provider<bool>((ref) => isWindowsHost);

/// Asks the Linux portal which monitor its chooser picked; a provider so a test can answer.
final portalSharedMonitorProvider = Provider<Future<PortalMonitor?> Function()>(
  (ref) => portalSharedMonitor,
);

/// Follows the shared monitor for as long as the share runs; the screen overlay's controller tells it of layout changes and of the share's end.
final portalScreenProvider = Provider<PortalScreen>(
  (ref) => PortalScreen(ref.watch(portalSharedMonitorProvider)),
);
