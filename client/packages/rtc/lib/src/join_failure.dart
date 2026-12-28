// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a failed join is remembered as.
library;

import 'package:livekit_client/livekit_client.dart' as lk;

import 'readable_failure.dart';

/// The server's own words where it refused the call, such as why calls are off.
/// Any other answer, a proxy's error page among them, is not for reading.
Object joinFailureCause(Object error) => error is lk.ConnectException &&
        error.statusCode == 403 &&
        error.message.isNotEmpty &&
        !error.message.contains('<')
    ? CallRefused(error.message)
    : error;

/// The server refused the call and said why.
class CallRefused implements Exception, ReadableFailure {
  const CallRefused(this.reason);

  final String reason;

  @override
  String toString() => reason;
}
