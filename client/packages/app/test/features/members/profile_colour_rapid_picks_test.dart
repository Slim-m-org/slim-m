// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Rapid colour picks end on the last one: the row moves at once, saves
/// queue behind the one in flight with only the newest kept, and a refused
/// save re-reads what the server holds instead of trusting a snapshot.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/profile_colour_row.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart'
    show AppCanvasColors, AppTokens, buildTheme, hexOfColour;
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/colour_picking.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _names = ['Pink', 'Purple', 'Blue', 'Orange', 'Green', 'Magenta'];

class _Server {
  final saved = <int>[];
  var colour = 0;
  Completer<void>? hold;
  int? refuse;

  /// Holds or refuses the profile re-read that follows the saves.
  Completer<void>? holdRead;
  var refuseRead = false;
  late final ProviderContainer container;
}

Future<_Server> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = _Server();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride((request) async {
        const json = {'content-type': 'application/json'};
        if (request.method == 'PATCH') {
          final index = (jsonDecode(request.body) as Map)['profile_color'];
          server.saved.add(index as int);
          await server.hold?.future;
          if (index == server.refuse) {
            return http.Response('{"error":"slow down"}', 429, headers: json);
          }
          server.colour = index;
        } else if (request.url.path == '/me') {
          await server.holdRead?.future;
          if (server.refuseRead) {
            return http.Response('{"error":"down"}', 503, headers: json);
          }
        }
        return http.Response(
          jsonEncode({
            'id': 'self',
            'username': 'nc1107',
            'display_name': 'Nick',
            'created_at': 0,
            'permissions': 0,
            'profile_color': server.colour,
          }),
          200,
          headers: json,
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  server.container = container;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: ProfileColourRow()),
      ),
    ),
  );
  await pumpFrames(tester);
  return server;
}

String _hex(String name) =>
    hexOfColour(AppCanvasColors.cursors[_names.indexOf(name)]);

Future<void> _pick(WidgetTester tester, String name) =>
    pickHex(tester, 'Profile colour', _hex(name));

bool _shows(WidgetTester tester, String name) =>
    find.text(_hex(name)).evaluate().isNotEmpty;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('rapid picks show at once and save only the first and last', (
    tester,
  ) async {
    final server = await _pump(tester);
    server.hold = Completer();

    for (final name in ['Purple', 'Blue', 'Orange', 'Green']) {
      await _pick(tester, name);
    }
    expect(_shows(tester, 'Green'), isTrue);

    server.hold!.complete();
    await pumpFrames(tester);

    expect(server.saved, [_names.indexOf('Purple'), _names.indexOf('Green')]);
    expect(server.colour, _names.indexOf('Green'));
    expect(_shows(tester, 'Green'), isTrue);
    expect(find.textContaining('Could not'), findsNothing);
  });

  testWidgets('a refused save shows the colour the server still holds', (
    tester,
  ) async {
    final server = await _pump(tester);
    server.refuse = _names.indexOf('Blue');

    await _pick(tester, 'Blue');
    await pumpFrames(tester);

    expect(find.textContaining('Could not save the profile colour'), findsOne);
    expect(_shows(tester, 'Pink'), isTrue);
  });

  testWidgets('a pick made during the re-read waits for it, then saves', (
    tester,
  ) async {
    final server = await _pump(tester);
    server.refuse = _names.indexOf('Purple');
    server.holdRead = Completer();

    await _pick(tester, 'Purple');
    await pumpFrames(tester);
    server.hold = Completer();
    await _pick(tester, 'Blue');
    await pumpFrames(tester);

    server.holdRead!.complete();
    await pumpFrames(tester);
    expect(_shows(tester, 'Blue'), isTrue, reason: 'Blue is still saving');
    expect(find.textContaining('Could not'), findsNothing);

    server.hold!.complete();
    await pumpFrames(tester);
    expect(server.saved, [_names.indexOf('Purple'), _names.indexOf('Blue')]);
    expect(_shows(tester, 'Blue'), isTrue);
    expect(find.textContaining('Could not'), findsNothing);
  });

  testWidgets('a good save whose re-read failed yields to the next change', (
    tester,
  ) async {
    final server = await _pump(tester);
    server.refuseRead = true;

    await _pick(tester, 'Orange');
    await pumpFrames(tester);
    expect(_shows(tester, 'Orange'), isTrue);

    server
      ..refuseRead = false
      ..colour = _names.indexOf('Green');
    server.container.invalidate(meProvider);
    await pumpFrames(tester);
    expect(_shows(tester, 'Green'), isTrue);
  });
}
