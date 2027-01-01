// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call page joins on arrival, which is a press. The same page coming up again, or loaded
/// by itself, is not one: after a hang-up or a takeover it must show its Rejoin and no more.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/routing/call_press.dart';
import 'package:slimm_app/src/routing/router.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_sync.dart';
import 'voice_controller_harness.dart';
import 'voice_hang_up_server.dart';

typedef _App = ({
  ProviderContainer container,
  CallSession session,
  GoRouter router,
  Widget page,
});

/// Enough frames for the arrival, its checks and the page change; the call screen never stops moving.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<_App> _open(WidgetTester tester, {required String at}) async {
  SharedPreferences.setMockInitialValues({});
  final session = CallSession();
  final server = CallServer();
  final router = GoRouter(
    initialLocation: at,
    routes: [
      GoRoute(path: '/channels', builder: (_, _) => const Text('home')),
      GoRoute(
        path: '/channels/:id',
        builder: (_, state) => Scaffold(
          body: VoiceScreen(
            key: ValueKey(state.pathParameters['id']),
            channelId: state.pathParameters['id']!,
            openChat: Routes.opensChat(state.uri),
          ),
        ),
      ),
    ],
  );
  final container = ProviderContainer(
    overrides: [
      routerProvider.overrideWithValue(router),
      voiceRosterProvider.overrideWith(
        (ref, channelId) => const Stream<List<VoiceRosterParticipant>>.empty(),
      ),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: tokens)),
      apiProvider.overrideWith(
        (ref) => SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: server.client,
        ),
      ),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      channelJoinMutedProvider.overrideWithValue((_) async => false),
      // Long past the short guard that follows a hang-up.
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(
          ref,
          session: session,
          now: () => DateTime.now().subtract(const Duration(minutes: 1)),
        ),
      ),
    ],
  );
  final page = UncontrolledProviderScope(
    container: container,
    child: MaterialApp.router(
      theme: buildTheme(Brightness.light, AppTokens.light),
      routerConfig: router,
    ),
  );
  await tester.pumpWidget(page);
  await settle(tester);
  return (container: container, session: session, router: router, page: page);
}

/// Ends the call's timers before the test does.
Future<void> _close(WidgetTester tester, _App app) async {
  await tester.pumpWidget(const SizedBox.shrink());
  app.container.dispose();
  app.router.dispose();
  await tester.pump(const Duration(seconds: 5));
}

/// The page on screen thrown away and built again, as a layout change or an opened board does.
Future<void> _remount(WidgetTester tester, _App app) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(app.page);
  await settle(tester);
}

const _call = '/channels/channel-1';

Future<void> _press(WidgetTester tester, _App app) async {
  app.router.go(_call, extra: CallPress());
  await settle(tester);
}

/// The browser's Back or Forward, or an edited address: the platform names a page by itself.
Future<void> _fromBrowser(WidgetTester tester, _App app) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/navigation',
    const JSONMethodCodec().encodeMethodCall(
      const MethodCall('pushRouteInformation', {'location': _call}),
    ),
    (_) {},
  );
  await settle(tester);
}

Future<void> _go(WidgetTester tester, _App app, String location) async {
  app.router.go(location);
  await settle(tester);
}

/// Every way onto the call page that nobody pressed for, each from somewhere else.
final _unpressed = <String, Future<void> Function(WidgetTester, _App)>{
  'browser history or an edited address': (tester, app) async {
    await _go(tester, app, '/channels');
    await _fromBrowser(tester, app);
  },
  'an in-app back or a redirect': (tester, app) async {
    await _go(tester, app, '/channels');
    await _go(tester, app, _call);
  },
  'back off a page pushed over it': (tester, app) async {
    unawaited(app.router.push('/channels/other'));
    await settle(tester);
    app.router.pop();
    await settle(tester);
  },
  'the page built again': _remount,
};

void main() {
  testWidgets('a press joins', (tester) async {
    final app = await _open(tester, at: '/channels');
    await _press(tester, app);

    expect(app.session.joins, 1);
    await _close(tester, app);
  });

  testWidgets('an app loaded or reloaded onto a call page joins nothing', (
    tester,
  ) async {
    final app = await _open(tester, at: _call);

    expect(app.session.joins, 0);
    await _close(tester, app);
  });

  for (final MapEntry(key: how, value: arrive) in _unpressed.entries) {
    testWidgets('$how joins nothing before any call', (tester) async {
      final app = await _open(tester, at: '/channels');
      await _go(tester, app, _call);
      await arrive(tester, app);

      expect(app.session.joins, 0);
      await _close(tester, app);
    });

    testWidgets('$how joins nothing after a hang-up', (tester) async {
      final app = await _open(tester, at: '/channels');
      await _press(tester, app);
      await app.container.read(voiceControllerProvider.notifier).leave();
      await settle(tester);
      await arrive(tester, app);

      expect(app.session.joins, 1);
      await _close(tester, app);
    });

    testWidgets('$how shows the call still on, without joining again', (
      tester,
    ) async {
      final app = await _open(tester, at: '/channels');
      await _press(tester, app);
      await arrive(tester, app);

      expect(app.session.joins, 1);
      expect(
        app.container.read(voiceControllerProvider).channelId,
        'channel-1',
      );
      await _close(tester, app);
    });
  }

  testWidgets('pressing again after a hang-up joins again', (tester) async {
    final app = await _open(tester, at: '/channels');
    await _press(tester, app);
    await app.container.read(voiceControllerProvider.notifier).leave();
    await _go(tester, app, '/channels');
    await _press(tester, app);

    expect(app.session.joins, 2);
    await _close(tester, app);
  });
}
