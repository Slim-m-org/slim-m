// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Signing out of, or deleting, the account on screen from Settings moves on to
/// another listed Space, as signing out from the switcher does.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/settings/widgets/personal_account_sections.dart';

import '../../support/fake_api.dart';
import 'account_host_harness.dart';
import 'account_switcher_support.dart';

const _first = 'https://first.example';
const _second = 'https://second.example';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(pumpEventQueueTimes);
  }
  await tester.pump();
}

Future<AccountHarness> _pump(WidgetTester tester, Widget child) async {
  final h = await twoServers(
    tester,
    extraOverrides: [
      mockApiOverride(
        (request) async => request.url.path == '/auth/totp'
            ? http.Response(
                '{"enabled":false,"pending":false,'
                '"recovery_codes_remaining":0,"policy":"optional",'
                '"confirmed_at":null}',
                200,
              )
            : http.Response('', 204),
      ),
    ],
  );
  await tester.pumpWidget(HostRoot(host: h.host, child: child));
  await _settle(tester);
  return h;
}

List<String> _listed(AccountHarness h) => [
  for (final r in h.host.accounts) r.account!.origin,
];

void main() {
  testWidgets('Sign out in Settings lands on the other Space', (tester) async {
    final h = await _pump(tester, const SignOutRow());

    await tester.tap(find.text('Sign out'));
    await _settle(tester);

    expect(_listed(h), [_second]);
    expect(h.host.active!.account!.origin, _second);
  });

  testWidgets('deleting the account lands on the other Space', (tester) async {
    final h = await _pump(
      tester,
      const SingleChildScrollView(child: AccountSection()),
    );
    expect(_listed(h), [_first, _second]);

    await tester.tap(find.text('Delete account...'));
    await _settle(tester);
    await tester.tap(find.text('Delete permanently'));
    await _settle(tester);
    await tester.enterText(
      find.byWidgetPredicate((w) => w is EditableText && w.obscureText),
      'correct horse',
    );
    await tester.pump();
    await tester.tap(find.text('Delete permanently').last);
    await _settle(tester);

    expect(_listed(h), [_second]);
    expect(h.host.active!.account!.origin, _second);
  });
}
