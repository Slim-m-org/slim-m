// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rail header names this build beside the Space wherever no desktop
/// title bar does it already: a phone, a tablet, the web, and macOS.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail_frame.dart';
import 'package:slimm_app/src/providers/direct_route.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/sync_failure.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../desktop/support/desktop_shell_fixture.dart';
import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';
import '../../support/mock_app_version.dart';

const _tokens = api.TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

const _longName = 'The Society for Very Long Space Names';

Future<void> _pumpHeader(
  WidgetTester tester, {
  required double width,
  String name = 'Home',
  DesktopWindowShell? shell,
}) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      directRouteProvider.overrideWith((ref) => Stream.value(false)),
      syncFailureProvider.overrideWith((ref) => null),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      syncControllerProvider.overrideWith(
        (ref) => StubSyncController(ref, SyncStatus.live),
      ),
      hasFailedSinceLiveProvider.overrideWith((ref) => false),
      if (shell != null) desktopWindowShellProvider.overrideWithValue(shell),
      mockApiOverride(
        (request) async => request.url.path == '/version'
            ? http.Response(
                jsonEncode({'name': name, 'version': '1', 'protocol': 1}),
                200,
                headers: {'content-type': 'application/json'},
              )
            : http.Response('{}', 404),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: const Scaffold(body: Column(children: [RailHeader()])),
      ),
    ),
  );
  for (var i = 0; i < 3; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(mockAppVersion);

  testWidgets('a phone names the build beside the Space, small and quiet', (
    tester,
  ) async {
    await _pumpHeader(tester, width: 390);

    final name = tester.getRect(find.text('Home'));
    final build = tester.getRect(find.text('v0.1.0'));
    expect(build.left, name.right + AppSpacing.s8);
    expect(build.center.dy, closeTo(name.center.dy, 2));

    final style = tester.widget<Text>(find.text('v0.1.0')).style!;
    expect(style.fontSize, AppText.micro.fontSize);
    expect(style.color, AppTokens.dark.textSecondary);
  });

  testWidgets('a long Space name gives way to the build at 320 wide', (
    tester,
  ) async {
    await _pumpHeader(tester, width: 320, name: _longName);

    final build = tester.getRect(find.text('v0.1.0'));
    final menu = tester.getRect(find.bySemanticsLabel('Space menu'));
    expect(build.right, lessThanOrEqualTo(menu.left));
    expect(tester.getRect(find.text(_longName)).right, lessThan(build.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('under a desktop title bar the header leaves the build to it', (
    tester,
  ) async {
    await _pumpHeader(
      tester,
      width: 390,
      shell: shellFor(null, active: true, frameless: true),
    );

    expect(find.text('Home'), findsOneWidget);
    expect(find.text('v0.1.0'), findsNothing);
  });
}
