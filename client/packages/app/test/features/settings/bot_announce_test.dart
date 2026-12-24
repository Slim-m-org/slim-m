// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Announce the Space again" on a bot's row: who sees it, when it can be used, and what it
/// says when the server refuses.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/screens/admin/bots_screen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/toasts.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/bot_menu.dart';
import '../../support/fake_api.dart';

const _label = 'Announce the Space again';

http.Response _json(
  Object body,
  int status, [
  Map<String, String> more = const {},
]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json', ...more},
);

Future<({List<String> posted, ProviderContainer container})> _pump(
  WidgetTester tester, {
  bool online = true,
  bool revoked = false,
  bool served = true,
  int mine = Perm.manageServer,
  Size size = const Size(390, 1200),
  http.Response Function()? answer,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final posted = <String>[];
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      myPermissionsProvider.overrideWithValue(mine),
      serverInfoProvider.overrideWith(
        (ref) async => Version(
          name: 'slim-m',
          version: '1.0.0',
          protocol: 1,
          capabilities: [if (served) discordApi],
        ),
      ),
      sessionProvider.overrideWithValue(
        SessionStore(
          tokens: const TokenPair(
            userId: 'user-1',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      mockApiOverride(
        withSpaceSettings((request) {
          if (request.url.path == '/bots') {
            return _json([
              {
                'user_id': 'bot-helper',
                'username': 'helper',
                'display_name': 'helper',
                'created_at': 0,
                'token_name': revoked ? null : 'Helper',
                'permissions': 0,
                'online': online,
              },
            ], 200);
          }
          if (request.method == 'POST') {
            posted.add(request.url.path);
            return answer?.call() ?? http.Response('', 204);
          }
          return http.Response('{}', 200);
        }),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const BotsScreen(),
      ),
    ),
  );
  await pumpFrames(tester);
  return (posted: posted, container: container);
}

Future<void> _announce(WidgetTester tester) async {
  await openBotMenu(tester);
  await tester.tap(botMenuItem(_label));
  await pumpFrames(tester, frames: 30);
  await tester.tap(find.widgetWithText(AppButton, 'Announce'));
  await pumpFrames(tester, frames: 30);
}

void main() {
  for (final size in const [Size(390, 1200), Size(1280, 900)]) {
    testWidgets('at ${size.width} it asks, tells that bot and says so', (
      tester,
    ) async {
      final page = await _pump(tester, size: size);
      await openBotMenu(tester);
      await tester.tap(botMenuItem(_label));
      await pumpFrames(tester, frames: 30);
      expect(
        find.text('For bots that only set up when they are invited.'),
        findsOneWidget,
      );
      expect(page.posted, isEmpty);

      await tester.tap(find.widgetWithText(AppButton, 'Announce'));
      await pumpFrames(tester, frames: 30);
      expect(page.posted, ['/bots/bot-helper/announce']);
      expect(page.container.read(toastsProvider).map((t) => t.message), [
        'Space announced to helper.',
      ]);
      // The toast's own timer.
      await tester.pump(const Duration(seconds: 10));
    });
  }

  testWidgets('cancelling tells the bot nothing', (tester) async {
    final page = await _pump(tester);
    await openBotMenu(tester);
    await tester.tap(botMenuItem(_label));
    await pumpFrames(tester, frames: 30);
    await tester.tap(find.widgetWithText(AppButton, 'Cancel'));
    await pumpFrames(tester, frames: 30);
    expect(page.posted, isEmpty);
  });

  testWidgets('a bot that is not connected shows it unusable', (tester) async {
    await _pump(tester, online: false);
    await openBotMenu(tester);
    expect(tester.widget<AppMenuItem>(botMenuItem(_label)).onTap, isNull);
    expect(find.text('Only works while the bot is connected.'), findsOneWidget);
  });

  testWidgets('it is absent where it cannot work', (tester) async {
    await _pump(tester, served: false);
    await openBotMenu(tester);
    expect(botMenuItem('Re-issue token'), findsOneWidget);
    expect(botMenuItem(_label), findsNothing);
  });

  testWidgets('it is absent without Manage Server', (tester) async {
    await _pump(tester, mine: Perm.manageChannels);
    await openBotMenu(tester);
    expect(botMenuItem('Re-issue token'), findsOneWidget);
    expect(botMenuItem(_label), findsNothing);
  });

  testWidgets('it is absent for a revoked bot', (tester) async {
    await _pump(tester, revoked: true, online: false);
    await openBotMenu(tester);
    expect(botMenuItem('Re-issue token'), findsOneWidget);
    expect(botMenuItem(_label), findsNothing);
  });

  final refusals = {
    'not connected': (
      _json({'error': 'raw words', 'code': 'bot_not_connected'}, 409),
      'Could not announce the Space to helper: '
          'it is not connected as a Discord bot.',
    ),
    'too often': (
      _json({'error': 'raw words', 'retry_after_seconds': 900}, 429),
      'Could not announce the Space to helper: '
          'this was done too often. Try again in 15m.',
    ),
    'another reason': (
      _json({'error': 'something else'}, 409),
      'Could not announce the Space to helper. Something else.',
    ),
  };
  for (final MapEntry(key: name, value: (reply, sentence))
      in refusals.entries) {
    testWidgets('refused for $name, the row says why until it is closed', (
      tester,
    ) async {
      final page = await _pump(tester, answer: () => reply);
      await _announce(tester);
      expect(find.text(sentence), findsOneWidget);
      expect(page.container.read(toastsProvider), isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}
