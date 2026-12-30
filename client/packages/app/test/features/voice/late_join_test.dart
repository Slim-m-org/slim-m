// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A join whose checks take a while: it is not made once the person took it back, left the page, covered it or put the phone away.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_channel_tap.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

/// Refuses the notice as a busy server does, naming a second to wait, until told otherwise.
class _Server {
  bool refusing = true;
  int asked = 0;

  http.Client client() {
    final base = voiceApi();
    return MockClient((request) async {
      if (request.url.path == '/voice/transcription-notice') {
        asked++;
        if (refusing) {
          return http.Response(
            '{"error":"rate limited","retry_after_seconds":1}',
            429,
            headers: {'retry-after': '1'},
          );
        }
        return http.Response(
          jsonEncode({'mode': 'on_request', 'acknowledged': true}),
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return base.send(request).then(http.Response.fromStream);
    });
  }
}

void main() {
  final harness = VoiceHarness();
  tearDown(harness.dispose);
  late _Server server;
  late FakeSession session;
  setUp(() {
    server = _Server();
    session = FakeSession();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> answer(WidgetTester tester) async {
    server.refusing = false;
    await tester.pump(const Duration(seconds: 3));
    await settle(tester);
  }

  /// Reads the call before the page and its timers go, so that a failure leaves none behind.
  Future<String?> callAtTheEnd(
    WidgetTester tester,
    VoiceController controller,
  ) async {
    final channel = controller.state.channelId;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    harness.container.dispose();
    return channel;
  }

  void sized(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  void putAway(WidgetTester tester) {
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  void takeOut(WidgetTester tester) {
    for (final state in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
  }

  Future<void> show(
    WidgetTester tester, {
    bool openDetails = false,
    GlobalKey<NavigatorState>? nav,
  }) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          navigatorKey: nav,
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: VoiceScreen(channelId: 'channel-1', openDetails: openDetails),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// The page asked to switch from the call in channel-2, and its checks are waited for.
  Future<VoiceController> switching(WidgetTester tester) async {
    sized(tester, const Size(1000, 900));
    final controller = harness.controllerWith(session, server.client());
    await controller.join('channel-2');
    session.emitState(VoiceSessionState.connected);
    await show(tester, openDetails: true);
    await tester.tap(find.text('Join muted'));
    await settle(tester);
    expect(find.byKey(const ValueKey('busy')), findsNothing);
    await tester.tap(find.text('Switch to this call'));
    await settle(tester);
    expect(server.asked, 1);
    return controller;
  }

  testWidgets('Cancel on the switch prompt keeps the call the person is in', (
    tester,
  ) async {
    final controller = await switching(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(find.text('Switch to this call'), findsNothing);

    await answer(tester);
    expect(await callAtTheEnd(tester, controller), 'channel-2');
  });

  testWidgets('the switch prompt shows that it is waiting, then switches', (
    tester,
  ) async {
    final controller = await switching(tester);
    expect(find.byKey(const ValueKey('busy')), findsOneWidget);

    await answer(tester);
    expect(await callAtTheEnd(tester, controller), 'channel-1');
  });

  testWidgets('a page pushed over the call page keeps the call shut', (
    tester,
  ) async {
    sized(tester, const Size(390, 800));
    final nav = GlobalKey<NavigatorState>();
    final controller = harness.controllerWith(session, server.client());
    await show(tester, nav: nav);
    expect(find.text('Connecting'), findsOneWidget);
    nav.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Text('settings')),
    );
    await settle(tester);
    await answer(tester);
    expect(controller.state.channelId, isNull);

    nav.currentState!.pop();
    await settle(tester);
    expect(find.text(JoinHold.leftPage.message), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await settle(tester);
    expect(await callAtTheEnd(tester, controller), 'channel-1');
  });

  testWidgets('a phone put away meanwhile is not in the call', (tester) async {
    sized(tester, const Size(390, 800));
    final controller = harness.controllerWith(
      session,
      server.client(),
      extraOverrides: [mobileLifecycleHostProvider.overrideWithValue(true)],
    );
    await show(tester);
    putAway(tester);
    await answer(tester);
    final channel = controller.state.channelId;
    takeOut(tester);
    await callAtTheEnd(tester, controller);
    expect(channel, isNull);
  });

  testWidgets('a page still looked at joins however long it took', (
    tester,
  ) async {
    sized(tester, const Size(390, 800));
    final controller = harness.controllerWith(session, server.client());
    await show(tester);
    await answer(tester);
    expect(await callAtTheEnd(tester, controller), 'channel-1');
  });

  group('a second tap in the list', () {
    late GoRouter router;
    late BuildContext page;

    Future<VoiceController> tapped(WidgetTester tester) async {
      sized(tester, const Size(1000, 900));
      final controller = harness.controllerWith(
        session,
        server.client(),
        extraOverrides: [mobileLifecycleHostProvider.overrideWithValue(true)],
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      router = GoRouter(
        initialLocation: Routes.channel('channel-1', openDetails: true),
        routes: [
          GoRoute(path: '/other', builder: (_, _) => const Text('elsewhere')),
          GoRoute(
            path: '/channels/:id',
            builder: (context, _) {
              page = context;
              // Came to look, so that only the tap asks for the call.
              return const Scaffold(
                body: VoiceScreen(channelId: 'channel-1', openDetails: true),
              );
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: harness.container,
          child: MaterialApp.router(
            theme: buildTheme(Brightness.light, AppTokens.light),
            routerConfig: router,
          ),
        ),
      );
      await settle(tester);
      router.go(Routes.channel('channel-1'));
      await settle(tester);
      expect(server.asked, 0);
      openVoiceChannel(
        page,
        harness.container,
        'channel-1',
        alreadySelected: true,
      );
      await settle(tester);
      expect(server.asked, 1);
      return controller;
    }

    testWidgets('joins once the checks are done', (tester) async {
      final controller = await tapped(tester);
      await answer(tester);
      expect(await callAtTheEnd(tester, controller), 'channel-1');
    });

    testWidgets('then another page joins nothing', (tester) async {
      final controller = await tapped(tester);
      router.go('/other');
      await settle(tester);
      expect(find.text('elsewhere'), findsOneWidget);
      await answer(tester);
      expect(await callAtTheEnd(tester, controller), isNull);
    });

    testWidgets('then the phone put away joins nothing', (tester) async {
      final controller = await tapped(tester);
      putAway(tester);
      await answer(tester);
      final channel = controller.state.channelId;
      takeOut(tester);
      await callAtTheEnd(tester, controller);
      expect(channel, isNull);
    });
  });
}
