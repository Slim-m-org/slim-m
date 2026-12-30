// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A fake server and the Connections page, for the link dialog's tests.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/features/settings/widgets/connections_section.dart';
import 'package:slimm_app/src/features/settings/widgets/link_modal.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import 'async_wait.dart';
import 'fake_api.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 1 << 50,
);

const linkCode = 'ABCDEFGHJKLMNPQRSTUVWXYZ2';

http.Response _json(int status, Object body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

Map<String, Object?> linkedAccountJson(String provider) => {
  'provider': provider,
  'username': 'nick_d',
  'linked_at': 1,
};

class LinkServer {
  final links = <Map<String, Object?>>[];
  final started = <String>[];
  final completed = <String>[];
  final launched = <Uri>[];
  int startStatus = 200;
  int completeStatus = 200;
  Duration startDelay = Duration.zero;
  bool launches = true;
  bool launchThrows = false;
  bool onWeb = false;
  late final ProviderContainer container = ProviderContainer(
    overrides: [
      // Without a live connection its next try leaves a timer behind.
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      linkOnWebProvider.overrideWith((ref) => onWeb),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      externalUrlLauncherProvider.overrideWithValue((
        url, {
        mode = LaunchMode.platformDefault,
      }) async {
        launched.add(url);
        if (launchThrows) throw PlatformException(code: 'ACTIVITY_NOT_FOUND');
        return launches;
      }),
      mockApiOverride((request) async {
        if (request.url.path.endsWith('/start') && startDelay > Duration.zero) {
          await Future<void>.delayed(startDelay);
        }
        return _answer(request);
      }),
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
      final account = linkedAccountJson(parts[3]);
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

Finder linkModal(String service) => find.byKey(ValueKey('link-modal-$service'));
Finder linkField(String service) =>
    find.byKey(ValueKey('link-code-field-$service'));

Future<void> pressLink(WidgetTester tester, String label) async {
  await tester.tap(find.bySemanticsLabel(label));
  await pumpFrames(tester);
}

Future<void> closeLink(WidgetTester tester) async {
  dismissAppSheet<void>(tester.element(find.text('Code from the page')));
  await pumpFrames(tester);
}

Future<void> submitLink(
  WidgetTester tester,
  String service,
  String code,
) async {
  await tester.enterText(linkField(service), code);
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await pumpFrames(tester);
}

/// The Connections page while [shown], as a switch of Space takes it away.
Widget linkTree(ProviderContainer container, {required bool shown}) =>
    UncontrolledProviderScope(
      container: container,
      child: shown
          ? MaterialApp(
              theme: buildTheme(Brightness.light, AppTokens.light),
              home: const Scaffold(
                body: SingleChildScrollView(child: ConnectionsSection()),
              ),
            )
          : const SizedBox.shrink(),
    );
