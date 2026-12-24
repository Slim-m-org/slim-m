// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What was picked in the Linux portal's chooser: a screen or one window.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'read_timeout.dart';
import 'screen_share.dart';

/// What the local share captures as the portal's chooser answered; null before that, and wherever no portal chooses.
///
/// A process-wide notifier like `localShareCapturedSize`, so the test doubles that implement `VoiceSession` stay valid.
final localShareSurface = ValueNotifier<ShareSurface?>(null);

/// A start given up before anything was published: the chooser was closed, or a stop came first.
class ShareAbandoned implements Exception {
  const ShareAbandoned();
}

const _webrtcChannel = MethodChannel('FlutterWebRTC.Method');

/// Follows the chooser of one share at a time; the plugin reads the answer off the session bus.
class PortalShareChoice {
  PortalShareChoice({
    this.every = const Duration(milliseconds: 200),
    this.patience = const Duration(seconds: 40),
  });

  final Duration every;

  /// How long a start waits before it goes on without an answer, as every share did before.
  final Duration patience;

  int _share = 0;

  /// The surface picked, or null when the portal does not say or takes longer than [patience].
  ///
  /// Throws [ShareAbandoned] once [abandoned] says so. After [patience] the answer still reaches [localShareSurface].
  Future<ShareSurface?> wait({required bool Function() abandoned}) {
    forget();
    final answered = Completer<ShareSurface?>();
    final late = Timer(patience, () {
      if (!answered.isCompleted) answered.complete(null);
    });
    unawaited(
      _follow(_share, abandoned, answered).whenComplete(late.cancel),
    );
    return answered.future;
  }

  Future<void> _follow(
    int share,
    bool Function() abandoned,
    Completer<ShareSurface?> answered,
  ) async {
    void answer(ShareSurface? surface) {
      if (surface != null) localShareSurface.value = surface;
      if (!answered.isCompleted) answered.complete(surface);
    }

    while (true) {
      final said = await _ask();
      if (share != _share || abandoned()) {
        if (!answered.isCompleted) {
          answered.completeError(const ShareAbandoned());
        }
        return;
      }
      if (said == 'window') return answer(ShareSurface.window);
      if (said == 'monitor') return answer(ShareSurface.screen);
      if (said != 'waiting') return answer(null);
      await Future<void>.delayed(every);
    }
  }

  Future<String?> _ask() async {
    try {
      return await _webrtcChannel
          .invokeMethod<String>('portalShareChoice')
          .timeout(kPollReadTimeout);
    } on Object catch (error, stack) {
      AppLog.swallowed(LogTag.voice,
          'Could not ask what was picked for sharing', error, stack);
      return null;
    }
  }

  /// Ends the share's watch and what it knew.
  void forget() {
    _share++;
    localShareSurface.value = null;
  }
}
