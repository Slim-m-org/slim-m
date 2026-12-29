// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Recovery codes the server issued and nobody saw: Settings says so until a
/// set is on screen.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/totp_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);
const _notice = 'Your recovery codes were never shown. Replace them below.';

final _typing = find.byWidgetPredicate((w) => w is EditableText && !w.readOnly);

/// Replaces the codes and then, while [lose], drops the connection before answering,
/// or refuses with [refusal].
Future<void> _reissue(
  WidgetTester tester, {
  required bool lose,
  int? refusal,
}) async {
  SharedPreferences.setMockInitialValues({});
  await pumpInApp(
    tester,
    const Scaffold(
      body: SingleChildScrollView(
        child: SettingsSectionCard(children: [TotpSection()]),
      ),
    ),
    settle: false,
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      preferencesProvider.overrideWith(
        (ref) => SharedPreferences.getInstance(),
      ),
      mockApiOverride((request) async {
        const json = {'content-type': 'application/json'};
        if (request.url.path == '/auth/totp/recovery-codes') {
          if (lose) throw http.ClientException('Connection closed');
          if (refusal != null) {
            return http.Response('{"error":"no"}', refusal, headers: json);
          }
          return http.Response(
            jsonEncode({
              'recovery_codes': ['seen-code'],
            }),
            200,
            headers: json,
          );
        }
        return http.Response(
          '{"enabled":true,"pending":false,"recovery_codes_remaining":10,'
          '"policy":"optional","confirmed_at":1}',
          200,
          headers: json,
        );
      }),
    ],
  );
  await pumpFrames(tester, frames: 10);
  expect(find.text(_notice), findsNothing);
  await tester.tap(find.text('Recovery codes, 10 left'));
  await pumpFrames(tester, frames: 20);
  await tester.enterText(_typing, '123456');
  await tester.pump();
  await tester.tap(find.text('Replace codes'));
  await pumpFrames(tester, frames: 30);
}

void main() {
  testWidgets('an answer that was lost leaves the notice', (tester) async {
    await _reissue(tester, lose: true);
    expect(find.text(_notice), findsOneWidget);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('slimm.totp.codes_unseen.user-1'), isTrue);
  });

  for (final status in [409, 500]) {
    testWidgets('a $status leaves no notice', (tester) async {
      await _reissue(tester, lose: false, refusal: status);
      expect(find.text(_notice), findsNothing);
    });
  }

  testWidgets('codes that were shown leave none', (tester) async {
    await _reissue(tester, lose: false);
    expect(find.textContaining('seen-code'), findsOneWidget);
    expect(find.text(_notice), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('slimm.totp.codes_unseen.user-1'), isNull);
  });
}
