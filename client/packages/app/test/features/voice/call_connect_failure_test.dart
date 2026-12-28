// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/call_connect_failure.dart';
import 'package:slimm_rtc/src/join_failure.dart';

void main() {
  test('a socket that failed is told in plain words', () {
    for (final cause in [
      const WebSocketException('Failed to connect'),
      StateError('no'),
      null,
    ]) {
      expect(
        callConnectFailure(cause),
        'Could not connect to the call. Check your connection and try again.',
      );
    }
  });

  test('a refusal keeps the reason the server gave', () {
    expect(
      callConnectFailure(const CallRefused('This Space is read only.')),
      'Could not connect to the call. This Space is read only.',
    );
  });
}
