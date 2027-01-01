// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Joining as the person another Space on this device knows (decisions 0174 and 0175).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/fake_sync.dart';
import '../../support/mock_app_version.dart';
import '../../support/sign_in_steps.dart';
import '../../support/start_from_steps.dart';
import '../../support/way_in_others.dart';
import '../../support/way_in_space.dart';
import '../members/profile_copy_rig.dart';

Future<WayInSpace> _open(
  WidgetTester tester,
  List<ProfileSource> sources, {
  ProfileServer? here,
  Size size = const Size(390, 2400),
  double textScale = 1,
}) async {
  SharedPreferences.setMockInitialValues({});
  final space = WayInSpace(otherwise: here?.answer);
  await openWayIn(
    tester,
    space,
    size: size,
    textScale: textScale,
    overrides: [
      profileSourcesProvider.overrideWith((ref) => sources),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
    ],
  );
  return space;
}

final _chevron = find.descendant(
  of: startFromField,
  matching: find.byIcon(AppIcons.chevronDown),
);

/// Username's drawn box, without the helper line under it.
double _boxHeight(WidgetTester tester) => tester
    .getSize(
      find.descendant(
        of: signInField('Username'),
        matching: find.byWidgetPredicate(
          (w) => w is Container && w.decoration != null,
        ),
      ),
    )
    .height;

Future<void> _settleCopy(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => pumpEventQueue(times: 50));
    await tester.pump(const Duration(milliseconds: 100));
  }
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
    expect(startingFrom(tester), 'Ann of Maps, Friends');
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
    expect(startingFrom(tester), 'New profile');
    await startFrom(tester, 'Ann of Maps');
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
    expect(startingFrom(tester), 'New profile');
    await openStartFrom(tester);
    expect(find.text('Your profile from Friends'), findsOneWidget);
    expect(typedIn(tester, 'Username'), isEmpty);
  });

  testWidgets('"New profile" takes out the untouched name, never a typed one', (
    tester,
  ) async {
    final source = await otherSpace(tester, ProfileServer.full(), 'Friends');
    await _open(tester, [source]);
    await tapButton(tester, join);
    await startFrom(tester, 'New profile');
    expect(typedIn(tester, 'Username'), isEmpty);
    expect(signInButton('Create account'), findsOneWidget);

    await startFrom(tester, 'Ann of Maps');
    await tester.enterText(signInField('Username'), 'riley');
    await startFrom(tester, 'New profile');
    expect(typedIn(tester, 'Username'), 'riley');
  });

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
    expect(startingFrom(tester), 'Ann of Maps, Friends');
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

  testWidgets('twelve Spaces fit behind one field, and the last can be taken', (
    tester,
  ) async {
    final sources = [
      for (var i = 1; i <= 12; i++)
        await otherSpace(tester, ProfileServer.full(), 'Space$i'),
    ];
    await _open(tester, sources);
    await tapButton(tester, 'Create an account');
    expect(find.text('Ann of Maps'), findsNothing);
    await openStartFrom(tester);
    await tester.enterText(
      find.byKey(const ValueKey('choice-search')),
      'Space12',
    );
    await pumpFrames(tester);
    await tester.tap(find.text('Space12').last);
    await pumpFrames(tester, frames: 20);
    expect(startingFrom(tester), 'Ann of Maps, Space12');
    expect(typedIn(tester, 'Username'), 'ann');
  });

  for (final (what, size, scale) in [
    ('a phone', const Size(390, 2400), 1.0),
    ('a desktop window', const Size(1280, 1600), 1.0),
    ('a narrow phone with large text', const Size(320, 2400), 2.0),
  ]) {
    testWidgets('on $what the field is shaped like Username', (tester) async {
      final source = await otherSpace(
        tester,
        ProfileServer.full()..me['display_name'] = 'Ann ' * 12,
        'The Saturday Evening Board Game and Terrible Puns Society',
      );
      final second = await otherSpace(tester, ProfileServer('bea'), 'Work');
      await _open(tester, [source, second], size: size, textScale: scale);
      await tapButton(tester, 'Create an account');
      await startFrom(tester, 'Ann ' * 12);
      final field = tester.getRect(startFromField);
      final username = tester.getRect(signInField('Username'));
      expect(field.left, username.left);
      expect(field.width, username.width);
      expect(field.height, moreOrLessEquals(_boxHeight(tester), epsilon: 1));
      await openStartFrom(tester);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the keyboard opens it, moves, picks and comes back', (
    tester,
  ) async {
    final source = await otherSpace(tester, ProfileServer.full(), 'Friends');
    await _open(tester, [source], size: const Size(1280, 1600));
    await tapButton(tester, join);
    final field = tester.getSemantics(startFromField);
    expect(field.label, 'Start from');
    expect(field.value, 'Ann of Maps, Friends');
    expect(field.flagsCollection.isButton, isTrue);

    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await pumpFrames(tester, frames: 20);
    }

    bool onField() => Focus.of(tester.element(_chevron)).hasPrimaryFocus;

    for (var i = 0; i < 20 && !onField(); i++) {
      await press(LogicalKeyboardKey.tab);
    }
    expect(onField(), isTrue);
    await press(LogicalKeyboardKey.enter);
    expect(find.text('New profile'), findsOneWidget);
    await press(LogicalKeyboardKey.escape);
    expect(find.text('New profile'), findsNothing);
    expect(onField(), isTrue);

    await press(LogicalKeyboardKey.enter);
    await press(LogicalKeyboardKey.arrowDown);
    await press(LogicalKeyboardKey.enter);
    expect(startingFrom(tester), 'New profile');
    expect(onField(), isTrue);
  });
}
