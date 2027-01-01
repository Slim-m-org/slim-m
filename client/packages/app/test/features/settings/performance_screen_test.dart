// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Messages and files page: what stands on it, and how long messages are
/// kept - usable with analytics off, asking before it deletes, and saying from
/// which day. The canvas cap has its own file (`performance_canvas_cap_test`).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/screens/admin/performance_screen.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/settings_select.dart';
import '../../support/space_screens.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

ProviderContainer _containerFor(MockClient client) => ProviderContainer(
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

Widget _app(ProviderContainer container) => UncontrolledProviderScope(
  container: container,
  child: MaterialApp(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    home: const Scaffold(body: PerformanceScreen()),
  ),
);

http.Response _json(Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  test('only shortening or starting a window deletes history', () {
    expect(retentionDeletesHistory(from: 0, to: 30), isTrue);
    expect(retentionDeletesHistory(from: 365, to: 90), isTrue);
    expect(retentionDeletesHistory(from: 30, to: 90), isFalse);
    expect(retentionDeletesHistory(from: 30, to: 0), isFalse);
    expect(retentionDeletesHistory(from: 30, to: 30), isFalse);
  });

  testWidgets(
    'renders the capacity controls, and leaves call defaults to the voice pane',
    (tester) async {
      final client = MockClient((request) async {
        if (request.url.path == '/space/retention') {
          return _json({'retention_days': 0});
        }
        if (request.url.path == '/space/canvas-cap') {
          return _json({'object_cap': 20000});
        }
        if (request.url.path == '/space/screen-share') {
          return _json({'max_height': 2160});
        }
        if (request.url.path == '/space/attachment-limit') {
          return _json({'max_bytes': 0, 'server_max_bytes': 1 << 30});
        }
        return _json({'enabled': false});
      });
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      expect(find.text('Keep messages'), findsOneWidget);
      expect(find.text('Largest file'), findsOneWidget);
      expect(find.text('Canvas'), findsOneWidget);
      expect(find.text('20,000 objects'), findsOneWidget);
      expect(find.text('Objects on one canvas'), findsNothing);
      expect(find.text('Screen share quality'), findsNothing);
      expect(find.text('Strong noise removal'), findsNothing);
    },
  );

  testWidgets(
    'the retention section stays visible while analytics itself is off, '
    'and tapping an option patches the window',
    (tester) async {
      var retentionDays = 0;
      final patchedRetention = <int>[];
      final client = MockClient((request) async {
        if (request.url.path == '/space/retention/preview') {
          return _json({'retention_days': 30, 'messages': 1234});
        }
        if (request.url.path == '/space/canvas-cap') {
          return _json({'object_cap': 20000});
        }
        if (request.url.path == '/space/screen-share') {
          return _json({'max_height': 2160});
        }
        if (request.url.path == '/space/retention') {
          if (request.method == 'PATCH') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            retentionDays = body['retention_days'] as int;
            patchedRetention.add(retentionDays);
          }
          return _json({'retention_days': retentionDays});
        }
        return _json({'enabled': false});
      });
      final container = _containerFor(client);
      addTearDown(container.dispose);

      await tester.pumpWidget(_app(container));
      await tester.pumpAndSettle();

      expect(find.text('Keep messages'), findsOneWidget);
      expect(shownChoice(tester, 'Keep messages'), 'Forever');

      await choose(tester, 'Keep messages', '30 days');

      expect(find.text('Delete messages older than 30 days?'), findsOneWidget);
      expect(find.textContaining('1234 messages from before'), findsOneWidget);
      expect(patchedRetention, isEmpty, reason: 'nothing before confirming');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(patchedRetention, isEmpty, reason: 'cancel changes nothing');

      await choose(tester, 'Keep messages', '30 days');
      await tester.tap(find.text('Delete old messages'));
      await tester.pumpAndSettle();

      expect(patchedRetention, [30]);
      expect(
        find.text('Deletes messages from before ${retentionCutoff(30)}.'),
        findsOneWidget,
      );
    },
  );
}
