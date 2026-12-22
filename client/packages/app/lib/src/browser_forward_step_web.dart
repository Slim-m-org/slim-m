// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser half of `browser_forward_step.dart`.
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

const _popstateWait = Duration(milliseconds: 150);

/// Goes forward one entry; false when there is none, as after a typed address.
Future<bool> stepBrowserForward() {
  final moved = Completer<bool>();
  late final JSFunction listener;
  void done(bool value) {
    web.window.removeEventListener('popstate', listener);
    if (!moved.isCompleted) moved.complete(value);
  }

  listener = ((web.Event _) => done(true)).toJS;
  web.window.addEventListener('popstate', listener);
  web.window.history.go(1);
  Timer(_popstateWait, () => done(false));
  return moved.future;
}
