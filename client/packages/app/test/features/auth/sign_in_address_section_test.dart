// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The error and its way past stay together, and no match is claimed beside an error.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/auth/providers/foreign_answers.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_address_section.dart';
import 'package:slimm_app/src/features/auth/widgets/server_identity_chip.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

final _server = Uri.parse('http://chat.example');

Future<void> _pump(
  WidgetTester tester, {
  required bool expanded,
  String? error,
}) async {
  final controller = TextEditingController(text: '$_server');
  final focus = FocusNode();
  addTearDown(controller.dispose);
  addTearDown(focus.dispose);
  final answers = ForeignAnswers(Duration.zero)..seen(_server);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        foreignAnswersProvider.overrideWithValue(answers),
        // A plain-http page, so there is a notice about the server to place.
        webPageProvider.overrideWithValue(_server),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SignInAddressSection(
            title: 'Welcome back',
            host: 'chat.example',
            version: const Version(name: 'slim-m', version: '1', protocol: 1),
            status: ServerIdentityStatus.confirmed,
            expanded: expanded,
            controller: controller,
            focusNode: focus,
            server: _server,
            error: error,
            onChanged: (_) {},
            onAccepted: () {},
          ),
        ),
      ),
    ),
  );
  await pumpFrames(tester, frames: 5);
}

void main() {
  testWidgets('with the address field collapsed nothing stands between the '
      'error and its button', (tester) async {
    await _pump(tester, expanded: false, error: 'Could not reach this Space.');

    final error = tester.getRect(find.text('Could not reach this Space.'));
    final button = tester.getRect(find.text('Continue anyway'));
    final notice = tester.getRect(find.textContaining('not on https'));
    expect(button.top, greaterThan(error.bottom));
    expect(notice.top, greaterThan(button.bottom));
  });

  for (final expanded in [true, false]) {
    testWidgets('no identity is called confirmed beside an error, field '
        '${expanded ? 'shown' : 'collapsed'}', (tester) async {
      await _pump(tester, expanded: expanded);
      expect(find.text('Confirmed'), findsOneWidget);

      await _pump(
        tester,
        expanded: expanded,
        error: 'Could not reach this Space.',
      );
      expect(find.text('Confirmed'), findsNothing);
    });
  }
}
