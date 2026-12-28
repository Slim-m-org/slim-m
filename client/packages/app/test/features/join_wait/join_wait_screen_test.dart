// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What somebody sees who is not let into the Space yet.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_screen.dart';
import 'package:slimm_app/src/features/auth/screens/sign_in_session_ended_notice.dart';
import 'package:slimm_app/src/features/join_wait/providers/join_wait_controller.dart';
import 'package:slimm_app/src/features/join_wait/screens/join_wait_screen.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/join_server.dart';
import '../../support/mock_app_version.dart';

const _phone = Size(390, 844);
const _status = 'GET /join/status';

void main() {
  setUpAll(mockAppVersion);

  testWidgets('signing up says what will be asked, and only then', (
    tester,
  ) async {
    const asked = 'You will be asked to link your old Discord account.';
    await pumpJoin(
      tester,
      JoinServer()
        ..ahead = const {
          'link': true,
          'link_providers': ['discord'],
          'approval': 'always',
        },
      const SignInScreen(),
    );
    expect(find.text(asked), findsNothing);
    await tester.tap(find.text('Create an account instead'));
    await settleJoin(tester);
    expect(find.text(asked), findsOneWidget);
    expect(
      find.text('An admin checks new people here. That can take a while.'),
      findsOneWidget,
    );
  });

  testWidgets('the wait says somebody lets people in, and not why', (
    tester,
  ) async {
    await pumpJoin(
      tester,
      JoinServer(steps: ['approval']),
      const JoinWaitScreen(),
    );

    expect(find.text('Waiting to be let in'), findsOneWidget);
    expect(
      find.text(
        'An admin checks new people here. You can close the app and come back '
        'later.',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(RegExp('ban', caseSensitive: false)),
      findsNothing,
    );
    expect(find.text('Continue'), findsNothing);
  });

  testWidgets(
    'each step is a page of its own, and the last one opens the app',
    (tester) async {
      final server = JoinServer(steps: ['rules', 'email', 'approval']);
      final rig = await pumpJoin(
        tester,
        server,
        const JoinWaitScreen(),
        size: _phone,
      );

      expect(find.text('Read the rules'), findsOneWidget);
      expect(find.textContaining('assume good intent'), findsOneWidget);
      await tester.tap(find.text('I accept the rules'));
      await settleJoin(tester);

      expect(find.text('Confirm your email address'), findsOneWidget);
      expect(find.text('Read the rules'), findsNothing);
      await tester.tap(find.text('Send code'));
      await settleJoin(tester);
      expect(find.text('Enter an email address.'), findsOneWidget);
      expect(server.count('POST /join/email'), 0);

      await tester.enterText(
        find.byKey(const ValueKey('address')),
        ' me@example.com ',
      );
      await tester.tap(find.text('Send code'));
      await settleJoin(tester);
      expect(server.sent.last.$2, {'address': 'me@example.com'});
      expect(
        find.text('If this address can be used here, a code is on its way.'),
        findsOneWidget,
      );

      final code = find.byKey(const ValueKey('code'));
      await tester.enterText(code, '000000');
      await tester.tap(find.text('Confirm'));
      await settleJoin(tester);
      expect(find.textContaining('That code is not right'), findsOneWidget);

      await tester.enterText(code, rightMailCode);
      await tester.tap(find.text('Confirm'));
      await settleJoin(tester);
      expect(find.text('Waiting to be let in'), findsOneWidget);
      expect(rig.container.read(joinWaitProvider).holds, isTrue);

      server.steps = [];
      await tester.pump(const Duration(seconds: 10));
      await settleJoin(tester);
      expect(rig.container.read(joinWaitProvider).holds, isFalse);
      expect(rig.push.registers, 1);
    },
  );

  testWidgets('the old account says why, what else works, and has no way past', (
    tester,
  ) async {
    final server = JoinServer(steps: ['link']);
    await pumpJoin(tester, server, const JoinWaitScreen(), size: _phone);

    expect(
      find.text(
        'This Space was copied from Discord. Link the account you had there.',
      ),
      findsOneWidget,
    );
    expect(
      find.text('No account there? Somebody can still let you in.'),
      findsOneWidget,
    );
    expect(find.text('Link Discord'), findsOneWidget);
    expect(find.text('Not now'), findsNothing);
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));

    server
      ..isLinked = true
      ..isNotFound = true
      ..steps = ['link', 'approval'];
    await tester.pump(const Duration(seconds: 10));
    await settleJoin(tester);
    expect(
      find.text(
        'That account was not in the old place, or somebody came in with it already. Link another one, or wait '
        'until somebody lets you in.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a link that was just made is looked at right away', (
    tester,
  ) async {
    final server = JoinServer(steps: ['link']);
    final rig = await pumpJoin(tester, server, const JoinWaitScreen());
    server
      ..isLinked = true
      ..steps = [];
    refreshMyLinks(rig.container);
    await settleJoin(tester);
    expect(rig.container.read(joinWaitProvider).holds, isFalse);
  });

  testWidgets('emails that cannot be sent leave no field to fill in', (
    tester,
  ) async {
    await pumpJoin(
      tester,
      JoinServer(steps: ['email', 'approval'])..canMail = false,
      const JoinWaitScreen(),
    );
    expect(
      find.text(
        'Emails cannot be sent right now. Somebody can still let you in.',
      ),
      findsOneWidget,
    );
    expect(find.text('Send code'), findsNothing);
  });

  testWidgets('it asks every ten seconds, then every thirty, and not unseen', (
    tester,
  ) async {
    final server = JoinServer(steps: ['approval']);
    final rig = await pumpJoin(tester, server, const JoinWaitScreen());
    final first = server.count(_status);
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
    expect(server.count(_status), inInclusiveRange(first + 11, first + 12));

    final slow = server.count(_status);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
    expect(server.count(_status), slow + 2);

    final lifecycle = rig.container.read(appLifecycleProvider.notifier);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.inactive);
    lifecycle.didChangeAppLifecycleState(AppLifecycleState.hidden);
    final hidden = server.count(_status);
    await tester.pump(const Duration(minutes: 2));
    expect(server.count(_status), hidden);

    lifecycle.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await settleJoin(tester);
    expect(server.count(_status), hidden + 1);
  });

  testWidgets('a lost connection says so and keeps the page', (tester) async {
    final server = JoinServer(steps: ['approval'])..isDown = true;
    final rig = await pumpJoin(tester, server, const JoinWaitScreen());
    expect(find.text('Could not reach this Space'), findsOneWidget);
    expect(rig.container.read(joinWaitProvider).holds, isTrue);

    server.isDown = false;
    await tester.pump(const Duration(seconds: 10));
    await settleJoin(tester);
    expect(find.text('Waiting to be let in'), findsOneWidget);
  });

  testWidgets('leaving offers signing out and deleting the account', (
    tester,
  ) async {
    final server = JoinServer(steps: ['approval']);
    await pumpJoin(tester, server, const JoinWaitScreen(), size: _phone);
    await tester.tap(find.text('Leave'));
    await settleJoin(tester);
    expect(find.text('Sign out'), findsOneWidget);
    expect(find.text('Delete account...'), findsOneWidget);
    // The button names it, so no heading leaves a hole above it.
    expect(find.text('Delete account'), findsNothing);
    final gap =
        tester.getTopLeft(find.textContaining('Permanently')).dy -
        tester.getBottomLeft(find.text('Sign out')).dy;
    expect(gap, lessThan(60));
  });

  testWidgets('an account that is gone is told it was not let in', (
    tester,
  ) async {
    final server = JoinServer(steps: ['approval']);
    final rig = await pumpJoin(
      tester,
      server,
      const Column(
        children: [
          SessionEndedNotice(),
          Expanded(child: JoinWaitScreen()),
        ],
      ),
    );
    expect(find.text(notLetInSentence), findsNothing);

    server.isGone = true;
    await tester.pump(const Duration(seconds: 10));
    await settleJoin(tester);
    expect(rig.container.read(sessionProvider).isSignedIn, isFalse);
    expect(rig.container.read(joinWaitProvider).holds, isFalse);
    expect(find.text(notLetInSentence), findsOneWidget);
  });
}
