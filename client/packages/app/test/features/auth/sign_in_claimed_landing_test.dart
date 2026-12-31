// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// First run opens on the form that fits the deployment's claimed state.
///
/// `/version` says `claimed: false` until the first account registers, and
/// that account becomes the admin, so an unclaimed Space opens on creating
/// one with owner-claim wording. A claimed Space, or a server too old to say,
/// opens on sign-in. A mode chosen by hand is never overridden by the probe.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/mock_app_version.dart';
import '../../support/sign_in_steps.dart';

const _phone = Size(390, 844);
const _desktop = Size(1280, 800);

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  required Map<String, Object?> version,
  Brightness brightness = Brightness.light,
  Map<String, Object?>? laterVersion,
}) async {
  var answers = 0;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final client = MockClient((request) async {
    final body = answers++ == 0 ? version : laterVersion ?? version;
    return http.Response(
      jsonEncode({
        'name': 'slim-m',
        'version': '0.90.0',
        'protocol': 1,
        'invite_required': true,
        ...body,
      }),
      200,
      headers: const {'content-type': 'application/json'},
    );
  });
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      serverUrlProvider.overrideWith(
        (ref) => Uri.parse('https://chat.example'),
      ),
      probeApiProvider.overrideWithValue(
        (baseUrl) => SlimmApi(baseUrl: baseUrl, httpClient: client),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(
          brightness,
          brightness == Brightness.dark ? AppTokens.dark : AppTokens.light,
        ),
        home: const SignInScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(mockAppVersion);

  for (final (label, size) in [('phone', _phone), ('desktop', _desktop)]) {
    group(label, () {
      testWidgets('an unclaimed Space opens on create-account and says who '
          'the first account is', (tester) async {
        await _pump(tester, size: size, version: const {'claimed': false});

        expect(find.text('Create your account'), findsOneWidget);
        expect(find.text('Welcome back'), findsNothing);
        expect(find.textContaining('first account becomes'), findsOneWidget);
        expect(find.textContaining('ask a member'), findsNothing);
        final button = find.widgetWithText(AppButton, 'Create account');
        expect(tester.getRect(button).left, greaterThanOrEqualTo(0));
        expect(tester.getRect(button).right, lessThanOrEqualTo(size.width));
      });

      testWidgets('a claimed Space opens on sign-in', (tester) async {
        await _pump(tester, size: size, version: const {'claimed': true});

        expect(find.text('Welcome back'), findsOneWidget);
        expect(find.text('Create your account'), findsNothing);
        expect(find.textContaining('first account'), findsNothing);
        final button = find.widgetWithText(AppButton, 'Sign in');
        expect(tester.getRect(button).right, lessThanOrEqualTo(size.width));
      });

      testWidgets('a server too old to report claimed opens on sign-in', (
        tester,
      ) async {
        await _pump(tester, size: size, version: const {});

        expect(find.text('Welcome back'), findsOneWidget);
      });
    });
  }

  testWidgets('a claimed Space asked to create an account asks for the invite '
      'code first, without the brand-new hedge', (tester) async {
    await _pump(tester, size: _phone, version: const {'claimed': true});
    await tester.ensureVisible(find.text('Create an account instead'));
    await tester.tap(find.text('Create an account instead'));
    await tester.pumpAndSettle();

    expect(find.text('Invite code'), findsOneWidget);
    expect(find.text('Username'), findsNothing);
    expect(find.textContaining('brand-new'), findsNothing);
    expect(find.textContaining('first account'), findsNothing);
  });

  testWidgets('choosing sign-in by hand is not undone by a later answer '
      'saying unclaimed', (tester) async {
    await _pump(
      tester,
      size: _phone,
      version: const {'claimed': true},
      laterVersion: const {'claimed': false},
    );
    expect(find.text('Welcome back'), findsOneWidget);
    await tester.ensureVisible(find.text('Create an account instead'));
    await tester.tap(find.text('Create an account instead'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('I already have an account'));
    await tester.tap(find.text('I already have an account'));
    await tester.pumpAndSettle();

    await tester.enterText(
      signInField('Space address'),
      'https://other.example',
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('Welcome back'), findsOneWidget);
  });
}
