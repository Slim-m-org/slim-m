// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pop-up card closes after 30 s without window focus, unless something
/// in it would be lost; a phone sheet stays.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_app/src/providers/app_lifecycle.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/member_card_menu.dart';
import '../../support/member_card_rig.dart';
import '../../support/profile_card_people.dart';
import '../../support/reduced_motion_harness.dart';
import '../../support/window_lifecycle.dart';

const _anchor = Key('anchor');
final _card = find.text('Message');

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Opens the card from a focused button, as a row would.
Future<(AppLifecycleNotifier, FocusNode)> _open(
  WidgetTester tester, {
  double width = 900,
}) async {
  tester.view.physicalSize = Size(width, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final window = windowIn(AppLifecycleState.resumed);
  final person = cardPeople['everything']!;
  final container = ProviderContainer(
    overrides: [
      ...person.overrides(await cardArt(tester)),
      windowLifecycle(window),
      mobileLifecycleHostProvider.overrideWithValue(false),
    ],
  );
  addTearDown(container.dispose);
  final node = FocusNode();
  addTearDown(node.dispose);
  await tester.pumpWidget(
    reducedMotionRouterApp(
      container: container,
      size: Size(width, 1600),
      router: GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: TextButton(
                  key: _anchor,
                  focusNode: node,
                  onPressed: () {},
                  child: const Text('row'),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
  node.requestFocus();
  await tester.pump();
  unawaited(
    showMemberProfile(
      tester.element(find.byKey(_anchor)),
      profile: person.profile,
    ),
  );
  await _frames(tester);
  return (window, node);
}

Future<void> _wait(WidgetTester tester, int seconds) async {
  await tester.pump(Duration(seconds: seconds));
  await _frames(tester);
}

void main() {
  testWidgets('30 s without focus closes it and focus goes back', (
    tester,
  ) async {
    final (window, node) = await _open(tester);
    window.setFocused(false);

    await _wait(tester, 29);
    expect(_card, findsOneWidget);
    await _wait(tester, 2);

    expect(_card, findsNothing);
    expect(node.hasPrimaryFocus, isTrue);
  });

  testWidgets('a focused window keeps it, and coming back starts anew', (
    tester,
  ) async {
    final (window, _) = await _open(tester);
    await _wait(tester, 300);
    expect(_card, findsOneWidget);

    window.setFocused(false);
    await _wait(tester, 20);
    window.setFocused(true);
    await _wait(tester, 60);
    window.setFocused(false);
    await _wait(tester, 20);
    expect(_card, findsOneWidget);

    await _wait(tester, 11);
    expect(_card, findsNothing);
  });

  testWidgets('a phone sheet stays', (tester) async {
    final (window, _) = await _open(tester, width: 390);
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
  });

  testWidgets('an unsaved private note keeps it open', (tester) async {
    final (window, _) = await _open(tester);
    final note = find.text('Lent them the big atlas in October.');
    await tester.enterText(note, 'half a sentence');
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
    await tester.enterText(
      find.text('half a sentence'),
      'Lent them the big atlas in October.',
    );
    await _wait(tester, 31);
    expect(_card, findsNothing);
  });

  testWidgets('an open menu keeps it open', (tester) async {
    final (window, _) = await _open(tester);
    await openCardMore(tester);
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
    expect(find.text('Report user'), findsOneWidget);
  });

  testWidgets('a dialog over the card keeps it open', (tester) async {
    final (window, _) = await _open(tester);
    unawaited(
      showDialog<void>(
        context: tester.element(find.byKey(_anchor)),
        builder: (_) => const Text('are you sure'),
      ),
    );
    await _frames(tester);
    window.setFocused(false);
    await _wait(tester, 120);

    expect(_card, findsOneWidget);
    Navigator.of(tester.element(find.text('are you sure'))).pop();
    await _wait(tester, 31);
    expect(_card, findsNothing);
  });

  testWidgets('a held volume slider keeps it open', (tester) async {
    final window = windowIn(AppLifecycleState.resumed);
    var closed = 0;
    final rig = MemberCardRig(
      member: maya,
      permissions: modPerms,
      overrides: [
        windowLifecycle(window),
        mobileLifecycleHostProvider.overrideWithValue(false),
      ],
    );
    await rig.pumpCard(tester, onDone: () => closed++);
    await rig.joinCall(tester);
    final press = await tester.startGesture(
      tester.getCenter(
        find
            .byWidgetPredicate((w) => w is AppSlider && w.semanticLabel != null)
            .first,
      ),
    );
    window.setFocused(false);
    await _wait(tester, 120);
    expect(closed, 0);

    await press.up();
    await _wait(tester, 31);
    expect(closed, 1);
    await rig.leave(tester);
  });
}
