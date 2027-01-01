// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Silent members on the Calls page: it shows the served setting and patches a
/// changed action or time whole.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/settings_select.dart';
import '../../support/space_screens.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

http.Response _json(Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  testWidgets('shows the served setting and patches each change whole', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(800, 2400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Map<String, dynamic> afk = {
      'timeout_minutes': 5,
      'action': 'disconnect',
      'channel_id': null,
    };
    final patches = <Map<String, dynamic>>[];
    var served = false;
    final client = MockClient((request) async {
      if (request.url.path == '/space/afk') {
        if (request.method == 'PATCH') {
          afk = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          patches.add(afk);
        }
        served = true;
        return _json(afk);
      }
      return _json({'enabled': false, 'max_height': 2160});
    });
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        apiProvider.overrideWith((ref) {
          final built = api.SlimmApi(
            baseUrl: Uri.parse('http://localhost:8080'),
            session: ref.watch(sessionProvider),
            httpClient: client,
          );
          ref.onDispose(built.close);
          return built;
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(body: SpaceVoiceScreen()),
        ),
      ),
    );
    await waitUntil(tester, () => served);
    await waitUntil(tester, () => true);

    expect(shownChoice(tester, 'Silent members'), 'After 5 minutes');
    expect(find.text('Move to'), findsNothing);
    await choose(tester, 'Then', 'Move');
    await waitUntil(tester, () => patches.isNotEmpty);
    await waitUntil(tester, () => true);

    expect(patches, [
      {'timeout_minutes': 5, 'action': 'move', 'channel_id': null},
    ]);
    expect(shownChoice(tester, 'Move to'), 'None');
    expect(
      find.text('Without a channel they are disconnected.'),
      findsOneWidget,
    );

    await choose(tester, 'Silent members', 'Do nothing');
    await waitUntil(tester, () => patches.length == 2);
    await waitUntil(tester, () => true);
    expect(patches.last, {
      'timeout_minutes': 0,
      'action': 'move',
      'channel_id': null,
    });
    expect(find.text('Then'), findsNothing);
  });
}
