// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A TCP connect to the host a call dials: the cheapest proof that the network is up.
library;

import 'dart:async';
import 'dart:io';

import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// Whether [url]'s host accepts a TCP connection within [timeout]; the socket is closed unused.
Future<bool> canReachHost(
  Uri url,
  Duration timeout, {
  bool log = true,
}) async {
  if (url.host.isEmpty) return false;
  // The timeout Socket.connect takes does not cover the host lookup.
  final connecting = Socket.connect(url.host, hostPort(url), timeout: timeout);
  try {
    (await connecting.timeout(timeout)).destroy();
    return true;
  } on Object catch (error, stack) {
    if (log) {
      AppLog.swallowed(
        LogTag.voice,
        'the call host did not take a TCP connect',
        error,
        stack,
      );
    }
    // A connect that lands after the timeout is closed unused too.
    unawaited(connecting.then((late) => late.destroy(), onError: (_) {}));
    return false;
  }
}

/// The port [url] dials: its own, else its scheme's default.
int hostPort(Uri url) {
  if (url.hasPort) return url.port;
  return const {'https', 'wss'}.contains(url.scheme) ? 443 : 80;
}
