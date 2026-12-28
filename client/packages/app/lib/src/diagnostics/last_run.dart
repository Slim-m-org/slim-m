// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Notices that the last run ended while the app was on screen, which is what a
/// crash, a freeze that was killed or a lost machine looks like.
///
/// The mark is set only while the app is focused and cleared the moment it is
/// not: a phone reclaims background apps all the time, and that is no fault.
/// Each browser tab keeps its own, so one tab cannot answer for another.
library;

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_platform/platform.dart' show TabFlag, tabFlag;

/// Process-wide: there is one window and one run, whichever account is shown.
abstract final class LastRun {
  static const _key = 'last_run.on_screen';
  static _Observer? _observer;

  /// Whether the run before this one ended on screen; null until [watch] has read it.
  static bool? endedOnScreen;

  /// Reads the previous run's mark, logs it, and keeps this run's up to date.
  static Future<void> watch({TabFlag? tab}) async {
    try {
      final mark = tab ?? tabFlag(_key) ?? await _DeviceFlag.open();
      endedOnScreen = mark.read();
      if (endedOnScreen!) {
        AppLog.warning(
          LogTag.platform,
          'Last run: ended while the app was on screen',
        );
      }
      final observer = _observer = _Observer(mark);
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
    observer.mark.write(false);
    await observer.mark.saved;
  }

  @visibleForTesting
  static void reset() {
    final observer = _observer;
    if (observer != null) WidgetsBinding.instance.removeObserver(observer);
    _observer = null;
    endedOnScreen = null;
  }
}

extension on TabFlag {
  Future<void> get saved => switch (this) {
    _DeviceFlag(:final last) => last,
    _ => Future.value(),
  };
}

class _DeviceFlag implements TabFlag {
  _DeviceFlag(this._prefs);

  static Future<_DeviceFlag> open() async =>
      _DeviceFlag(await SharedPreferences.getInstance());

  final SharedPreferences _prefs;
  Future<void> last = Future.value();

  @override
  bool read() => _prefs.getBool(LastRun._key) ?? false;

  @override
  void write(bool value) => last = _prefs.setBool(LastRun._key, value);
}

class _Observer with WidgetsBindingObserver {
  _Observer(this.mark);

  final TabFlag mark;
  bool closing = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (closing) return;
    mark.write(state == AppLifecycleState.resumed);
  }
}
