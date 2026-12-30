// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The empty states of the list sheets sit in the middle, as a desktop dialog and as a phone sheet.
library;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker_sheets.dart';
import 'package:slimm_app/src/features/messages/widgets/inbox_sheet.dart';
import 'package:slimm_app/src/features/messages/widgets/pinned_messages_sheet.dart';
import 'package:slimm_app/src/features/messages/widgets/saved_messages_sheet.dart';
import 'package:slimm_app/src/features/messages/widgets/threads_sheet.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_empty.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';
import '../../ui_snapshot_fonts.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Future<void> _size(WidgetTester tester, double width) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  addTearDown(tester.view.reset);
}

Future<ProviderContainer> _openSheet(
  WidgetTester tester,
  void Function(BuildContext context) open,
) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      storeProvider.overrideWith((ref) async => MessageStore(db)),
      syncControllerProvider.overrideWith((ref) => LiveSyncController(ref)),
      mockApiOverride(
        (request) async => http.Response(
          '[]',
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => open(context),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await pumpFrames(tester, frames: 30);
  return container;
}

void main() {
  setUpAll(loadRealFonts);

  final sheets = <String, (String, void Function(BuildContext))>{
    'saved messages': ('Nothing saved yet', showSavedMessagesSheet),
    'threads': ('No threads yet', (c) => showThreadsSheet(c, 'c1')),
    'pins': ('Nothing pinned yet.', (c) => showPinnedMessagesSheet(c, 'c1')),
    'inbox': ('You are all caught up.', showInboxSheet),
    'space emoji': (
      'This Space has no custom emoji yet. Native emoji are on your keyboard.',
      (c) => showSpaceEmojiSheet(c, onSelect: (_) {}),
    ),
  };

  for (final width in [1280.0, 390.0]) {
    for (final entry in sheets.entries) {
      final (said, open) = entry.value;
      testWidgets('${entry.key} is centred at $width', (tester) async {
        await _size(tester, width);
        final container = await _openSheet(tester, open);

        expect(tester.getCenter(find.text(said)).dx, closeTo(width / 2, 1));
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.pump(const Duration(seconds: 5));
      });
    }

    testWidgets('the empty state takes its column\'s width at $width', (
      tester,
    ) async {
      await _size(tester, width);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SettingsEmptyState(icon: AppIcons.bookmark, title: 'None'),
              ],
            ),
          ),
        ),
      );

      expect(tester.getCenter(find.text('None')).dx, closeTo(width / 2, 1));
      expect(tester.getTopLeft(find.text('None')).dy, lessThan(200));
    });
  }
}
