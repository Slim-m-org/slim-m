// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Joining as the person another Space on this device knows (decisions 0174 and 0175).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';

import '../../support/async_wait.dart';
import '../../support/fake_sync.dart';
import '../../support/mock_app_version.dart';
import '../../support/sign_in_steps.dart';
import '../../support/way_in_others.dart';
import '../../support/way_in_space.dart';
import '../members/profile_copy_rig.dart';

Future<WayInSpace> _open(
  WidgetTester tester,
  List<ProfileSource> sources, {
  ProfileServer? here,
}) async {
  SharedPreferences.setMockInitialValues({});
  final space = WayInSpace(otherwise: here?.answer);
  await openWayIn(
    tester,
    space,
    size: const Size(390, 2400),
    overrides: [
      profileSourcesProvider.overrideWith((ref) => sources),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
    ],
  );
  return space;
}

Future<void> _settleCopy(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue(times: 50));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tapText(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text));
  await tester.tap(find.text(text));
  await pumpFrames(tester, frames: 20);
}

void main() {
  setUpAll(mockAppVersion);
  const join = 'Join as Ann of Maps';

  testWidgets('one other Space: two taps and a password', (tester) async {
    final here = ProfileServer('new');
    final old = ProfileServer.full();
    final source = await otherSpace(tester, old, 'Friends');
    final space = await _open(tester, [source], here: here);

    await tapButton(tester, join);
    expect(typedIn(tester, 'Username'), 'ann');
    expect(find.text('Your profile from Friends'), findsOneWidget);
    await tester.enterText(signInField('Password'), 'only for hearth');
    await tapButton(tester, join);
    await _settleCopy(tester);

    expect(space.sent.single['username'], 'ann');
    expect(space.sent.single['password'], 'only for hearth');
    expect(here.me['display_name'], 'Ann of Maps');
  });

  testWidgets('several Spaces: nothing is picked until somebody picks', (
    tester,
  ) async {
    final sources = [
      await otherSpace(tester, ProfileServer.full(), 'Friends'),
      await otherSpace(tester, ProfileServer('bea'), 'Work'),
    ];
    await _open(tester, sources);
    await tapButton(tester, 'Create an account');
    expect(signInButton('Create account'), findsOneWidget);
    expect(typedIn(tester, 'Username'), isEmpty);
    expect(find.text('See what is copied'), findsNothing);
    await _tapText(tester, 'Ann of Maps');
    expect(signInButton(join), findsOneWidget);
    expect(typedIn(tester, 'Username'), 'ann');
  });

  testWidgets('a name the app does not hold yet picks nothing', (tester) async {
    final source = await otherSpace(
      tester,
      ProfileServer.full(),
      'Friends',
      known: false,
    );
    await _open(tester, [source]);
    await tapButton(tester, 'Create an account');
    expect(signInButton('Create account'), findsOneWidget);
    expect(find.text('Your profile from Friends'), findsOneWidget);
    expect(typedIn(tester, 'Username'), isEmpty);
  });

  testWidgets(
    '"Somebody new" takes out the untouched name, never a typed one',
    (tester) async {
      final source = await otherSpace(tester, ProfileServer.full(), 'Friends');
      await _open(tester, [source]);
      await tapButton(tester, join);
      await _tapText(tester, 'Somebody new');
      expect(typedIn(tester, 'Username'), isEmpty);
      expect(signInButton('Create account'), findsOneWidget);

      await _tapText(tester, 'Ann of Maps');
      await tester.enterText(signInField('Username'), 'riley');
      await _tapText(tester, 'Somebody new');
      expect(typedIn(tester, 'Username'), 'riley');
    },
  );

  for (final (what, met) in [
    ('a known Space', false),
    ('first contact', true),
  ]) {
    testWidgets('a mistyped name on $what picks nobody', (tester) async {
      final source = await otherSpace(tester, ProfileServer.full(), 'Friends');
      SharedPreferences.setMockInitialValues({});
      final space = WayInSpace();
      await openWayIn(
        tester,
        space,
        met: met,
        overrides: [
          profileSourcesProvider.overrideWith((ref) => [source]),
        ],
      );
      await submitAs(
        tester,
        'sma',
        'the real password',
        button: met ? 'Continue' : 'Sign in',
      );
      expect(signInButton('Create account'), findsOneWidget);
      expect(signInButton(join), findsNothing);
      expect(typedIn(tester, 'Username'), 'sma');
      expect(typedIn(tester, 'Password'), met ? '' : 'the real password');
      expect(space.calls, ['/auth/username/check']);
    });
  }

  testWidgets('the way on under a refused password joins as them', (
    tester,
  ) async {
    final source = await otherSpace(tester, ProfileServer.full(), 'Friends');
    await _open(tester, [source]);
    await submitAs(tester, 'sam', 'not the password');
    expect(signInButton('Create an account'), findsNothing);
    await tapButton(tester, join);
    expect(find.text('Your profile from Friends'), findsOneWidget);
    expect(signInButton(join), findsOneWidget);
    expect(
      find.text('sam is taken on Hearth. Pick another name.'),
      findsOneWidget,
    );
  });

  testWidgets('a taken name keeps the profile for the next one', (
    tester,
  ) async {
    final here = ProfileServer('new');
    final source = await otherSpace(tester, ProfileServer.full(), 'Friends');
    final space = await _open(tester, [source], here: here);
    await tapButton(tester, join);
    await submitAs(tester, 'sam', 'only for hearth', button: join);
    expect(
      find.text('sam is taken on Hearth. Pick another name.'),
      findsOneWidget,
    );
    expect(find.textContaining('sign in instead'), findsNothing);
    expect(cursorIn(tester, 'Username'), isTrue);
    await submitAs(tester, 'riley', 'only for hearth', button: join);
    await _settleCopy(tester);
    expect(space.sent.last['username'], 'riley');
    expect(here.me['display_name'], 'Ann of Maps');
  });
}
