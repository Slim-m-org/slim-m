// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The attachment size limit control on the Space performance screen: it
/// offers the presets that fit under the operator's ceiling and patches the
/// chosen one. Its own file because `performance_screen_test.dart` is at its
/// file-size ceiling.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/screens/admin/largest_file_row.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/settings_select.dart';
import '../../support/toast_host.dart';

const _mib = 1024 * 1024;
const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

http.Response _json(Map<String, dynamic> body, [int status = 200]) =>
    http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

Widget _app(MockClient client) => ProviderScope(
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
  child: MaterialApp(
    theme: buildTheme(Brightness.dark, AppTokens.dark),
    home: const Scaffold(body: SingleChildScrollView(child: LargestFileRow())),
  ),
);

const _label = 'Largest file';

MockClient _server({
  required int serverMax,
  int current = 0,
  List<int>? patches,
  bool refusePatch = false,
}) {
  var maxBytes = current;
  return MockClient((request) async {
    if (request.method == 'PATCH') {
      if (refusePatch) return _json({'error': 'out of range'}, 400);
      maxBytes = (jsonDecode(request.body) as Map)['max_bytes'] as int;
      patches?.add(maxBytes);
    }
    return _json({'max_bytes': maxBytes, 'server_max_bytes': serverMax});
  });
}

void main() {
  testWidgets('offers only the presets under the server maximum', (
    tester,
  ) async {
    await tester.pumpWidget(_app(_server(serverMax: 2048 * _mib)));
    await pumpFrames(tester);

    expect(shownChoice(tester, _label), 'Server maximum');
    expect(
      [for (final c in selectRow(tester, _label).choices) c.label],
      ['25 MB', '100 MB', '500 MB', '1 GB', 'Server maximum'],
    );
  });

  testWidgets('choosing a preset patches its size in bytes', (tester) async {
    final patches = <int>[];
    await tester.pumpWidget(
      _app(_server(serverMax: 2048 * _mib, patches: patches)),
    );
    await pumpFrames(tester);
    await choose(tester, _label, '500 MB');

    expect(patches, [500 * _mib]);
    expect(shownChoice(tester, _label), '500 MB');
  });

  testWidgets('Server maximum clears the admin limit with 0', (tester) async {
    final patches = <int>[];
    await tester.pumpWidget(
      _app(
        _server(serverMax: 2048 * _mib, current: 100 * _mib, patches: patches),
      ),
    );
    await pumpFrames(tester);
    await choose(tester, _label, 'Server maximum');

    expect(patches, [0]);
  });

  testWidgets('a refused change shows a persistent error, not a snackbar', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(_server(serverMax: 2048 * _mib, refusePatch: true)),
    );
    await pumpFrames(tester);
    await choose(tester, _label, '100 MB');

    expect(find.byWidgetPredicate((w) => w is AppErrorState), findsOneWidget);
    expect(errorToasts(tester), isEmpty);
    expect(shownChoice(tester, _label), 'Server maximum');
  });

  testWidgets(
    'every choice, one between the presets too, is on screen at 360',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _app(_server(serverMax: 20480 * _mib, current: 7 * 1024 * _mib)),
      );
      await pumpFrames(tester);
      await openChoices(tester, _label);

      for (final label in ['25 MB', '10 GB', '7 GB', 'Server maximum']) {
        final rect = tester.getRect(find.text(label).last);
        expect(rect.left, greaterThanOrEqualTo(0), reason: label);
        expect(rect.right, lessThanOrEqualTo(360), reason: label);
      }
      expect(tester.takeException(), isNull);
    },
  );
}
