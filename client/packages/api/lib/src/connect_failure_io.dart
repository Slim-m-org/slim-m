// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a failure happened before a connection existed, so no byte of the
/// request can have left this device.
library;

import 'dart:io';

/// ECONNREFUSED on Linux, macOS and Windows; only a connect attempt raises it.
const _refused = {111, 61, 10061, 1225};

/// The SDK's own words for a socket that never opened, which no read or write error uses.
const _connectMessages = [
  'failed host lookup',
  'connection failed',
  'connection refused',
  'connection timed out, host:',
  'http connection timed out',
];

/// False whenever it cannot be told, which is the side that promises nothing.
bool neverConnected(Object error) {
  if (error is HandshakeException) return true;
  if (error is! SocketException) return false;
  final message = error.message.toLowerCase();
  return _refused.contains(error.osError?.errorCode) ||
      _connectMessages.any(message.startsWith);
}
