// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a phone's startup splash (`StartupApp`, the same one desktop shows) stays
/// up past bootstrap: only while there is nothing stored to show, so a cold launch
/// never lands on an empty, disconnected home while the first catch-up runs.
///
/// `SlimMApp` reads this. Anything stored for the account clears the splash at
/// once. With nothing stored it clears when the first catch-up lands
/// ([initialSyncCompleteProvider]), or when that first attempt fails.
/// [hasFailedSinceLiveProvider] is what tells a real failure from the harmless
/// `offline` the controller rests in before its first connect - and, being a
/// latch rather than a read of the current status, it also keeps the splash from
/// coming back on every retry that follows.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../desktop/startup_screen.dart';

/// Whether the boot splash should cover the home right now. Pure so its truth
/// table is tested directly, without a real mobile host or a live socket.
///
/// - Desktop is never held here: its splash ends with bootstrap.
/// - Anything stored for this account shows at once ([hasStored]): the rail's
///   connection indicator says the rest, and catch-up updates it in place.
/// - Once the first catch-up lands ([synced]) the home shows for good.
/// - Before that, the splash holds through the resting `offline` and the
///   first `connecting` attempt, and steps aside the moment
///   [hasFailedSinceLive] latches - once, for the rest of the session, so a
///   phone with no signal reaches its cached home and stays there rather
///   than flipping back to the splash on every retry.
bool shouldShowBootSplash({
  required bool isMobile,
  required bool synced,
  required bool hasFailedSinceLive,
  bool hasStored = false,
}) {
  if (!isMobile || synced || hasStored) return false;
  return !hasFailedSinceLive;
}

/// How long the boot splash waits on that first catch-up before asking.
const bootSplashPatience = Duration(seconds: 20);

/// What the splash asks once [bootSplashPatience] has passed. A second tab
/// holding the browser's local database is the one cause a reload clears.
StartupPrompt stalledBootPrompt({
  required bool anotherTabOpen,
  required VoidCallback onRetry,
  required VoidCallback onOpenAnyway,
}) => StartupPrompt(
  title: 'Still connecting',
  detail: anotherTabOpen
      ? 'Close slim-m in other tabs, then reload.'
      : 'This is taking longer than usual.',
  primaryLabel: anotherTabOpen ? 'Reload' : 'Keep waiting',
  onPrimary: onRetry,
  secondaryLabel: 'Open anyway',
  onSecondary: onOpenAnyway,
);

/// Asks [stalledBootPrompt] once the splash has held for [bootSplashPatience].
class BootStallWatch {
  BootStallWatch({
    required this.prompt,
    required this.stillCovered,
    required this.openAnyway,
    required this.reload,
    required this.anotherTabIsOpen,
  });

  final StateController<StartupPrompt?> prompt;
  final bool Function() stillCovered;
  final VoidCallback openAnyway;
  final VoidCallback reload;
  final Future<bool> Function() anotherTabIsOpen;
  Timer? _timer;

  void arm() {
    _timer?.cancel();
    _timer = Timer(bootSplashPatience, () => unawaited(_ask()));
  }

  void cancel() => _timer?.cancel();

  Future<void> _ask() async {
    if (!stillCovered()) return;
    final otherTab = await anotherTabIsOpen();
    if (!stillCovered()) return;
    prompt.state = stalledBootPrompt(
      anotherTabOpen: otherTab,
      onRetry: () {
        prompt.state = null;
        otherTab ? reload() : arm();
      },
      onOpenAnyway: () {
        prompt.state = null;
        openAnyway();
      },
    );
  }
}
