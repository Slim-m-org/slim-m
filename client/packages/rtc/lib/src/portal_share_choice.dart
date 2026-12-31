// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What was picked in the Linux portal's chooser: a screen or one window.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

import 'read_timeout.dart';
import 'screen_share.dart';

/// What the local share captures as the portal's or the browser's chooser answered; null before that, and wherever neither chooses.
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
  PortalShareChoice({this.every = const Duration(milliseconds: 200)});

  final Duration every;

  int _share = 0;

  /// The surface picked, or null when the portal does not say; waits as long as the chooser is open.
  ///
  /// Throws [ShareAbandoned] once [abandoned] says so or [forget] ran.
  Future<ShareSurface?> wait({required bool Function() abandoned}) async {
    forget();
    final share = _share;
    while (true) {
      final said = await _ask();
      if (share != _share || abandoned()) throw const ShareAbandoned();
      switch (said) {
        case 'window':
          return localShareSurface.value = ShareSurface.window;
        case 'monitor':
          return localShareSurface.value = ShareSurface.screen;
        case 'waiting':
          await Future<void>.delayed(every);
        default:
          return null;
      }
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
