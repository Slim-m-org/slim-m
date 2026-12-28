// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A page cannot call off a WebSocket it is still opening through LiveKit, so LiveKit dials.
library;

import 'package:web_socket_channel/web_socket_channel.dart';

Future<WebSocketChannel?> dialSignalSocket(
  Uri url,
  Map<String, String>? headers, {
  required Future<void> abandoned,
  required bool persistent,
}) async =>
    null;
