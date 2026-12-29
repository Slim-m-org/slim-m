// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A fake native web app view and a server that answers the two web app routes.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/modules/providers/web_app_host.dart';
import 'package:slimm_app/src/features/modules/screens/web_app_screen.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/overlay_cover.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/routing/router.dart' show routerProvider;
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../../support/fake_api.dart';

class FakeWebAppHost implements WebAppHost {
  FakeWebAppHost({this.canProbe = true, this.accepts = true});

  final bool canProbe;
  final bool accepts;
  final calls = <String>[];
  final rects = <Rect>[];
  final ratios = <double>[];
  final _events = StreamController<WebAppEvent>.broadcast();
  final _messages = StreamController<String>.broadcast();
  final posted = <String>[];

  void emit(WebAppEvent event) => _events.add(event);

  void say(String message) => _messages.add(message);

  @override
  Stream<WebAppEvent> get events => _events.stream;

  @override
  Stream<String> get messages => _messages.stream;

  @override
  Future<void> post(Object owner, String message) async => posted.add(message);

  @override
  Future<bool> probe() async => canProbe;

  @override
  Future<bool> open(Object owner, String url) async {
    calls.add('open $url');
    return accepts;
  }

  @override
  Future<void> bounds(Object owner, Rect rect, double pixelRatio) async {
    ratios.add(pixelRatio);
    rects.add(rect);
    calls.add('bounds');
  }

  @override
  Future<void> visible(Object owner, bool on) async => calls.add('visible $on');

  @override
  Future<void> focus(Object owner) async => calls.add('focus');

  @override
  Future<void> release(Object owner) async => calls.add('release');

  @override
  Future<void> close(Object owner) async => calls.add('close');
}

class WebAppServer {
  WebAppServer({
    this.sessionStatus = 200,
    this.playing = 3,
    this.players = const [],
  });

  /// What the list of apps answers with; anything but 200 loses the channel.
  int listStatus = 200;

  final int sessionStatus;
  int playing;

  /// The ids the list names as connected, the caller's own among them or not.
  final List<String> players;
  int sessions = 0;
  int lists = 0;

  Future<http.Response> handle(http.Request request) async {
    if (request.url.path.endsWith('/sessions')) {
      sessions++;
      if (sessionStatus != 200) {
        return jsonHttpResponse({
          'error': 'insufficient permissions',
        }, sessionStatus);
      }
      return jsonHttpResponse({
        'page_path': '/web-apps/arena/abc',
        'socket_path': '/web-apps/socket',
        'ticket': 'tk$sessions',
        'expires_at_ms': 1,
      });
    }
    if (request.url.path.endsWith('/web-apps')) {
      lists++;
      if (listStatus != 200) {
        return jsonHttpResponse({'error': 'no'}, listStatus);
      }
      return jsonHttpResponse({
        'apps': [
          {
            'module_id': 'arena',
            'title': 'Low Poly Arena',
            'max_players': 12,
            'playing': playing,
            'players': players,
          },
          {
            'module_id': 'chess',
            'title': 'Pocket Chess',
            'max_players': 2,
            'playing': 0,
          },
        ],
      });
    }
    return jsonHttpResponse({});
  }
}

class WebAppRig {
  WebAppRig({
    FakeWebAppHost? host,
    this.useHost = true,
    WebAppServer? server,
    List<Override> extra = const [],
  }) : host = host ?? FakeWebAppHost(),
       server = server ?? WebAppServer() {
    container = _container(extra);
  }

  final FakeWebAppHost host;
  final bool useHost;

  final session = api.SessionStore(
    tokens: const api.TokenPair(
      userId: 'self',
      accessToken: 'a',
      refreshToken: 'r',
      accessExpiresAt: 0,
    ),
  );
  final events = StreamController<api.ServerEvent>.broadcast();
  final WebAppServer server;
  final launched = <Uri>[];
  late final ProviderContainer container;
  late final GoRouter router;

  ProviderContainer _container(List<Override> extra) => ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(session),
      liveEventsProvider.overrideWithValue(events.stream),
      serverUrlProvider.overrideWithValue(Uri.parse('http://localhost:8080')),
      mockApiOverride(server.handle),
      webAppHostProvider.overrideWithValue(useHost ? host : null),
      routerProvider.overrideWith((ref) => router),
      externalUrlLauncherProvider.overrideWithValue((
        url, {
        mode = LaunchMode.platformDefault,
      }) async {
        launched.add(url);
        return true;
      }),
      ...extra,
    ],
  );

  static final _live = <WebAppRig>[];

  Future<void> pump(
    WidgetTester tester, {
    Widget? home,
    double ratio = 1,
  }) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = ratio;
    addTearDown(tester.view.reset);
    _live.add(this);
    addTearDown(events.close);
    router = GoRouter(
      observers: [
        OverlayCoverObserver(
          (stack) =>
              container.read(overlayCoverProvider.notifier).state = stack,
        ),
      ],
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) =>
              Scaffold(body: home ?? const Text('home')),
        ),
        GoRoute(
          path: Routes.webAppPattern,
          pageBuilder: (context, state) => NoTransitionPage<void>(
            child: WebAppScreen(
              channelId: state.pathParameters['channelId']!,
              moduleId: state.pathParameters['moduleId']!,
            ),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: router,
          builder: appChromeBuilder,
        ),
      ),
    );
  }

  /// Opens the page the way the Play button does and lets its requests land.
  Future<void> openPage(WidgetTester tester, [String module = 'arena']) async {
    unawaited(router.push(Routes.webApp('c1', module)));
    await settle(tester);
  }
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// A widget test that ends by unmounting everything, so the counts' timers stop before the binding checks for them.
void webAppTest(
  String name,
  Future<void> Function(WidgetTester tester) body,
) => testWidgets(name, (tester) async {
  await body(tester);
  await tester.pumpWidget(const SizedBox());
  // Off the widget tree an auto-dispose provider waits for a frame that never comes, so the containers end here.
  for (final rig in WebAppRig._live) {
    rig.container.dispose();
  }
  WebAppRig._live.clear();
});
