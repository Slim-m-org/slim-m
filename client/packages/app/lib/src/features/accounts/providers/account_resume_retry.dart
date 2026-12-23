// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Runs a retry each time the app comes back to the front.
library;

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;

/// Calls [_retry] on every resume until [stop], for a launch read that is still missing.
class AccountResumeRetry with WidgetsBindingObserver {
  AccountResumeRetry(this._retry);

  final VoidCallback _retry;

  void start() => WidgetsBinding.instance.addObserver(this);

  void stop() => WidgetsBinding.instance.removeObserver(this);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _retry();
  }
}
