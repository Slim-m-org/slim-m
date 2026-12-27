// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Notices that the last run ended while the app was on screen, which is what a
/// crash, a freeze that was killed or a lost machine looks like.
///
/// The mark is set only while the app is focused and cleared the moment it is
/// not: a phone reclaims background apps all the time, and that is no fault.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// Process-wide: there is one window and one run, whichever account is shown.
abstract final class LastRun {
  static const _key = 'last_run.on_screen';
  static _Observer? _observer;

  /// Whether the run before this one ended on screen; null until [watch] has read it.
  static bool? endedOnScreen;

  /// Reads the previous run's mark, logs it, and keeps this run's up to date.
  static Future<void> watch() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      endedOnScreen = prefs.getBool(_key) ?? false;
      if (endedOnScreen!) {
        AppLog.warning(
          LogTag.platform,
          'Last run: ended while the app was on screen',
        );
      }
      final observer = _observer = _Observer(prefs);
      WidgetsBinding.instance.addObserver(observer);
      observer.didChangeAppLifecycleState(
        WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed,
      );
    } on Object catch (error, stack) {
      AppLog.swallowed(
        LogTag.platform,
        'The mark of the last run could not be read',
        error,
        stack,
      );
    }
  }

  /// A deliberate end while on screen: a quit, or a restart into an update.
  static Future<void> closed() async {
    final observer = _observer;
    if (observer == null) return;
    observer.closing = true;
    await observer.prefs.setBool(_key, false);
  }

  @visibleForTesting
  static void reset() {
    final observer = _observer;
    if (observer != null) WidgetsBinding.instance.removeObserver(observer);
    _observer = null;
    endedOnScreen = null;
  }
}

class _Observer with WidgetsBindingObserver {
  _Observer(this.prefs);

  final SharedPreferences prefs;
  bool closing = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (closing) return;
    unawaited(prefs.setBool(LastRun._key, state == AppLifecycleState.resumed));
  }
}
