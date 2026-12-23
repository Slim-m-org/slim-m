// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser half of `browser_reach.dart`.
///
/// A `no-cors` fetch resolves with an unreadable reply whenever the server
/// answers, and rejects only when nothing does, so it says whether the
/// address is up without needing the server to allow this origin.
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:web/web.dart' as web;

Future<bool?> answersOutsideBrowserRules(Uri server) async {
  final healthz = server.replace(path: '/healthz').toString();
  try {
    await web.window
        .fetch(
          healthz.toJS,
          web.RequestInit(mode: 'no-cors', cache: 'no-store'),
        )
        .toDart
        .timeout(const Duration(seconds: 8));
    return true;
  } on Object catch (error, stack) {
    AppLog.swallowed(
      LogTag.auth,
      'Nothing answered the reachability probe',
      error,
      stack,
    );
    return false;
  }
}

bool browserSaysOnline() => web.window.navigator.onLine;

/// Each time the browser says its network connection is back.
Stream<void> browserCameOnline() {
  late final StreamController<void> events;
  final online = (() => events.add(null)).toJS;
  events = StreamController<void>(
    onListen: () => web.window.addEventListener('online', online),
    onCancel: () => web.window.removeEventListener('online', online),
  );
  return events.stream;
}
