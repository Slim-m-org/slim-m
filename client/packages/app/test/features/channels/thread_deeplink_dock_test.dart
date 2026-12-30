// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The deep-link/reload half of UX1: a cold-opened `/thread/:id` on a wide
/// viewport resolves its parent channel, sets `dockedThreadsProvider`, and lands
/// on that channel - so a reload, a notification tap or a pasted link reaches
/// the same docked pane an in-app "open thread" does, rather than the modal
/// that used to cover the transcript. `home_shell_test` covers the docked
/// presentation itself; this covers the route that gets a cold open there.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart' show GoRouter;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/features/messages/screens/thread_screen.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access-1',
  refreshToken: 'refresh-1',
  accessExpiresAt: 0,
);

const _server = 'https://chat.example';

({ProviderContainer container, SlimmDatabase db}) _setup() {
  final db = SlimmDatabase(NativeDatabase.memory());
  final probeClient = MockClient((request) async {
    if (request.method == 'GET' && request.url.path == '/version') {
      return http.Response(
        jsonEncode({
          'name': 'slim-m',
          'version': '0.10.0',
          'protocol': 1,
          'push_enabled': true,
        }),
        200,
        headers: const {'content-type': 'application/json'},
      );
    }
    return http.Response('{}', 200);
  });
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      databaseProvider.overrideWith((ref) => db),
      apiProvider.overrideWith((ref) {
        final api = SlimmApi(
          baseUrl: ref.watch(serverUrlProvider),
          session: ref.watch(sessionProvider),
          httpClient: MockClient(
            (_) async => throw StateError('no network in this test'),
          ),
        );
        ref.onDispose(api.close);
        return api;
      }),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: probeClient),
      ),
      threadParentProvider('c-thread').overrideWith(
        (ref) async => const ThreadParent(
          parentChannelId: 'c1',
          parentChannelName: 'general',
          parentMessageId: 'm1',
        ),
      ),
    ],
  );
  return (container: container, db: db);
}

Future<void> _teardown(
  WidgetTester tester,
  ProviderContainer container,
  SlimmDatabase db,
) async {
  await tester.pumpWidget(const SizedBox());
  container.dispose();
  await tester.pump(const Duration(milliseconds: 1));
  await db.close();
}

Future<void> _resize(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 900);
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The signed-in app at a width that fits the thread pane.
Future<GoRouter> _pumpWide(
  WidgetTester tester,
  ProviderContainer container,
) async {
  tester.view.physicalSize = const Size(1400, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  container.read(chosenServerProvider.notifier).restore(Uri.parse(_server));
  container.read(sessionProvider).set(_tokens);

  final router = container.read(routerProvider);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.light, AppTokens.light),
        routerConfig: router,
      ),
    ),
  );
  await tester.pump();
  return router;
}

void main() {
  testWidgets('a thread page docked by widening is a page again once the pane '
      'no longer fits', (tester) async {
    final (:container, :db) = _setup();
    final router = await _pumpWide(tester, container);
    await _resize(tester, 955);
    router.go(Routes.channel('c1'));
    await _resize(tester, 955);
    unawaited(router.push(Routes.thread('c-thread')));
    await _resize(tester, 955);
    expect(router.state.uri.path, Routes.thread('c-thread'));

    await _resize(tester, 1100);
    expect(container.read(dockedThreadsProvider), {'c1': 'c-thread'});

    await _resize(tester, 955);
    expect(router.state.uri.path, Routes.thread('c-thread'));
    expect(container.read(dockedThreadsProvider), isEmpty);

    await _resize(tester, 1100);
    expect(container.read(dockedThreadsProvider), {'c1': 'c-thread'});

    await _teardown(tester, container, db);
  });

  /// A page docked beside c1, with [act] run before the window narrows.
  Future<void> narrowAfter(
    WidgetTester tester,
    Future<void> Function(GoRouter router, ProviderContainer container) act, {
    required String path,
  }) async {
    final (:container, :db) = _setup();
    final router = await _pumpWide(tester, container);
    await _resize(tester, 955);
    router.go(Routes.channel('c1'));
    await _resize(tester, 955);
    unawaited(router.push(Routes.thread('c-thread')));
    await _resize(tester, 955);
    await _resize(tester, 1100);
    await act(router, container);
    await _resize(tester, 1100);
    await _resize(tester, 955);

    expect(
      router.routerDelegate.currentConfiguration.last.matchedLocation,
      path,
    );
    expect(
      container.read(threadsFromPageProvider),
      isEmpty,
      reason: 'the thread is no longer owed a page',
    );
    await _teardown(tester, container, db);
  }

  testWidgets('narrowing under settings leaves settings on top', (tester) {
    return narrowAfter(tester, (router, _) async {
      unawaited(router.push(Routes.personalSettings));
    }, path: Routes.personalSettings);
  });

  testWidgets('narrowing under a dialog opens nothing over it', (tester) {
    return narrowAfter(tester, (router, _) async {
      unawaited(
        showDialog<void>(
          context: router.routerDelegate.navigatorKey.currentContext!,
          builder: (_) => const SizedBox(),
        ),
      );
    }, path: Routes.channel('c1'));
  });

  for (final (name, link) in [
    ('tapping back into c1', Routes.channel('c1')),
    ('a message link into c1', '${Routes.channel('c1')}?message=m1'),
  ]) {
    testWidgets('$name on a narrow window shows the channel', (tester) async {
      final (:container, :db) = _setup();
      final router = await _pumpWide(tester, container);
      await _resize(tester, 955);
      router.go(Routes.channel('c1'));
      await _resize(tester, 955);
      unawaited(router.push(Routes.thread('c-thread')));
      await _resize(tester, 955);
      await _resize(tester, 1100);
      router.go(Routes.channel('c2'));
      await _resize(tester, 1100);
      await _resize(tester, 955);
      router.go(link);
      await _resize(tester, 955);

      expect(router.state.uri.path, Routes.channel('c1'));
      expect(container.read(threadsFromPageProvider), isEmpty);
      await _teardown(tester, container, db);
    });
  }

  testWidgets(
    'a cold /thread/:id on a wide viewport docks beside its parent, landing '
    'on the parent channel with the thread open',
    (tester) async {
      final (:container, :db) = _setup();
      final router = await _pumpWide(tester, container);

      router.go('/thread/c-thread');
      // Resolve the parent, run the post-frame redirect, then land.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      expect(
        router.state.matchedLocation,
        Routes.channel('c1'),
        reason: 'docked: the cold thread redirected onto its parent channel',
      );
      expect(container.read(dockedThreadsProvider), {
        'c1': 'c-thread',
      }, reason: 'with the thread itself open in the docked pane');

      await _teardown(tester, container, db);
    },
  );

  testWidgets(
    'the docked thread pane draws its left edge, not under the screen',
    (tester) async {
      final (:container, :db) = _setup();
      final router = await _pumpWide(tester, container);
      router.go('/thread/c-thread');
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      final edge = find
          .ancestor(
            of: find.byType(ThreadScreen),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Container &&
                  w.decoration is BoxDecoration &&
                  (w.decoration! as BoxDecoration).border != null,
            ),
          )
          .first;
      final border =
          (tester.widget<Container>(edge).decoration! as BoxDecoration).border!;
      expect((border as Border).left.color, AppTokens.light.borderStrong);
      expect(
        tester.getTopLeft(find.byType(ThreadScreen)).dx -
            tester.getTopLeft(edge).dx,
        border.dimensions.horizontal,
        reason: 'an opaque screen must sit inside the edge, not cover it',
      );

      await _teardown(tester, container, db);
    },
  );

  testWidgets('a cold thread landing on its parent replaces its own history '
      'entry, so browser back gets past it', (tester) async {
    final reports = <Map<Object?, Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.navigation,
      (call) async {
        if (call.method == 'routeInformationUpdated') {
          reports.add(call.arguments as Map<Object?, Object?>);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.navigation,
        null,
      ),
    );
    final (:container, :db) = _setup();
    final router = await _pumpWide(tester, container);

    router.go('/thread/c-thread');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final landing = reports.lastWhere((r) => r['uri'] == Routes.channel('c1'));
    expect(landing['replace'], isTrue);
    await _teardown(tester, container, db);
  });
}
