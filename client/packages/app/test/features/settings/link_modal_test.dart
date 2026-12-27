// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The one dialog that links Discord, Slack and Steam, and what Connections
/// does with a link that comes back.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/discord_link_finish.dart';
import 'package:slimm_app/src/features/settings/providers/link_finish.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/features/settings/widgets/connections_section.dart';
import 'package:slimm_app/src/features/settings/widgets/link_modal.dart';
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
  accessExpiresAt: 1 << 50,
);

const _code = 'ABCDEFGHJKLMNPQRSTUVWXYZ2';

http.Response _json(int status, Object body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

class _Server {
  final links = <Map<String, Object?>>[];
  final started = <String>[];
  final completed = <String>[];
  final launched = <Uri>[];
  int startStatus = 200;
  int completeStatus = 200;
  late final ProviderContainer container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      externalUrlLauncherProvider.overrideWithValue((
        url, {
        mode = LaunchMode.platformDefault,
      }) async {
        launched.add(url);
        return true;
      }),
      mockApiOverride((request) async => _answer(request)),
    ],
  );

  http.Response _answer(http.Request request) {
    final path = request.url.path;
    if (path == '/version') {
      return _json(200, {
        'name': 'slim-m',
        'version': '1',
        'protocol': 1,
        'discord_link_enabled': true,
        'slack_link_enabled': true,
        'steam_link_enabled': true,
      });
    }
    if (path == '/me/links') return _json(200, links);
    final parts = path.split('/');
    if (path.endsWith('/start')) {
      started.add(parts[3]);
      if (startStatus != 200) return _json(startStatus, {'error': 'no'});
      return _json(200, {
        'url': 'https://example.test/${parts[3]}',
        'expires_in_seconds': 60,
      });
    }
    if (path.endsWith('/complete')) {
      completed.add(jsonDecode(request.body)['code'] as String);
      if (completeStatus != 200) return _json(completeStatus, {'error': 'no'});
      final account = {
        'provider': parts[3],
        'username': 'nick_d',
        'linked_at': 1,
      };
      links.add(account);
      return _json(200, account);
    }
    return _json(404, {});
  }

  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(1280, 800),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(
            body: SingleChildScrollView(child: ConnectionsSection()),
          ),
        ),
      ),
    );
    await pumpFrames(tester);
  }
}

Finder _modal(String service) => find.byKey(ValueKey('link-modal-$service'));
Finder _field(String service) =>
    find.byKey(ValueKey('link-code-field-$service'));

Future<void> _press(WidgetTester tester, String label) async {
  await tester.tap(find.bySemanticsLabel(label));
  await pumpFrames(tester);
}

Future<void> _close(WidgetTester tester) async {
  dismissAppSheet<void>(tester.element(find.text('Code from the page')));
  await pumpFrames(tester);
}

Future<void> _submit(WidgetTester tester, String service, String code) async {
  await tester.enterText(_field(service), code);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await pumpFrames(tester);
}

void main() {
  testWidgets('not linked: one Link per service and nothing about codes', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester);
    for (final service in ['Discord', 'Slack', 'Steam']) {
      expect(find.bySemanticsLabel('Link $service'), findsOneWidget);
    }
    expect(find.textContaining('code'), findsNothing);
  });

  for (final service in ['discord', 'slack', 'steam']) {
    final name = service[0].toUpperCase() + service.substring(1);
    testWidgets('$name: Link opens the browser and the same dialog', (
      tester,
    ) async {
      final server = _Server();
      await server.show(tester);
      await _press(tester, 'Link $name');
      expect(_modal(service), findsOneWidget);
      expect(find.text('Link $name'), findsWidgets);
      expect(
        find.text('Sign in on the page that just opened.'),
        findsOneWidget,
      );
      expect(_field(service), findsOneWidget);
      expect(server.launched.single.path, '/$service');

      await tester.tap(find.text('Open the page again'));
      await pumpFrames(tester);
      expect(server.started, [service, service]);
      await _close(tester);
      expect(_modal(service), findsNothing);
    });
  }

  testWidgets('a typed code links, says so and closes by itself', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester);
    await _press(tester, 'Link Discord');
    await _submit(tester, 'discord', 'abcde-fghjk-lmnpq-rstuv-wxyz2');
    expect(server.completed, [_code]);
    expect(find.text('Discord is linked.'), findsOneWidget);
    await tester.pump(linkDoneShownFor);
    await pumpFrames(tester);
    expect(_modal('discord'), findsNothing);
    expect(find.text('nick_d'), findsOneWidget);
    expect(find.bySemanticsLabel('Unlink Discord'), findsOneWidget);
  });

  testWidgets('a refused code is explained under the field', (tester) async {
    final server = _Server()..completeStatus = 404;
    await server.show(tester);
    await _press(tester, 'Link Discord');
    await _submit(tester, 'discord', _code);
    expect(find.textContaining('That code did not work.'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('the browser handing back finishes the open dialog', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester);
    await _press(tester, 'Link Discord');
    await server.container
        .read(discordLinkFinisherProvider)
        .completeDelivered(_code);
    await pumpFrames(tester);
    expect(find.text('Discord is linked.'), findsOneWidget);
    await tester.pump(linkDoneShownFor);
    await pumpFrames(tester);
    expect(_modal('discord'), findsNothing);
  });

  testWidgets('an old visit ends the wait and offers to start again', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester);
    await _press(tester, 'Link Discord');
    await tester.pump(const Duration(seconds: 61));
    expect(find.text('The sign-in page is too old now.'), findsOneWidget);
    expect(_field('discord'), findsOneWidget);
    await tester.tap(find.text('Start again'));
    await pumpFrames(tester);
    expect(find.text('Sign in on the page that just opened.'), findsOneWidget);
    expect(server.started, hasLength(2));
    await _close(tester);
  });

  testWidgets('closing ends the wait; a late answer is still shown once', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester);
    await _press(tester, 'Link Discord');
    await _close(tester);
    expect(server.container.read(discordLinkStatusProvider), isA<LinkIdle>());

    await server.container
        .read(discordLinkFinisherProvider)
        .completeDelivered(_code);
    await pumpFrames(tester);
    expect(find.text('Discord is linked.'), findsOneWidget);
    await tester.pump(linkDoneShownFor);
    await pumpFrames(tester);
    expect(_modal('discord'), findsNothing);
    expect(server.completed, [_code]);
  });

  testWidgets('an answer that failed with no dialog up opens one', (
    tester,
  ) async {
    final server = _Server()..completeStatus = 404;
    await server.show(tester);
    await server.container
        .read(discordLinkFinisherProvider)
        .completeDelivered(_code);
    await pumpFrames(tester);
    expect(find.textContaining('That code did not work.'), findsOneWidget);
    await tester.tap(find.text('Start again'));
    await pumpFrames(tester);
    expect(server.started, ['discord']);
    await _close(tester);
    expect(_modal('discord'), findsNothing);
  });

  testWidgets('one service can be started after another was left waiting', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester);
    await _press(tester, 'Link Discord');
    await _close(tester);
    await _press(tester, 'Link Steam');
    expect(_modal('steam'), findsOneWidget);
    await _close(tester);
  });

  testWidgets('a start the server refuses is explained in the dialog', (
    tester,
  ) async {
    final server = _Server()..startStatus = 500;
    await server.show(tester);
    await _press(tester, 'Link Slack');
    expect(find.textContaining('start linking Slack'), findsOneWidget);
    expect(server.launched, isEmpty);
    await _close(tester);
  });

  testWidgets('a narrow window gets a sheet that fits above the keyboard', (
    tester,
  ) async {
    final server = _Server();
    await server.show(tester, size: const Size(390, 700));
    await _press(tester, 'Link Slack');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await pumpFrames(tester);
    expect(tester.takeException(), isNull);
    final sheet = tester.getRect(_modal('slack'));
    expect(sheet.width, 390);
    await tester.ensureVisible(find.bySemanticsLabel('Link with this code'));
    await pumpFrames(tester);
    expect(
      tester.getRect(find.bySemanticsLabel('Link with this code')).bottom,
      lessThanOrEqualTo(380),
    );
    await _close(tester);
  });
}
