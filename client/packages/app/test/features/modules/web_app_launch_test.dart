// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Launching an app that carries a web page (decision 0149): the launcher's own
/// device opens it, once the message is posted or the one still up is joined.
/// An app without a page, and a refused launch, open nothing.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/widgets/app_launcher_sheet.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/router.dart' show routerProvider;
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';

const _tokens = api.TokenPair(
  userId: 'me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _arena = api.App(
  moduleId: 'arena',
  command: 'play',
  name: 'Arena',
  webApp: true,
);

const _board = api.App(moduleId: 'board', command: 'draw', name: 'Board');

class _Rig {
  _Rig(this.container, this.router, this.store);

  final ProviderContainer container;
  final GoRouter router;
  final MessageStore store;

  String get where => router.routeInformationProvider.value.uri.path;
}

/// The apps route answers [status]; a 200 carries [answerId] when given, else the id it was sent.
Future<_Rig> _rig(
  WidgetTester tester, {
  int status = 200,
  String? answerId,
}) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final store = MessageStore(db);
  await tester.runAsync(
    () => store.upsertChannels(const [
      api.Channel(id: 'c1', name: 'general', kind: 'text', createdAt: 0),
    ]),
  );
  final router = GoRouter(
    routes: [
      GoRoute(path: '/', builder: (_, _) => const SizedBox()),
      GoRoute(
        path: '/play/:channelId/:moduleId',
        builder: (_, _) => const SizedBox(),
      ),
    ],
  );
  addTearDown(router.dispose);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      storeProvider.overrideWith((ref) async => store),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      routerProvider.overrideWithValue(router),
      mockApiOverride((request) async {
        final sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          status == 200
              ? jsonEncode({
                  'id': answerId ?? sent['id'],
                  'channel_id': 'c1',
                  'author_id': 'me',
                  'author_display_name': 'Me',
                  'seq': 1,
                  'content': '',
                  'created_at': 1000,
                })
              : jsonEncode({'error': 'no'}),
          status,
          headers: {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  return _Rig(container, router, store);
}

Future<WidgetRef> _refOf(WidgetTester tester, ProviderContainer c) async {
  late WidgetRef captured;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: Consumer(
        builder: (context, ref, _) {
          captured = ref;
          return const SizedBox();
        },
      ),
    ),
  );
  return captured;
}

void main() {
  testWidgets('an app with a web page opens for the launcher', (tester) async {
    final rig = await _rig(tester);
    final ref = await _refOf(tester, rig.container);

    final ok = await tester.runAsync(
      () => launchApp(ref: ref, id: 'l1', channelId: 'c1', app: _arena),
    );

    expect(ok, isTrue);
    expect(rig.where, '/play/c1/arena');
  });

  testWidgets(
    'joining the message still up opens the app and posts no second',
    (tester) async {
      final rig = await _rig(tester, answerId: 'already-up');
      final ref = await _refOf(tester, rig.container);

      await tester.runAsync(
        () => launchApp(ref: ref, id: 'l2', channelId: 'c1', app: _arena),
      );

      expect(rig.where, '/play/c1/arena');
      final stored = await tester.runAsync(
        () => rig.store.channelSnapshot('c1'),
      );
      expect(stored!.map((m) => m.id), ['already-up']);
    },
  );

  testWidgets('an app without a web page stays in the channel', (tester) async {
    final rig = await _rig(tester);
    final ref = await _refOf(tester, rig.container);

    await tester.runAsync(
      () => launchApp(ref: ref, id: 'l3', channelId: 'c1', app: _board),
    );

    expect(rig.where, '/');
  });

  testWidgets('a refused launch opens nothing', (tester) async {
    final rig = await _rig(tester, status: 403);
    final ref = await _refOf(tester, rig.container);

    final ok = await tester.runAsync(
      () => launchApp(ref: ref, id: 'l4', channelId: 'c1', app: _arena),
    );

    expect(ok, isFalse);
    expect(rig.where, '/');
  });
}
