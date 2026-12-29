// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The page that asks what a Space is for: when saving fails, with large text, by keyboard and read aloud.
library;

import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/home/widgets/home_pane.dart';

import 'admin_setup_harness.dart';

const _question = 'What is this Space for?';

Future<AdminSetupRig> _ask(
  WidgetTester tester, {
  SetupFacts? facts,
  Size size = const Size(390, 844),
}) => pumpAdminSetup(
  tester,
  setup: facts ?? SetupFacts(soundboardEnabled: true),
  accountAge: const Duration(minutes: 5),
  size: size,
  open: false,
  shell: const HomePane(),
);

void main() {
  testWidgets('a refused save keeps the page and the answer, then works', (
    tester,
  ) async {
    final facts = SetupFacts(soundboardEnabled: true, failName: true);
    final rig = await _ask(tester, facts: facts);
    await tester.tap(find.text('Work'));
    await tester.tap(find.text('Continue'));
    await settleSetup(tester);
    expect(find.text(_question), findsOneWidget);
    expect(find.textContaining('Could not save this'), findsOneWidget);
    facts.failName = false;
    await tester.tap(find.text('Continue'));
    await settleSetup(tester);
    expect(find.text(_question), findsNothing);
    expect(rig.facts.soundboardEnabled, isFalse);
  });

  testWidgets(
    'a nameless Space is asked both, and skipping one shows the next',
    (tester) async {
      await _ask(
        tester,
        facts: SetupFacts(soundboardEnabled: true, spaceName: 'slim-m'),
      );
      expect(find.text('Name your Space'), findsOneWidget);
      await tester.tap(find.text('Skip'));
      await settleSetup(tester);
      expect(find.text(_question), findsOneWidget);
    },
  );

  for (final size in const [Size(320, 568), Size(390, 844), Size(1280, 800)]) {
    testWidgets('text twice as large fits at $size', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _ask(tester, size: size);
      expect(find.text(_question), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await settleSetup(tester);
      expect(find.text('Choose one, or skip this.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the keyboard chooses Work and goes on', (tester) async {
    final rig = await _ask(tester, size: const Size(1280, 800));
    // Skip, Friends, Work.
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleSetup(tester);
    expect(rig.facts.soundboardEnabled, isFalse);
  });

  testWidgets('a screen reader hears each card as one choice', (tester) async {
    final semantics = tester.ensureSemantics();
    await _ask(tester);
    await tester.tap(find.text('Work'));
    await tester.pump();
    final heard = <String>[];
    bool walk(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (data.label.isNotEmpty) {
        heard.add(
          '${data.label.replaceAll('\n', '|')} ${data.flagsCollection.isButton} ${data.flagsCollection.isSelected.name}',
        );
      }
      node.visitChildren(walk);
      return true;
    }

    walk(
      tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    expect(
      heard.where((l) => l.startsWith('Work')),
      hasLength(1),
      reason: 'the words are not read a second time',
    );
    final work = tester
        .getSemantics(
          find.bySemanticsLabel('Work. No soundboard in calls.').first,
        )
        .getSemanticsData();
    expect(work.flagsCollection.isSelected, Tristate.isTrue);
    expect(work.hasAction(SemanticsAction.tap), isTrue);
    semantics.dispose();
  });
}
