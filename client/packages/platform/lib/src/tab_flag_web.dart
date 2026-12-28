// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Session storage, which outlives a reload and a crashed page's reload.
library;

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:web/web.dart' as web;

import 'tab_flag.dart';

TabFlag? tabFlag(String key) {
  try {
    web.window.sessionStorage.getItem(key);
    return _SessionFlag(key);
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.platform,
      'Session storage is unavailable; the last run is kept per device',
      error,
      stack,
    );
    return null;
  }
}

class _SessionFlag implements TabFlag {
  _SessionFlag(this.key);

  final String key;

  @override
  bool read() => web.window.sessionStorage.getItem(key) == '1';

  @override
  void write(bool value) =>
      web.window.sessionStorage.setItem(key, value ? '1' : '0');
}
