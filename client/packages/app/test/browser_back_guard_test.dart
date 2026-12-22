// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Browser back on the web closes a sheet or drawer before it changes the page under it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/browser_back_guard.dart';
import 'package:slimm_app/src/features/home/widgets/close_drawer_on_back.dart';
import 'package:slimm_app/src/features/voice/providers/ring_cover.dart';
import 'package:slimm_app/src/providers/overlay_cover.dart';
import 'package:slimm_app/src/routing/router.dart';

class _Setup {
  _Setup(this.router, this.container, this.pushed);

  final GoRouter router;
  final ProviderContainer container;
  final List<MethodCall> pushed;
}

Future<_Setup> _pump(
  WidgetTester tester, {
  Future<bool> Function()? stepForward,
}) async {
  late final ProviderContainer container;
  final router = GoRouter(
    initialLocation: '/channels/c1',
    observers: [
      OverlayCoverObserver(
        (stack) => container.read(overlayCoverProvider.notifier).state = stack,
      ),
    ],
    routes: [
      GoRoute(
        path: '/channels',
        builder: (_, _) => const Text('list'),
        routes: [
          GoRoute(
            path: ':id',
            builder: (_, _) => Scaffold(
              drawer: const Drawer(child: Text('drawer body')),
              body: CloseDrawerOnBack(
                child: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => Scaffold.of(context).openDrawer(),
                    child: const Text('channel'),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ],
  );
  container = ProviderContainer(
    overrides: [routerProvider.overrideWithValue(router)],
  );
  addTearDown(container.dispose);
  addTearDown(router.dispose);
  final pushed = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.navigation,
    (call) async {
      pushed.add(call);
      return null;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.navigation,
      null,
    ),
  );
  final guard = BrowserBackGuard(
    () => container,
    isWeb: true,
    stepForward: stepForward ?? () async => false,
  );
  WidgetsBinding.instance.addObserver(guard);
  addTearDown(() => WidgetsBinding.instance.removeObserver(guard));
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pump();
  return _Setup(router, container, pushed);
}

String _at(_Setup s) => s.router.routeInformationProvider.value.uri.toString();

Future<void> _browserBack(WidgetTester tester) async {
  await tester.binding.handlePushRoute('/channels');
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('browser back closes a sheet and keeps the page and address', (
    tester,
  ) async {
    final s = await _pump(tester);
    unawaited(
      showModalBottomSheet<void>(
        context: tester.element(find.text('channel')),
        builder: (_) => const Text('sheet body'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('sheet body'), findsOneWidget);

    await _browserBack(tester);

    expect(find.text('sheet body'), findsNothing);
    expect(find.text('channel'), findsOneWidget);
    expect(_at(s), '/channels/c1');
    expect(s.pushed.map((c) => c.method), contains('routeInformationUpdated'));

    await _browserBack(tester);
    expect(find.text('list'), findsOneWidget);
  });

  testWidgets('browser back closes an open drawer first', (tester) async {
    final s = await _pump(tester);
    await tester.tap(find.text('channel'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('drawer body'), findsOneWidget);

    await _browserBack(tester);

    expect(find.text('drawer body'), findsNothing);
    expect(_at(s), '/channels/c1');

    await _browserBack(tester);
    expect(find.text('list'), findsOneWidget);
  });

  testWidgets('a sheet that refuses to close keeps the address too', (
    tester,
  ) async {
    final s = await _pump(tester);
    unawaited(
      showModalBottomSheet<void>(
        context: tester.element(find.text('channel')),
        builder: (_) =>
            const PopScope(canPop: false, child: Text('unsaved sheet')),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    await _browserBack(tester);

    expect(find.text('unsaved sheet'), findsOneWidget);
    expect(_at(s), '/channels/c1');
  });

  testWidgets('browser back closes a full-screen view that has no page', (
    tester,
  ) async {
    final s = await _pump(tester);
    unawaited(
      Navigator.of(
        tester.element(find.text('channel')),
        rootNavigator: true,
      ).push<void>(
        MaterialPageRoute(builder: (_) => const Text('full screen view')),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('full screen view'), findsOneWidget);

    await _browserBack(tester);
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('full screen view'), findsNothing);
    expect(_at(s), '/channels/c1');
  });

  testWidgets('browser back under a full-screen ring changes nothing', (
    tester,
  ) async {
    final s = await _pump(tester);
    s.container.read(ringCoverProvider).covering = true;

    await _browserBack(tester);

    expect(_at(s), '/channels/c1');
    expect(s.pushed.map((c) => c.method), contains('routeInformationUpdated'));

    s.container.read(ringCoverProvider).covering = false;
    await _browserBack(tester);
    expect(find.text('list'), findsOneWidget);
  });

  testWidgets('a swallowed back steps history forward and pushes no entry', (
    tester,
  ) async {
    var forwards = 0;
    final s = await _pump(
      tester,
      stepForward: () async {
        forwards++;
        return true;
      },
    );
    s.container.read(ringCoverProvider).covering = true;
    s.pushed.clear();

    await _browserBack(tester);

    expect(forwards, 1);
    expect(
      s.pushed.map((c) => c.method),
      isNot(contains('routeInformationUpdated')),
    );
    expect(_at(s), '/channels/c1');
  });

  testWidgets('the popstate from our own forward step closes nothing', (
    tester,
  ) async {
    final s = await _pump(tester, stepForward: () async => true);
    unawaited(
      showModalBottomSheet<void>(
        context: tester.element(find.text('channel')),
        builder: (_) => const Text('sheet body'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    await _browserBack(tester);
    expect(find.text('sheet body'), findsNothing);
    unawaited(
      showModalBottomSheet<void>(
        context: tester.element(find.text('channel')),
        builder: (_) => const Text('second sheet'),
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));

    await tester.binding.handlePushRoute('/channels/c1');
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('second sheet'), findsOneWidget);
    expect(_at(s), '/channels/c1');
  });
}
