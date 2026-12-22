// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The sign-in screen says up front when this browser will not keep the session across a reload.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/auth/screens/sign_in_reason_notices.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../ui_snapshot_support.dart';

Widget _app(String? page, {String server = 'https://space.example'}) =>
    ProviderScope(
      overrides: [
        webPageProvider.overrideWithValue(
          page == null ? null : Uri.parse(page),
        ),
        serverUrlProvider.overrideWith((ref) => Uri.parse(server)),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: SignInReasonNotices()),
      ),
    );

final _notice = find.textContaining('A reload asks you to sign in again');

/// The whole screen on [size], with [server] chosen on a page at `https://chat.other`.
Future<void> _signIn(WidgetTester tester, Size size, String server) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      webPageProvider.overrideWithValue(Uri.parse('https://chat.other/app/')),
      serverUrlProvider.overrideWith((ref) => Uri.parse(server)),
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      probeApiProvider.overrideWithValue(
        (baseUrl) => api.SlimmApi(
          baseUrl: baseUrl,
          httpClient: MockClient((_) async => http.Response('{}', 404)),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const SignInScreen(),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(seconds: 1));
}

Future<void> _typeServer(WidgetTester tester, String address) async {
  await tester.enterText(find.bySemanticsLabel('Server').last, address);
  // Past the probe's debounce, so its timer is not left pending.
  await tester.pump(const Duration(seconds: 2));
  await tester.pump();
}

void main() {
  setUpAll(loadRealFonts);

  final other = Uri.parse('https://space.example');

  group('why a browser keeps no session', () {
    test('another origin is named, and so is a page without https', () {
      expect(
        webSessionMemoryReasonFor(other, page: Uri.parse('https://app.test')),
        WebSessionMemoryReason.otherOrigin,
      );
      expect(
        webSessionMemoryReasonFor(
          Uri.parse('http://app.test'),
          page: Uri.parse('http://app.test'),
        ),
        WebSessionMemoryReason.insecurePage,
      );
    });

    test('its own origin over https keeps a cookie, so there is no reason', () {
      expect(
        webSessionMemoryReasonFor(
          other,
          page: Uri.parse('https://space.example'),
        ),
        isNull,
      );
    });
  });

  group('the notice', () {
    testWidgets('names another address when the Space is on one', (
      tester,
    ) async {
      await tester.pumpWidget(_app('https://app.test'));

      expect(find.textContaining('Space on another address'), findsOneWidget);
      expect(
        find.textContaining('A reload asks you to sign in'),
        findsOneWidget,
      );
    });

    testWidgets('names the missing https on a plain page', (tester) async {
      await tester.pumpWidget(
        _app('http://space.example', server: 'http://space.example'),
      );

      expect(find.textContaining('not on https'), findsOneWidget);
      expect(find.textContaining('another address'), findsNothing);
    });

    testWidgets('says nothing where the session is kept', (tester) async {
      await tester.pumpWidget(_app('https://space.example'));
      expect(_notice, findsNothing);

      await tester.pumpWidget(_app(null));
      expect(_notice, findsNothing);
    });
  });

  group('on the sign-in screen it is about the address in the field', () {
    testWidgets('and goes when that becomes the page\'s own', (tester) async {
      await _signIn(tester, const Size(1400, 880), 'https://chat.example');
      expect(_notice, findsOneWidget);

      await _typeServer(tester, 'https://chat.other');
      expect(_notice, findsNothing);
    });

    testWidgets('and comes when another Space is typed', (tester) async {
      await _signIn(tester, const Size(1400, 880), 'https://chat.other');
      expect(_notice, findsNothing);

      await _typeServer(tester, 'chat.example');
      expect(_notice, findsOneWidget);

      await _typeServer(tester, '');
      expect(_notice, findsNothing, reason: 'back to the chosen Space');
    });

    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      testWidgets('at ${size.width.toInt()} wide it keeps clear of the field '
          'below it', (tester) async {
        await _signIn(tester, size, 'https://chat.example');
        await writeSnapshot(
          tester,
          'sign-in-web-session-${size.width.toInt()}',
        );

        final label = tester.getRect(find.text('Server'));
        expect(
          label.top - tester.getRect(_notice).bottom,
          greaterThanOrEqualTo(AppSpacing.s8),
        );
      });
    }
  });
}
