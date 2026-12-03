// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The phone composer's emoji and GIF panel at iPhone size under a composer
/// bar, in both themes: one top row, a hairline, a tight grid to the screen
/// edge. PNGs are written only under SLIMM_UI_SNAPSHOTS=1; otherwise this
/// asserts a clean layout.
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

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

import '../support/fake_api.dart';
import '../support/mid_flight_capture.dart';
import '../ui_snapshot_support.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _colours = [
  Color(0xFF6B8E9E),
  Color(0xFFB07D62),
  Color(0xFF7A9A6B),
  Color(0xFF9C7AA8),
];

Future<Uint8List> _swatch(Color color) async {
  final recorder = PictureRecorder();
  Canvas(recorder).drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(16, 12);
  final bytes = await image.toByteData(format: ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

Future<http.Response> Function(http.Request) _handler(
  List<Uint8List> swatches,
) => (request) async {
  final path = request.url.path;
  if (path == '/gifs/trending') {
    return _json({
      'results': [
        for (var i = 0; i < 18; i++)
          {'id': 'g$i', 'title': 'gif $i', 'width': 200, 'height': 150},
      ],
    });
  }
  if (path.startsWith('/gifs/preview/g')) {
    final i = int.parse(path.substring('/gifs/preview/g'.length));
    return http.Response.bytes(
      swatches[i % swatches.length],
      200,
      headers: {'content-type': 'image/png'},
    );
  }
  return _json({'results': <Object?>[]});
};

/// A thread stub, the composer bar, the gap and the panel, as the phone shell lays them out.
Widget _scene(String theme, Widget panel) => RepaintBoundary(
  key: snapshotBoundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: snapshotThemeData(theme),
    home: Scaffold(
      body: Column(
        children: [
          const Expanded(child: Center(child: Text('Thread'))),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
            child: AppInput(placeholder: 'Message #general', onChanged: (_) {}),
          ),
          panel,
        ],
      ),
    ),
  ),
);

void main() {
  setUpAll(loadRealFonts);

  for (final (name, panel) in [
    ('gif', ComposerPanel.gif),
    ('emoji', ComposerPanel.emoji),
  ]) {
    testWidgets('composer $name panel phone (dark+light)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      tester.view.padding = const FakeViewPadding(bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.reset);
      final swatches = (await tester.runAsync(
        () => Future.wait([for (final c in _colours) _swatch(c)]),
      ))!;
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
          databaseProvider.overrideWith((ref) async {
            final db = SlimmDatabase(NativeDatabase.memory());
            ref.onDispose(db.close);
            return db;
          }),
          customEmojiProvider.overrideWith(
            (ref) async => [
              for (var i = 0; i < 60; i++)
                api.CustomEmoji(
                  id: 'e$i',
                  name: 'emoji$i',
                  uploaderId: 'u1',
                  createdAt: 1,
                ),
            ],
          ),
          mockApiOverride(_handler(swatches)),
        ],
      );
      addTearDown(container.dispose);
      Widget build(String theme) => UncontrolledProviderScope(
        container: container,
        child: _scene(
          theme,
          ComposerInlinePicker(
            request: ComposerPanelRequest(panel),
            height: 380,
            showGifTab: true,
            onSelectEmoji: (_) {},
            onPickedGif: (_) {},
            onClose: () {},
          ),
        ),
      );
      await tester.pumpWidget(build('dark'));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await checkDarkThenLight(tester, build, (theme) async {
        expect(tester.takeException(), isNull);
        await expectSettled(tester, 'composer-$name-panel-$theme');
        await writeSnapshot(tester, 'composer-$name-panel-phone-$theme');
      });
    });
  }
}
