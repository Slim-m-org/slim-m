// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Message and Call on a member do not take the person over when the server answers after they moved on.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/widgets/member_actions.dart';
import 'package:slimm_app/src/features/voice/providers/dm_call.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';

const _bob = api.UserProfile(
  id: 'bob',
  username: 'bob',
  displayName: 'Bob',
  createdAt: 0,
);

typedef _Rig = ({
  ProviderContainer container,
  GoRouter router,
  BuildContext Function() host,
  Completer<void> answer,
  StateController<bool> putAway,
});

final _putAway = StateProvider<bool>((ref) => false);

Future<_Rig> _pump(WidgetTester tester) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final answer = Completer<void>();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'me',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 0,
          ),
        ),
      ),
      storeProvider.overrideWith((ref) async => MessageStore(db)),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      phonePutAwayProvider.overrideWith((ref) => ref.watch(_putAway)),
      mockApiOverride((request) async {
        await answer.future;
        if (request.url.path.endsWith('/ring')) {
          return http.Response(
            jsonEncode({'ring_id': 'ring-1', 'timeout_ms': 45000}),
            200,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'channel_id': 'dm1',
            'user': {
              'id': 'bob',
              'username': 'bob',
              'display_name': 'Bob',
              'created_at': 0,
            },
            'unread': 0,
            'created_at': 0,
          }),
          200,
          headers: const {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  late BuildContext host;
  final router = GoRouter(
    routes: [
      ShellRoute(
        builder: (context, _, child) {
          host = context;
          return child;
        },
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SizedBox()),
          GoRoute(path: '/elsewhere', builder: (_, _) => const SizedBox()),
          GoRoute(path: '/channels/:id', builder: (_, _) => const SizedBox()),
        ],
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pump();
  return (
    container: container,
    router: router,
    host: () => host,
    answer: answer,
    putAway: container.read(_putAway.notifier),
  );
}

void main() {
  testWidgets('a late answer leaves the person where they are', (tester) async {
    final rig = await _pump(tester);

    final pending = messageMember(rig.host(), rig.container, _bob);
    rig.router.go('/elsewhere');
    await tester.pump();
    rig.answer.complete();
    await tester.runAsync(() => pending);
    await tester.pump();

    expect(
      rig.router.routerDelegate.currentConfiguration.uri.path,
      '/elsewhere',
    );
    expect(rig.host().mounted, isTrue);
  });

  testWidgets('a late answer rings nobody once the person moved on', (
    tester,
  ) async {
    final rig = await _pump(tester);

    final pending = callMember(rig.host(), rig.container, _bob);
    rig.router.go('/elsewhere');
    await tester.pump();
    rig.answer.complete();
    await tester.runAsync(() => pending);
    await tester.pump();

    expect(
      rig.router.routerDelegate.currentConfiguration.uri.path,
      '/elsewhere',
    );
    expect(rig.container.read(dmCallOpenProvider), isNull);
  });

  testWidgets('a late answer rings nobody from a phone put away meanwhile', (
    tester,
  ) async {
    final rig = await _pump(tester);

    final pending = callMember(rig.host(), rig.container, _bob);
    rig.putAway.state = true;
    rig.answer.complete();
    await tester.runAsync(() => pending);
    await tester.pump();

    expect(
      rig.router.routerDelegate.currentConfiguration.uri.path,
      '/channels/dm1',
    );
    expect(rig.container.read(dmCallOpenProvider), isNull);
  });

  testWidgets('somebody who opens that chat meanwhile still calls', (
    tester,
  ) async {
    final rig = await _pump(tester);

    final pending = callMember(rig.host(), rig.container, _bob);
    rig.router.go('/channels/dm1');
    await tester.pump();
    rig.answer.complete();
    await tester.runAsync(() => pending);
    await tester.pump();

    expect(rig.container.read(dmCallOpenProvider), 'dm1');
  });

  testWidgets('a page pushed over the chat is not taken over either', (
    tester,
  ) async {
    final rig = await _pump(tester);

    final pending = messageMember(rig.host(), rig.container, _bob);
    unawaited(rig.router.push('/elsewhere'));
    await tester.pump();
    rig.answer.complete();
    await tester.runAsync(() => pending);
    await tester.pump();

    expect(
      rig.router.routerDelegate.currentConfiguration.last.matchedLocation,
      '/elsewhere',
    );
  });
}
