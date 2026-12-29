// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The fake server of the wake-up tests while it is away: it must neither check a token nor spend a budget.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;

import '../support/wake_up_server.dart';

void main() {
  testWidgets('a server behind a proxy that says 502 answers nothing itself', (
    tester,
  ) async {
    final server = WakeUpServer(voiceChannels: 1);
    final client = server.client(
      api.SessionStore(tokens: WakeUpServer.lapsedPair),
    );
    server.intercept = (_) => http.Response('', 502);
    for (var i = 0; i < 12; i++) {
      unawaited(client.me().then<void>((_) {}, onError: (Object _) {}));
      await tester.pump(const Duration(seconds: 1));
    }
    client.close();
    await tester.pump(const Duration(seconds: 30));
    expect(server.withStatus(401), 0);
    expect(server.withStatus(429), 0);
  });
}
