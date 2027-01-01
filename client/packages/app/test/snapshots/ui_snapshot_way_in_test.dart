// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way into a Space in each of its states, on a phone and a desktop window,
/// light, dark, with larger text and with a very long Space name.
///
/// The overflow assertion runs everywhere; PNGs are written only under
/// SLIMM_UI_SNAPSHOTS=1, like every sibling in this family.
library;

import 'dart:convert';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/providers/web_session.dart';

import '../features/members/profile_copy_rig.dart';
import '../support/async_wait.dart';
import '../support/fake_sync.dart';
import '../support/mock_app_version.dart';
import '../support/sign_in_steps.dart';
import '../support/start_from_steps.dart';
import '../support/way_in_others.dart';
import '../support/way_in_space.dart';
import '../ui_snapshot_support.dart';

const _viewports = {'phone': Size(390, 844), 'desktop': Size(1280, 800)};

const _looks = {
  'light': (Brightness.light, 1.0, 'Hearth'),
  'dark': (Brightness.dark, 1.0, 'Hearth'),
  'large': (Brightness.light, 1.3, 'Hearth'),
  'longname': (
    Brightness.light,
    1.0,
    'The Saturday Evening Board Game and Terrible Puns Society Hq',
  ),
};

const _community = InviteCommunity(
  name: 'Hearth',
  memberCount: 12,
  invitedBy: 'Sam',
  usesRemaining: null,
  expiresAt: null,
);

/// A face, so a picture that fails to draw is visible as missing.
final _face = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAABD0lEQVR4nO2Zyw3CMBBEAVEMJ0qgBs4UQVkUQhWUwyFSDkkU8M6sxtbOO/LZ7NsxEJvj9Xk/jMxJ3QCKBdRYQI0F1FhAzTmp7vtxWT94e33oFyILbPa9fpZoQhPYb33zxRQNzmegqXvwXQvQBMAm8CigBCgjBOsM/zUaF2CNH6wWFOB2j9QsuYQyxh+uXDKBrmgWyFs/sfr1EugNC6ixgJpmgYx9LVK/XgK9ERHIW0WByiUTSAohVjOeANchXK3qEppghYDUQQ+2pmuHNwn4CDhLKNYHJUDa4W5TFD2eTk/MnY36/8BM9j3fzF8C2Rv5HX4OovbvQA9YQI0F1FhAjQXUWECNBdRYQI0F1Awv8AUolUg6xNjNzQAAAABJRU5ErkJggg==',
);

typedef _Scene = ({
  WayInSpace Function(String name) space,
  int others,
  bool invited,
  List<Object> steps,

  /// The web app on the Space's own address, where no address field shows.
  bool ownPage,
  bool trial,
});

_Scene _scene(
  List<Object> steps, {
  WayInSpace Function(String name)? space,
  int others = 0,
  bool invited = false,
  bool ownPage = false,
  bool trial = false,
}) => (
  space: space ?? (name) => WayInSpace(name: name),
  others: others,
  invited: invited,
  steps: steps,
  ownPage: ownPage,
  trial: trial,
);

/// A list of button labels taps the first that is there; a pair types and submits.
const _create = ['Create an account', 'Create an account instead'];
const _wrong = ('sam', 'not the password');

final _scenes = <String, _Scene>{
  '01_invited': _scene(const [], invited: true),
  '02_first_visit': _scene(const []),
  '03_have_an_account': _scene(const [
    _create,
    [
      'I already have an account on Hearth',
      'I already have an account on this Space',
      'I already have an account',
    ],
  ]),
  '04_unknown_name': _scene(const [('riley', 'the old one')]),
  '05_wrong_password': _scene(const [_wrong]),
  '06_forgot_password': _scene(const [
    ['Forgot password?'],
  ]),
  '07_invite_only_unknown': _scene(const [
    ('riley', 'the old one'),
  ], space: (name) => WayInSpace(name: name, inviteRequired: true)),
  '08_read_only': _scene(const [
    _wrong,
  ], space: (name) => WayInSpace(name: name, readOnly: true)),
  '09_join_one': _scene(const [
    ['Join as Ann of Maps', ..._create],
  ], others: 1),
  '09_join_preview': _scene(const [
    ['Join as Ann of Maps', ..._create],
    ['See what is copied'],
  ], others: 1),
  '09_join_several': _scene(const [_create], others: 2),
  '09_join_several_open': _scene(const [_create, #openStartFrom], others: 2),
  '09_join_one_open': _scene(const [
    ['Join as Ann of Maps', ..._create],
    #openStartFrom,
  ], others: 1),
  '10_reset_window': _scene(const [
    ['Forgot password?'],
    ['Reset password'],
  ]),
  '14_first_screen_other_space': _scene(const [], others: 1),
  '15_taken_invited': _scene(const [('sam', 'only for here')], invited: true),
  '15_taken_join_as': _scene(const [
    ['Join as Ann of Maps', ..._create],
    ('sam', 'only for here'),
  ], others: 1),
  '16_own_page_first_visit': _scene(const [], ownPage: true),
  '16_own_page_unknown_name': _scene(const [
    ('riley', 'the old one'),
  ], ownPage: true),
  '16_own_page_wrong_password': _scene(const [_wrong], ownPage: true),
  '16_own_page_forgot': _scene(const [
    ['Forgot password?'],
  ], ownPage: true),
  '17_unclaimed': _scene(
    const [],
    space: (name) => WayInSpace(name: name, claimed: false),
  ),
  '18_trial': _scene(
    const [],
    space: (name) => WayInSpace(name: name, trialAccounts: true),
    invited: true,
    trial: true,
  ),
  '19_join_checks_discord': _scene(
    const [_create],
    space: (name) => WayInSpace(
      name: name,
      joinChecks: const {
        'link': true,
        'link_providers': ['discord'],
        'approval': 'sometimes',
      },
    ),
  ),
  '11_after_reset': _scene(const [
    ['Forgot password?'],
    ['Reset password'],
    #reset,
  ]),
};

Future<void> _run(WidgetTester tester, Object step) async {
  switch (step) {
    case (final String name, final String password):
      await tester.enterText(signInField('Username'), name);
      await tester.enterText(signInField('Password'), password);
      final button = [
        'Create account',
        'Join as Ann of Maps',
        'Continue',
        'Sign in',
      ].map(signInButton).firstWhere((b) => b.evaluate().isNotEmpty);
      await tester.ensureVisible(button);
      await tester.tap(button);
    case final List<String> labels:
      final found = labels
          .map(find.text)
          .where((f) => f.evaluate().isNotEmpty)
          .firstOrNull;
      if (found == null) fail('None of these is on screen: $labels');
      await tester.ensureVisible(found.first);
      await tester.tap(found.first);
    case #openStartFrom:
      await openStartFrom(tester);
    case #reset:
      await tester.enterText(signInField('Reset code'), 'code');
      await tester.enterText(signInField('New password'), 'a fresh password');
      await tester.tap(signInButton('Set new password'));
  }
  await pumpFrames(tester, frames: 40);
}

Future<void> _shoot(
  WidgetTester tester,
  String name,
  _Scene scene, {
  required Size size,
  required Brightness brightness,
  required double textScale,
  required String spaceName,
}) async {
  SharedPreferences.setMockInitialValues({});
  final sources = [
    if (scene.others > 0)
      await otherSpace(
        tester,
        ProfileServer.full()..pictures['avatar'] = _face,
        'Friends',
      ),
    if (scene.others > 1)
      await otherSpace(tester, ProfileServer('bea'), 'Work'),
  ];
  await openWayIn(
    tester,
    scene.space(spaceName),
    size: size,
    brightness: brightness,
    textScale: textScale,
    overrides: [
      if (scene.ownPage) webPageProvider.overrideWithValue(wayInAddress),
      if (scene.trial) pendingTrialChoiceProvider.overrideWith((ref) => true),
      profileSourcesProvider.overrideWith((ref) => sources),
      syncControllerProvider.overrideWith((ref) => NoopSyncController(ref)),
      if (scene.invited) ...[
        pendingInviteProvider.overrideWith((ref) => 'C1'),
        pendingInviteCommunityProvider.overrideWith((ref) => _community),
      ],
    ],
  );
  for (final step in scene.steps) {
    await _run(tester, step);
  }
  // A fetched picture is decoded outside the fake clock.
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await pumpFrames(tester, frames: 10);
  }
}

void main() {
  setUpAll(loadRealFonts);
  setUpAll(mockAppVersion);

  for (final MapEntry(key: viewport, value: size) in _viewports.entries) {
    for (final MapEntry(key: look, value: (brightness, textScale, spaceName))
        in _looks.entries) {
      for (final MapEntry(key: name, value: scene) in _scenes.entries) {
        testWidgets('way in, $name, $viewport, $look', (tester) async {
          await _shoot(
            tester,
            name,
            scene,
            size: size,
            brightness: brightness,
            textScale: textScale,
            spaceName: spaceName,
          );
          await writeSnapshot(tester, 'way_in_${name}_${viewport}_$look');
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 10));
        });
      }
    }
  }

  for (final brightness in Brightness.values) {
    testWidgets('way in, keyboard open and close button hovered, '
        '${brightness.name}', (tester) async {
      await _shoot(
        tester,
        'keyboard',
        _scenes['02_first_visit']!,
        size: const Size(390, 844),
        brightness: brightness,
        textScale: 1,
        spaceName: 'Hearth',
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 336 * 1);
      await pumpFrames(tester);
      await _run(tester, _wrong);
      await writeSnapshot(
        tester,
        'way_in_12_keyboard_phone_${brightness.name}',
      );
      await tester.pumpWidget(const SizedBox());
      tester.view.resetViewInsets();

      await _shoot(
        tester,
        'tooltip',
        _scenes['10_reset_window']!,
        size: const Size(1280, 800),
        brightness: brightness,
        textScale: 1,
        spaceName: 'Hearth',
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.bySemanticsLabel('Close')));
      await pumpFrames(tester, frames: 60);
      await writeSnapshot(
        tester,
        'way_in_13_close_hovered_desktop_${brightness.name}',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }
}
