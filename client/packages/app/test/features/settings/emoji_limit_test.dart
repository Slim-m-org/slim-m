// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The custom emoji limit on the Emoji page: the count, the sentence, the button and the save.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../ui_snapshot_support.dart';
import '../../support/space_screens.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 9999999999999,
);

http.Response _json(Object value) => http.Response(
  jsonEncode(value),
  200,
  headers: const {'content-type': 'application/json'},
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 300));
  }
}

/// The page over [count] emoji and a served [limit]; returns the limits sent back.
Future<List<int>> _open(
  WidgetTester tester, {
  required int count,
  required int? limit,
  Size size = const Size(900, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  var served = limit;
  final sent = <int>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      mockApiOverride((request) async {
        final path = request.url.path;
        if (path == '/emoji') {
          return _json([
            for (var i = 0; i < count; i++)
              {'id': 'e$i', 'name': 'e$i', 'created_at': 0},
          ]);
        }
        if (path == '/space/emoji-limit' && served != null) {
          if (request.method == 'PATCH') {
            served = (jsonDecode(request.body) as Map)['limit'] as int;
            sent.add(served!);
          }
          return _json({'limit': served});
        }
        return http.Response('{}', 404);
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const EmojiScreen(),
      ),
    ),
  );
  await _settle(tester);
  return sent;
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('the page keeps its whole title at 320 wide and large letters', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _open(tester, count: 1, limit: 100, size: const Size(320, 640));

    final title = tester.renderObject<RenderParagraph>(find.text('Emoji'));
    expect(
      title.size.width,
      greaterThanOrEqualTo(
        title.getMaxIntrinsicWidth(double.infinity).floorToDouble(),
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('over the limit it says so, keeps every row and adds no more', (
    tester,
  ) async {
    await _open(tester, count: 3, limit: 2);

    expect(find.text('3 of 2'), findsOneWidget);
    expect(find.text(':e2:'), findsOneWidget);
    expect(
      find.text('Nothing is removed, but adding waits until below the limit.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Limit reached'));
    await _settle(tester);
    expect(find.text('Choose files'), findsNothing);
  });

  testWidgets('at the limit the button and the field say why', (tester) async {
    await _open(tester, count: 2, limit: 2);

    expect(find.text('Limit reached'), findsOneWidget);
    expect(
      find.text('Limit reached, so delete one or raise it to add.'),
      findsOneWidget,
    );
  });

  testWidgets('without a limit only the count shows', (tester) async {
    await _open(tester, count: 3, limit: 0);

    expect(find.text('3'), findsOneWidget);
    expect(find.text('Create emoji'), findsOneWidget);
    expect(find.text('Empty means no limit.'), findsOneWidget);
  });

  testWidgets('saving sends the number, and an empty field sends none', (
    tester,
  ) async {
    final sent = await _open(tester, count: 3, limit: 0);
    final field = find.byKey(const ValueKey('emoji-limit-field'));

    await tester.enterText(field, '2');
    await tester.pump();
    await tester.tap(find.text('Save changes'));
    await _settle(tester);
    expect(find.text('3 of 2'), findsOneWidget);

    await tester.enterText(field, '');
    await tester.pump();
    await tester.tap(find.text('Save changes'));
    await _settle(tester);
    expect(sent, [2, 0]);
    expect(find.text('Create emoji'), findsOneWidget);
  });

  testWidgets('the limit stands below the list, and Discard takes it back', (
    tester,
  ) async {
    await _open(tester, count: 3, limit: 5);
    final field = find.byKey(const ValueKey('emoji-limit-field'));
    expect(
      tester.getTopLeft(field).dy,
      greaterThan(tester.getBottomLeft(find.text(':e2:')).dy),
    );
    expect(find.text('Save changes'), findsNothing);

    await tester.enterText(field, '9');
    await tester.pump();
    expect(find.text('1 unsaved change'), findsOneWidget);
    await tester.tap(find.text('Discard'));
    await tester.pump();
    expect(find.text('9'), findsNothing);
    expect(find.text('Save changes'), findsNothing);
  });

  testWidgets('a server without the limit shows neither field nor error', (
    tester,
  ) async {
    await _open(tester, count: 3, limit: null);
    expect(find.text('Custom emoji limit'), findsNothing);
    expect(find.text('Could not load the emoji limit.'), findsNothing);
    expect(find.text(':e0:'), findsOneWidget);
  });
}
