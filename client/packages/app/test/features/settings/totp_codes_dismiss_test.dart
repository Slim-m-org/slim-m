// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Closing the two-factor sheet while its request is still on the way: the server has already
/// replaced or switched on the codes, so the new ones must still be shown.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/totp_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';

/// The one field a sheet offers for typing.
final _typing = find.byWidgetPredicate((w) => w is EditableText && !w.readOnly);

const _tokens = api.TokenPair(
  userId: 'user-1',
  accessToken: 'access-1',
  refreshToken: 'refresh-1',
  accessExpiresAt: 0,
);

class _Server {
  _Server({required this.enabled, required this.hold});

  bool enabled;

  /// Holds back the answer to a reissue or a confirm.
  final Future<void> hold;
  final calls = <String>[];

  MockClient get client => MockClient((request) async {
    final path = request.url.path;
    calls.add('${request.method} $path');
    final json = {'content-type': 'application/json'};
    if (path == '/auth/totp/recovery-codes' || path == '/auth/totp/confirm') {
      await hold;
      enabled = true;
      return http.Response(
        jsonEncode({
          'recovery_codes': ['late-code-one', 'late-code-two'],
        }),
        200,
        headers: json,
      );
    }
    if (path == '/auth/totp/enrol') {
      return http.Response(
        jsonEncode({
          'secret': 'JBSWY3DPEHPK3PXP',
          'provisioning_uri': 'otpauth://totp/demo:ada?secret=JBSWY3DPEHPK3PXP',
        }),
        200,
        headers: json,
      );
    }
    return http.Response(
      jsonEncode({
        'enabled': enabled,
        'pending': false,
        'recovery_codes_remaining': enabled ? 10 : 0,
        'policy': 'optional',
        'confirmed_at': enabled ? 1 : null,
      }),
      200,
      headers: json,
    );
  });
}

Future<void> _pump(WidgetTester tester, _Server server) async {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      apiProvider.overrideWith((ref) {
        final built = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: server.client,
        );
        ref.onDispose(built.close);
        return built;
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: SettingsSectionCard(children: [TotpSection()]),
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester, frames: 10);
}

Future<void> _waitForCall(WidgetTester tester, _Server server, String call) =>
    tester.runAsync(() async {
      while (!server.calls.contains(call)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });

Future<void> _closeSheet(WidgetTester tester) async {
  await tester.tap(find.text('Cancel').last);
  await pumpFrames(tester, frames: 20);
}

Future<void> _letAnswerLand(WidgetTester tester, Completer<void> hold) async {
  hold.complete();
  await pumpFrames(tester, frames: 20);
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await pumpFrames(tester, frames: 40);
}

void main() {
  testWidgets('new recovery codes are shown after their sheet was closed', (
    tester,
  ) async {
    final hold = Completer<void>();
    final server = _Server(enabled: true, hold: hold.future);
    await _pump(tester, server);

    await tester.tap(find.textContaining('Recovery codes,'));
    await pumpFrames(tester, frames: 20);
    await tester.enterText(_typing, '654321');
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(AppButton, 'Replace codes').last);
    await _waitForCall(tester, server, 'POST /auth/totp/recovery-codes');
    await _closeSheet(tester);

    await _letAnswerLand(tester, hold);

    expect(find.textContaining('late-code-one'), findsOneWidget);
  });

  testWidgets('recovery codes are shown after the setup sheet was closed', (
    tester,
  ) async {
    final hold = Completer<void>();
    final server = _Server(enabled: false, hold: hold.future);
    await _pump(tester, server);

    await tester.tap(find.text('Turn on'));
    await pumpFrames(tester, frames: 20);
    await tester.enterText(_typing, 'correct horse');
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    await pumpFrames(tester, frames: 30);
    await tester.enterText(_typing, '123456');
    await pumpFrames(tester);
    final submit = find.widgetWithText(AppButton, 'Turn on').last;
    await tester.ensureVisible(submit);
    await pumpFrames(tester);
    await tester.tap(submit);
    await _waitForCall(tester, server, 'POST /auth/totp/confirm');
    await tester.tapAt(const Offset(4, 4));
    await pumpFrames(tester, frames: 20);

    await _letAnswerLand(tester, hold);

    expect(find.textContaining('late-code-one'), findsOneWidget);
    expect(find.text('ON'), findsOneWidget);
  });

  testWidgets('codes are shown when the answer lands as the sheet slides out', (
    tester,
  ) async {
    final hold = Completer<void>();
    final server = _Server(enabled: false, hold: hold.future);
    await _pump(tester, server);

    await tester.tap(find.text('Turn on'));
    await pumpFrames(tester, frames: 20);
    await tester.enterText(_typing, 'correct horse');
    await pumpFrames(tester);
    await tester.tap(find.widgetWithText(AppButton, 'Continue'));
    await pumpFrames(tester, frames: 30);
    await tester.enterText(_typing, '123456');
    await pumpFrames(tester);
    final submit = find.widgetWithText(AppButton, 'Turn on').last;
    await tester.ensureVisible(submit);
    await pumpFrames(tester);
    await tester.tap(submit);
    await _waitForCall(tester, server, 'POST /auth/totp/confirm');
    await tester.tapAt(const Offset(4, 4));
    await tester.pump(const Duration(milliseconds: 30));

    hold.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await pumpFrames(tester, frames: 60);

    expect(find.textContaining('late-code-one'), findsOneWidget);
  });
}
