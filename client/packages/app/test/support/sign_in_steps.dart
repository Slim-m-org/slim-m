// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Getting the sign-in form to its create step the way a person does.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

import 'async_wait.dart';

/// The `/version` capability that makes the form ask the server who exists.
const usernameCheckCapability = 'username_check';

/// The text field the sign-in form labels [label].
Finder signInField(String label) =>
    find.byWidgetPredicate((w) => w is AppInput && w.semanticLabel == label);

Finder signInButton(String label) => find.widgetWithText(AppButton, label);

/// Takes the way to the create step that is offered as a button: quiet on a
/// known Space, full width at first contact.
Future<void> chooseCreateInstead(WidgetTester tester) async {
  final quiet = signInButton('Create an account instead');
  final button = quiet.evaluate().isNotEmpty
      ? quiet
      : signInButton('Create an account');
  await tester.ensureVisible(button);
  await tester.tap(button);
  await pumpFrames(tester);
}

/// Submits [username] and [password] on a server that answers the lookup with
/// no account, which opens the create step. [button] is 'Continue' on a first visit.
Future<void> submitUntilCreateStep(
  WidgetTester tester, {
  required String username,
  required String password,
  String button = 'Sign in',
}) async {
  await tester.enterText(signInField('Username'), username);
  await tester.enterText(signInField('Password'), password);
  await tester.ensureVisible(signInButton(button));
  await tester.tap(signInButton(button));
  await pumpFrames(tester, frames: 30);
}

/// Submits the create step with what is typed already.
Future<void> submitCreate(WidgetTester tester) async {
  await tester.tap(signInButton('Create account'));
  await pumpFrames(tester);
}
