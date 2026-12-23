// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Closing a photo or a full page must not bring back a keyboard the person hid, through the app's own router and chrome.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/messages/widgets/fullscreen_image_viewer.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../support/fake_api.dart';
import '../support/fake_sync.dart';
import '../support/synthetic_png.dart';

const _channel = '018f0000-0000-7000-8000-0000000000c1';

/// Shown in the empty composer, over its field.
final _hint = find.byKey(const Key('composer-hint'));

/// The composer of an open channel, focused with the phone's keyboard up.
Future<Future<void> Function()> _typingInAChannel(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = SlimmDatabase(NativeDatabase.memory());
  await MessageStore(db).upsertChannels([
    const api.Channel(
      id: _channel,
      name: 'general',
      kind: 'text',
      createdAt: 0,
    ),
  ]);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      databaseProvider.overrideWith((ref) => db),
      mockApiOverride((_) async => throw StateError('no network')),
    ],
  );
  container
      .read(chosenServerProvider.notifier)
      .restore(Uri.parse('http://localhost:8080'));
  container
      .read(sessionProvider)
      .set(
        const api.TokenPair(
          userId: 'user-1',
          accessToken: 'a',
          refreshToken: 'r',
          accessExpiresAt: 0,
        ),
      );
  final router = container.read(routerProvider);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(
          Brightness.light,
          AppTokens.light,
        ).copyWith(platform: TargetPlatform.android),
        builder: appChromeBuilder,
        routerConfig: router,
      ),
    ),
  );
  router.go(Routes.channel(_channel));
  await _settle(tester);
  await tester.tapAt(tester.getCenter(_hint));
  await tester.pump();
  await _inset(tester, 300);
  expect(tester.testTextInput.isVisible, isTrue);
  return () async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    // The photo's own download, refused here, is tried again a few times.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
    await db.close();
  };
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

Future<void> _inset(WidgetTester tester, double height) async {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  await tester.pump();
}

/// What the system's back button does: the keyboard goes and the field keeps its focus.
Future<void> _hideKeyboard(WidgetTester tester) async {
  tester.testTextInput.hide();
  await _inset(tester, 0);
}

void _openPhoto(BuildContext context) => showFullscreenImage(
  context,
  images: const [
    api.Attachment(
      id: 'p',
      filename: 'p.png',
      contentType: 'image/png',
      size: 1,
    ),
  ],
  index: 0,
  bytes: solidPng(4, 4),
);

void _openPage(BuildContext context, {required bool root}) =>
    Navigator.of(context, rootNavigator: root).push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('page'))),
    );

void main() {
  final opens = <(String, bool, void Function(BuildContext))>[
    ('a photo', true, _openPhoto),
    ('a page over the shell', true, (c) => _openPage(c, root: true)),
    ('a page inside the shell', false, (c) => _openPage(c, root: false)),
  ];
  for (final (what, root, open) in opens) {
    for (final hidden in [true, false]) {
      final keyboard = hidden ? 'hidden' : 'open';
      testWidgets('$what closes on a keyboard as $keyboard as it was', (
        tester,
      ) async {
        final teardown = await _typingInAChannel(tester);
        if (hidden) await _hideKeyboard(tester);

        final from = tester.element(_hint);
        final navigator = Navigator.of(from, rootNavigator: root);
        open(from);
        await _settle(tester);
        expect(tester.testTextInput.isVisible, isFalse);
        navigator.pop();
        await _settle(tester);

        expect(tester.testTextInput.isVisible, !hidden);
        await teardown();
      });
    }
  }
}
