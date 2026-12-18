// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A downward drag closes the phone's emoji panel: from its top row always,
/// from the grid only when the grid sits at its top. A short pull springs back.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/providers/composer_panel.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_inline_picker.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart' show SlimmDatabase;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

ProviderContainer _container([List<Override> extra = const []]) =>
    ProviderContainer(
      overrides: [
        ...extra,
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        databaseProvider.overrideWith((ref) async {
          final db = SlimmDatabase(NativeDatabase.memory());
          ref.onDispose(db.close);
          return db;
        }),
        mockApiOverride(
          (request) async => http.Response(
            jsonEncode({'results': <Object?>[]}),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      ],
    );

final _frame = find.byKey(const Key('composer-panel-frame'));
final _grid = find.byWidgetPredicate(
  (w) => w is GridView && w.scrollDirection == Axis.vertical,
);

Future<void> _open(WidgetTester tester) async {
  var closed = 0;
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = _container([
    customEmojiProvider.overrideWith(
      (ref) async => [
        for (var i = 0; i < 120; i++)
          api.CustomEmoji(
            id: 'e$i',
            name: 'e$i',
            uploaderId: 'u1',
            createdAt: 1,
          ),
      ],
    ),
  ]);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: StatefulBuilder(
              builder: (context, setState) => ComposerInlinePicker(
                request: const ComposerPanelRequest(ComposerPanel.emoji),
                height: 380,
                showGifTab: true,
                onSelectEmoji: (_) {},
                onPickedGif: (_) {},
                onClose: () => closed++,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  _closes = () => closed;
}

late int Function() _closes;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('dragging the top row down closes the panel', (tester) async {
    await _open(tester);

    await tester.drag(find.text('Search Space emoji'), const Offset(0, 160));
    await _settle(tester);

    expect(_closes(), 1);
  });

  testWidgets('dragging down on a grid at its top closes the panel', (
    tester,
  ) async {
    await _open(tester);

    await tester.drag(_grid, const Offset(0, 200));
    await _settle(tester);

    expect(_closes(), 1);
  });

  testWidgets('dragging down on a scrolled grid only scrolls it', (
    tester,
  ) async {
    await _open(tester);
    await tester.drag(_grid, const Offset(0, -600));
    await _settle(tester);
    final scrolled = tester.getRect(_frame);

    await tester.drag(_grid, const Offset(0, 150));
    await _settle(tester);

    expect(_closes(), 0);
    expect(tester.getRect(_frame), scrolled, reason: 'the panel stays put');
  });

  testWidgets('a short pull springs back instead of closing', (tester) async {
    await _open(tester);
    final before = tester.getRect(_frame);

    await tester.timedDrag(
      _grid,
      const Offset(0, 30),
      const Duration(milliseconds: 600),
    );
    await _settle(tester);

    expect(_closes(), 0);
    expect(tester.getRect(_frame), before);
  });

  testWidgets('the panel follows the finger while it is pulled', (
    tester,
  ) async {
    await _open(tester);
    final before = tester.getRect(_frame).top;

    final gesture = await tester.startGesture(tester.getCenter(_grid));
    await gesture.moveBy(const Offset(0, 20));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();

    expect(tester.getRect(_frame).top, greaterThan(before + 20));
    await gesture.up();
    await _settle(tester);
  });
}
