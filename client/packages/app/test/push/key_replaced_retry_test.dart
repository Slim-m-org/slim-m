// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A replaced push key still reaches the server when the push token could not be fetched at the time.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_platform/platform.dart';

import '../features/accounts/account_host_harness.dart'
    show pumpEventQueueTimes;
import '../support/push_controller_harness.dart';

class _Token implements FcmTokenSource {
  bool down = true;

  @override
  Future<String?> getToken() async {
    if (down) throw StateError('no network');
    return 'token';
  }

  @override
  Stream<String> get onTokenRefresh => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final replaced in [true, false]) {
    final outcome = replaced ? 'is retried' : 'is left alone';
    test('a failed token fetch $outcome on return', () async {
      final token = _Token();
      var registrations = 0;
      final container = pushTestContainer(
        session: SessionStore(tokens: pushTestTokens),
        fcmChannel: FcmTokenChannel(source: token, isAndroid: true),
        httpClient: MockClient((request) async {
          if (request.url.path == '/push' && request.method == 'PUT') {
            registrations++;
          }
          return http.Response('', 204);
        }),
      );
      addTearDown(container.dispose);
      final push = container.read(pushControllerProvider.notifier);
      replaced ? push.registerAgain() : await push.register();
      await pumpEventQueueTimes();
      expect(
        container.read(pushControllerProvider),
        PushStatus.registrationFailed,
      );
      token.down = false;

      push.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await pumpEventQueueTimes();

      expect(registrations, replaced ? 1 : 0);
    });
  }
}
