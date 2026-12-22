// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Sign out all other devices" in one action, behind the same confirm sheet
/// each row's own sign-out already uses. See `devices_section.dart`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:slimm_app/src/features/settings/widgets/personal_account_sections.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

String _deviceJson(
  String id,
  String name, {
  bool isCurrent = false,
  Map<String, Object?> extra = const {},
}) => jsonEncode({
  'id': id,
  'name': name,
  'created_at': 0,
  'last_seen_at': DateTime.now().millisecondsSinceEpoch,
  'is_current': isCurrent,
  ...extra,
});

Future<ProviderContainer> _pump(
  WidgetTester tester,
  FutureOr<http.Response> Function(http.Request) handler, {
  List<Override> extra = const [],
}) async {
  final container = ProviderContainer(
    overrides: [
      ...extra,
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride((request) async => handler(request)),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: DevicesSection()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('signing out all other devices removes them and keeps this one', (
    tester,
  ) async {
    final removed = <String>{};
    var devicesFetched = 0;
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/devices') {
        devicesFetched += 1;
        final live = [
          _deviceJson('this', 'This laptop', isCurrent: true),
          if (!removed.contains('phone')) _deviceJson('phone', 'A phone'),
          if (!removed.contains('tablet')) _deviceJson('tablet', 'A tablet'),
        ];
        return http.Response(
          '[${live.join(',')}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'DELETE') {
        removed.add(request.url.pathSegments.last);
        return http.Response('', 204);
      }
      return http.Response('{}', 404);
    });

    expect(find.text('This laptop'), findsOneWidget);
    expect(find.text('A phone'), findsOneWidget);
    expect(find.text('A tablet'), findsOneWidget);

    await tester.tap(find.text('Sign out others'));
    await tester.pumpAndSettle();
    expect(find.text('Sign out all other devices?'), findsOneWidget);
    await tester.tap(find.widgetWithText(AppButton, 'Sign out all'));
    await tester.pumpAndSettle();

    expect(removed, {'phone', 'tablet'});
    expect(find.text('This laptop'), findsOneWidget);
    expect(find.text('A phone'), findsNothing);
    expect(find.text('A tablet'), findsNothing);
    expect(
      devicesFetched,
      greaterThan(1),
      reason: 'the list must refresh afterwards',
    );
  });

  testWidgets(
    'a partial failure names what is left, rather than claiming success',
    (tester) async {
      final removed = <String>{};
      await _pump(tester, (request) {
        if (request.method == 'GET' && request.url.path == '/devices') {
          final live = [
            _deviceJson('this', 'This laptop', isCurrent: true),
            if (!removed.contains('phone')) _deviceJson('phone', 'A phone'),
            if (!removed.contains('tablet')) _deviceJson('tablet', 'A tablet'),
          ];
          return http.Response(
            '[${live.join(',')}]',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'DELETE' &&
            request.url.pathSegments.last == 'tablet') {
          return http.Response(
            jsonEncode({'error': 'server unavailable'}),
            500,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.method == 'DELETE') {
          removed.add(request.url.pathSegments.last);
          return http.Response('', 204);
        }
        return http.Response('{}', 404);
      });

      await tester.tap(find.text('Sign out others'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(AppButton, 'Sign out all'));
      await tester.pumpAndSettle();

      expect(find.byType(AppErrorState), findsOneWidget);
      expect(find.textContaining('A tablet'), findsWidgets);
      expect(
        find.text('A phone'),
        findsNothing,
        reason: 'the one that did succeed still leaves',
      );
    },
  );

  testWidgets('leaving the pane mid sign-out still signs out the rest', (
    tester,
  ) async {
    final removed = <String>{};
    final firstDelete = Completer<void>();
    final container = await _pump(tester, (request) async {
      if (request.method == 'GET' && request.url.path == '/devices') {
        final live = [
          _deviceJson('this', 'This laptop', isCurrent: true),
          if (!removed.contains('phone')) _deviceJson('phone', 'A phone'),
          if (!removed.contains('tablet')) _deviceJson('tablet', 'A tablet'),
        ];
        return http.Response(
          '[${live.join(',')}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      if (request.method == 'DELETE') {
        if (removed.isEmpty) await firstDelete.future;
        removed.add(request.url.pathSegments.last);
        return http.Response('', 204);
      }
      return http.Response('{}', 404);
    });

    await tester.tap(find.text('Sign out others'));
    await pumpFrames(tester, frames: 20);
    await tester.tap(find.widgetWithText(AppButton, 'Sign out all'));
    await tester.pump();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SizedBox.shrink(),
      ),
    );
    firstDelete.complete();
    await pumpFrames(tester);

    expect(tester.takeException(), isNull);
    expect(removed, {'phone', 'tablet'});
  });

  testWidgets(
    'no bulk action is offered when there is nothing else to sign out',
    (tester) async {
      await _pump(tester, (request) {
        if (request.method == 'GET' && request.url.path == '/devices') {
          return http.Response(
            '[${_deviceJson('this', 'This laptop', isCurrent: true)}]',
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      });

      expect(find.text('Sign out others'), findsNothing);
    },
  );

  testWidgets('a failed load offers Retry, which reloads the list', (
    tester,
  ) async {
    var fetches = 0;
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/devices') {
        fetches += 1;
        if (fetches == 1) return http.Response('{"error":"x"}', 500);
        return http.Response(
          '[${_deviceJson('this', 'This laptop', isCurrent: true)}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });

    expect(find.text('Could not load devices.'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await waitUntil(tester, () => fetches >= 2);

    expect(find.text('This laptop'), findsOneWidget);
  });

  testWidgets('this device is listed first wherever the server puts it', (
    tester,
  ) async {
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/devices') {
        final live = [
          _deviceJson('phone', 'A phone'),
          _deviceJson('this', 'This laptop', isCurrent: true),
        ];
        return http.Response(
          '[${live.join(',')}]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });

    expect(
      tester.getTopLeft(find.text('This laptop')).dy,
      lessThan(tester.getTopLeft(find.text('A phone')).dy),
    );
  });

  testWidgets('a browser that signed out and back in says it signed in just '
      'now, not when the install first did', (tester) async {
    final now = DateTime.now();
    await _pump(tester, (request) {
      if (request.method == 'GET' && request.url.path == '/devices') {
        final row = _deviceJson(
          'web',
          'Web (Firefox)',
          extra: {
            'created_at': now
                .subtract(const Duration(days: 30))
                .millisecondsSinceEpoch,
            'signed_in_at': now.millisecondsSinceEpoch,
            'client_kind': 'web',
            'client_version': '0.131.0',
          },
        );
        return http.Response(
          '[$row]',
          200,
          headers: {'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });

    final line = find.textContaining('signed\u00A0in');
    expect(line, findsOneWidget);
    final text = tester.widget<Text>(line).data!.replaceAll('\u00A0', ' ');
    expect(text, endsWith('signed in just now'));
  });

  testWidgets('this device shows the running version, not the server\'s', (
    tester,
  ) async {
    await _pump(
      tester,
      (request) async => http.Response(
        '[${_deviceJson('this', 'This laptop', isCurrent: true, extra: {'client_kind': 'android', 'client_version': '0.147.0'})},'
        '${_deviceJson('other', 'Old phone', extra: {'client_kind': 'android', 'client_version': '0.140.0'})}]',
        200,
        headers: {'content-type': 'application/json'},
      ),
      extra: [
        appInfoProvider.overrideWith(
          (ref) => PackageInfo(
            appName: 'slim-m',
            packageName: 'top.npcserver.slimm',
            version: '0.148.0',
            buildNumber: '1',
          ),
        ),
      ],
    );

    expect(find.textContaining('0.148.0'), findsOneWidget);
    expect(find.textContaining('0.147.0'), findsNothing);
    expect(find.textContaining('0.140.0'), findsOneWidget);
  });
}
