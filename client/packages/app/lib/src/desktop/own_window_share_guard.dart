// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps a share of the app's own window from outliving that window's time on screen.
///
/// On Windows, capturing the app's own window while it is hidden or minimized froze
/// the UI thread for good; the share is ended while the window can still be captured.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/accounts/providers/account_host.dart';
import '../features/voice/providers/voice_controller.dart';
import '../features/voice/providers/voice_screen_share.dart';
import '../providers/app_lifecycle.dart' show appVisibleProvider;

class OwnWindowShareGuard {
  OwnWindowShareGuard({
    required VoiceScreenShare? Function() share,
    this.timeout = const Duration(seconds: 4),
  }) : _share = share;

  /// The guard for whichever account is in a call, if any.
  factory OwnWindowShareGuard.forCall(AccountHost? Function() accounts) =>
      OwnWindowShareGuard(
        share: () => accounts()?.callRuntime?.container
            .read(voiceControllerProvider.notifier)
            .share,
      );

  final VoiceScreenShare? Function() _share;

  /// How long the window waits for the share to end before it goes anyway.
  final Duration timeout;

  /// Ends a share of this window, if there is one; never throws.
  Future<void> beforeLeavingScreen() async {
    final share = _share();
    if (share == null) return;
    try {
      await share.endOwnWindowShare().timeout(timeout);
    } on TimeoutException catch (error, stack) {
      AppLog.swallowed(
        LogTag.voice,
        'The share of this window did not end in time',
        error,
        stack,
      );
    }
  }

  /// Passes the window's visibility on to the call's share watch.
  void onScreenChanged(bool onScreen) => _share()?.noteWindowHidden(!onScreen);

  /// Follows the app's visible state, which also covers a minimise no window event reports.
  ProviderSubscription<bool> follow(ProviderContainer container) =>
      container.listen(
        appVisibleProvider,
        (_, visible) => onScreenChanged(visible),
        fireImmediately: true,
      );
}
