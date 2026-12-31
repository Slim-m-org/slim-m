// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// On the real sign-in form: an invite to a new Space, then its address changed to one already signed in to.
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/accounts/providers/member_invite.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/mock_app_version.dart';
import '../../support/sign_in_steps.dart';
import 'account_host_harness.dart';
import 'account_switcher_support.dart';

const _first = 'https://first.example';
const _new = 'https://new.example';

Future<http.Response> _answer(http.Request request) async =>
    request.url.path == '/version'
    ? http.Response(
        jsonEncode({'name': 'slim-m', 'version': '0.10.0', 'protocol': 1}),
        200,
        headers: const {'content-type': 'application/json'},
      )
    : http.Response('{}', 404);

void main() {
  setUpAll(mockAppVersion);

  testWidgets('the form never hands one Space the code of another', (
    tester,
  ) async {
    final h = await twoServers(
      tester,
      size: const Size(900, 1600),
      extraOverrides: [
        probeApiProvider.overrideWithValue((_) => testApi(_answer)),
      ],
    );
    await tester.runAsync(h.host.beginAdd);
    final joining = h.host.active!.container;
    joining.read(chosenServerProvider.notifier).choose(Uri.parse(_new));
    joining.read(pendingInviteProvider.notifier).state = 'NEW-CODE';
    await tester.runAsync(pumpEventQueueTimes);
    await tester.pumpWidget(
      HostRoot(host: h.host, child: const SignInScreen()),
    );
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(pumpEventQueueTimes);
    }
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        await tester.runAsync(pumpEventQueueTimes);
      }
    }

    await tester.tap(find.text('I already have an account'));
    await settle();
    await tester.enterText(signInField('Space address'), _first);
    await settle();
    await tester.enterText(signInField('Username'), 'ann');
    await tester.enterText(signInField('Password'), 'correct horse');
    await settle();
    await tester.tap(find.text('Sign in').last);
    await settle();
    expect(h.host.active!.account!.origin, _first);
    expect(h.host.active!.container.read(memberInviteProvider), isNull);
  });
}
