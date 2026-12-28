// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The browser opens no raw sockets, and livekit skips its offline check there anyway.
library;

Future<bool> canReachHost(
  Uri url,
  Duration timeout, {
  bool log = true,
}) async =>
    false;
