// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Moving onto a voice channel by keyboard - cycling or the quick switcher -
/// previews it with Join one press away; only a deliberate Join starts a call.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/palette/widgets/command_palette.dart'
    show paletteSearchDebounce;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/screens/home_shell.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_sync.dart';
import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

const _channels = [
  api.Channel(id: 'text-1', name: 'general', kind: 'text', createdAt: 0),
  api.Channel(id: 'voice-1', name: 'lounge', kind: 'voice', createdAt: 1),
  api.Channel(id: 'text-2', name: 'random', kind: 'text', createdAt: 2),
];

http.Client _client() => MockClient((request) async {
  final notice = noticeNotOwed(request);
  if (notice != null) return notice;
  final Object body = request.url.path == '/me'
      ? {
          'id': 'bob',
          'username': 'bob',
          'display_name': 'Bob',
          'created_at': 0,
          'permissions': 0,
        }
      : const <Object>[];
  return http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
});

GoRouter _router() => GoRouter(
  initialLocation: '/channels/text-1',
  routes: [
    ShellRoute(
      builder: (context, state, child) => HomeShell(child: child),
      routes: [
        GoRoute(
          path: '/channels',
          builder: (context, state) => const SizedBox(),
          routes: [
            GoRoute(
              path: ':channelId',
              builder: (context, state) => ConversationPane(
                channelId: state.pathParameters['channelId']!,
                openDetails: Routes.opensDetails(state.uri),
              ),
            ),
          ],
        ),
      ],
    ),
  ],
);

typedef _Open = ({
  FakeVoiceController voice,
  GoRouter router,
  Future<void> Function() close,
});

Future<_Open> _open(
  WidgetTester tester, {
  List<api.Channel> channels = _channels,
}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  late FakeVoiceController voice;
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: tokens)),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      apiProvider.overrideWith((ref) {
        final client = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: _client(),
        );
        ref.onDispose(client.close);
        return client;
      }),
      databaseProvider.overrideWith((ref) => db),
      voiceControllerProvider.overrideWith(
        (ref) => voice = FakeVoiceController(ref, recording: true),
      ),
    ],
  );
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    await tester.pump(const Duration(milliseconds: 1));
    await db.close();
  }

  await MessageStore(db).upsertChannels(channels);
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final router = _router();
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
  return (voice: voice, router: router, close: close);
}

String _location(GoRouter router) =>
    router.routerDelegate.currentConfiguration.uri.path;

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

void main() {
  testWidgets('cycling onto a voice channel previews it and never joins', (
    tester,
  ) async {
    final open = await _open(tester);

    await _ctrl(tester, LogicalKeyboardKey.tab);
    await waitUntil(
      tester,
      () => _location(open.router) == '/channels/voice-1',
      reason: 'cycling never reached the voice channel',
    );
    await tester.pump(const Duration(milliseconds: 500));

    expect(open.voice.joins, isEmpty);
    await open.close();
  });

  testWidgets('Enter on a voice channel in the quick switcher never joins', (
    tester,
  ) async {
    final open = await _open(tester);

    await _ctrl(tester, LogicalKeyboardKey.keyK);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(
      find.byKey(const Key('command-palette-input')),
      'lounge',
    );
    await tester.pump(paletteSearchDebounce);
    await pumpFrames(tester);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await pumpFrames(tester, frames: 40);

    expect(_location(open.router), '/channels/voice-1');
    expect(open.voice.joins, isEmpty);
    await open.close();
  });

  testWidgets('cycling steps over a lobby, which would open a room', (
    tester,
  ) async {
    final open = await _open(
      tester,
      channels: const [
        api.Channel(id: 'text-1', name: 'general', kind: 'text', createdAt: 0),
        api.Channel(
          id: 'lobby-1',
          name: 'lobby',
          kind: 'voice',
          createdAt: 1,
          createsRooms: true,
        ),
        api.Channel(id: 'text-2', name: 'random', kind: 'text', createdAt: 2),
      ],
    );

    await _ctrl(tester, LogicalKeyboardKey.tab);
    await waitUntil(
      tester,
      () => _location(open.router) == '/channels/text-2',
      reason: 'cycling did not step over the lobby',
    );

    expect(open.voice.joins, isEmpty);
    await open.close();
  });

  testWidgets('a deliberate Join on the previewed channel still joins', (
    tester,
  ) async {
    final open = await _open(tester);
    await _ctrl(tester, LogicalKeyboardKey.tab);
    await waitUntil(
      tester,
      () => _location(open.router) == '/channels/voice-1',
    );

    await tester.tap(find.text('Join'));
    await waitUntil(
      tester,
      () => open.voice.joins.isNotEmpty,
      reason: 'pressing Join never joined',
    );

    expect(open.voice.joins, ['voice-1']);
    await open.close();
  });
}
