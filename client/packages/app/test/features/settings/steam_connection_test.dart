// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Steam row of Connections: offered only when the server has a key, link
/// and unlink. The "Show my game" switch the server holds sits under
/// the Steam row, and only while linked (decision 0115).
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/activity_sharing_section.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/features/settings/widgets/connections_section.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

Map<String, Object?> _steam({required bool sharing}) => {
  'provider': 'steam',
  'username': 'Ada on Steam',
  'display_name': null,
  'linked_at': 1,
  'share_activity': sharing,
};

http.Response _json(int status, Object body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class _Server {
  _Server({this.steamEnabled = true, this.links = const []});

  bool steamEnabled;
  int startStatus = 200;
  int sharingStatus = 204;
  List<Map<String, Object?>> links;
  final requests = <String>[];
  final bodies = <String>[];
  final launched = <Uri>[];

  http.Response answer(http.Request request) {
    requests.add('${request.method} ${request.url.path}');
    if (request.body.isNotEmpty) bodies.add(request.body);
    switch ((request.method, request.url.path)) {
      case ('GET', '/version'):
        return _json(200, {
          'name': 'slim-m',
          'version': '0.94.0',
          'protocol': 1,
          'discord_link_enabled': false,
          'steam_link_enabled': steamEnabled,
        });
      case ('GET', '/me/links'):
        return _json(200, links);
      case ('POST', '/me/links/steam/start'):
        if (startStatus != 200) return http.Response('', startStatus);
        return _json(200, {
          'url': 'https://steamcommunity.com/openid/login?x=1',
        });
      case ('PUT', '/me/links/steam/sharing'):
        if (sharingStatus != 204) return _json(sharingStatus, {});
        final enabled = (jsonDecode(request.body) as Map)['enabled'] as bool;
        links = [_steam(sharing: enabled)];
        return http.Response('', 204);
      case ('DELETE', '/me/links/steam'):
        links = [];
        return http.Response('', 204);
    }
    return _json(404, {});
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Server server, {
  bool withActivity = true,
}) async {
  final container = ProviderContainer(
    overrides: [
      // Without a live connection its next try leaves a timer behind.
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      externalUrlLauncherProvider.overrideWithValue((
        url, {
        mode = LaunchMode.platformDefault,
      }) async {
        server.launched.add(url);
        return true;
      }),
      mockApiOverride((request) async => server.answer(request)),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                const ConnectionsSection(),
                if (withActivity) const ActivitySharingSection(),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await waitUntil(
    tester,
    () => server.requests.contains('GET /me/links'),
    reason: 'the links never loaded',
  );
  await pumpFrames(tester);
}

Finder get _shareSwitch => find.byWidgetPredicate(
  (w) => w is AppToggle && w.semanticLabel == 'Show my game',
);

void main() {
  testWidgets('unlinked: Link opens Steam and no switch is offered', (
    tester,
  ) async {
    final server = _Server();
    await _pump(tester, server);

    expect(find.text('Steam'), findsOneWidget);
    expect(find.text('Not linked'), findsOneWidget);
    expect(_shareSwitch, findsNothing);

    await tester.tap(find.widgetWithText(AppButton, 'Link'));
    await waitUntil(tester, () => server.launched.isNotEmpty);

    expect(server.launched.single.host, 'steamcommunity.com');
    expect(server.requests, contains('POST /me/links/steam/start'));
    dismissAppSheet<void>(tester.element(find.text('Code from the page')));
    await pumpFrames(tester);
  });

  testWidgets('a server without a Steam key offers no Steam row', (
    tester,
  ) async {
    final server = _Server(steamEnabled: false);
    await _pump(tester, server);

    expect(find.text('Steam'), findsNothing);
  });

  testWidgets('linked: shows who, and the switch starts as the server has it', (
    tester,
  ) async {
    final server = _Server(links: [_steam(sharing: false)]);
    await _pump(tester, server);

    expect(find.text('Ada on Steam'), findsOneWidget);
    expect(find.text('Show my game'), findsOneWidget);
    expect(tester.widget<AppToggle>(_shareSwitch).value, isFalse);
  });

  testWidgets('the switch sits under the Steam row, level with Unlink', (
    tester,
  ) async {
    final server = _Server(links: [_steam(sharing: true)]);
    await _pump(tester, server, withActivity: false);

    final name = tester.getRect(find.text('Ada on Steam'));
    final label = tester.getRect(find.text('Show my game'));
    final unlink = tester.getRect(find.widgetWithText(AppButton, 'Unlink'));
    expect(label.top, greaterThan(name.bottom));
    expect(label.left, name.left);
    expect(tester.getRect(_shareSwitch).right, moreOrLessEquals(unlink.right));
  });

  testWidgets('a 320px phone with large text does not overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final server = _Server(links: [_steam(sharing: true)]);
    await _pump(tester, server, withActivity: false);

    expect(tester.takeException(), isNull);
    expect(find.text('Show my game'), findsOneWidget);
  });

  testWidgets('the switch sends the choice and reads it back', (tester) async {
    final server = _Server(links: [_steam(sharing: false)]);
    await _pump(tester, server);

    await tester.tap(_shareSwitch);
    await waitUntil(
      tester,
      () => server.requests.contains('PUT /me/links/steam/sharing'),
    );
    await pumpFrames(tester);

    expect(server.bodies.last, jsonEncode({'enabled': true}));
    expect(tester.widget<AppToggle>(_shareSwitch).value, isTrue);
  });

  testWidgets('Unlink removes the link and its switch', (tester) async {
    final server = _Server(links: [_steam(sharing: true)]);
    await _pump(tester, server);

    await tester.tap(find.widgetWithText(AppButton, 'Unlink'));
    await waitUntil(
      tester,
      () => server.requests.contains('DELETE /me/links/steam'),
    );
    await pumpFrames(tester);

    expect(find.text('Not linked'), findsOneWidget);
    expect(_shareSwitch, findsNothing);
  });

  testWidgets('a 501 on start takes the row away', (tester) async {
    final server = _Server()..startStatus = 501;
    await _pump(tester, server);

    await tester.tap(find.widgetWithText(AppButton, 'Link'));
    await waitUntil(
      tester,
      () => server.requests.contains('POST /me/links/steam/start'),
    );
    await pumpFrames(tester);

    expect(find.text('Steam'), findsNothing);
  });

  testWidgets('a failed switch shows its error once, in Connections', (
    tester,
  ) async {
    final server = _Server(links: [_steam(sharing: false)])
      ..sharingStatus = 500;
    await _pump(tester, server);

    await tester.tap(_shareSwitch);
    await waitUntil(
      tester,
      () => server.requests.contains('PUT /me/links/steam/sharing'),
    );
    await pumpFrames(tester);

    final errors = find.byWidgetPredicate((w) => w is AppErrorState);
    expect(errors, findsOneWidget);
    expect(
      find.ancestor(
        of: errors,
        matching: find.byWidgetPredicate((w) => w is ConnectionsSection),
      ),
      findsOneWidget,
    );
  });
}
