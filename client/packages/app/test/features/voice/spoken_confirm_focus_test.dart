// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where keyboard focus goes while the spoken kick and timeout card is up.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/voice/providers/spoken_confirm.dart';
import 'package:slimm_app/src/features/voice/widgets/spoken_confirm_prompt.dart';

import '../../support/spoken_confirm_rig.dart';

final _card = find.byKey(SpokenConfirmPrompt.cardKey);
final _action = find.byKey(SpokenConfirmPrompt.actionKey);
const _two = [('u1', 'Ada', 'ada'), ('u2', 'Aida', 'aida')];

final _cancel = find.byKey(SpokenConfirmPrompt.cancelKey);

Future<void> _arrive(
  WidgetTester tester,
  SpokenRig rig,
  api.VoiceCommandConfirm frame,
) async {
  rig.send(frame);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _ready(WidgetTester tester) =>
    tester.pump(const Duration(seconds: 1));

class _Game extends RunningGameController {
  @override
  RunningGame? build() => null;

  void run(GameSize? size) => state = size == null
      ? null
      : RunningGame(channelId: 'v1', moduleId: 'g', size: size);
}

void main() {
  group('keyboard focus', () {
    spokenTest('Tab stays inside the card once F6 has gone in', (tester) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame(people: _two));
      await _ready(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      for (var i = 0; i < 8; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        expect(rig.composer.hasFocus, isFalse, reason: 'tab $i');
        expect(rig.other.hasFocus, isFalse, reason: 'tab $i');
      }
    });

    spokenTest('closing gives focus back to where F6 came from', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame());
      rig.other.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_card, findsNothing);
      expect(rig.other.hasPrimaryFocus, isTrue);
    });

    spokenTest('closing returns to where focus last was outside, even when '
        'the card was entered by a click', (tester) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame());
      await _ready(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      rig.other.requestFocus();
      await tester.pump();
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      await tester.tap(_cancel);
      await tester.pump();
      expect(_card, findsNothing);
      expect(rig.other.hasPrimaryFocus, isTrue);
    });

    for (final f6 in [true, false]) {
      spokenTest('on desktop, closing after clicking the card goes back to the '
          'composer${f6 ? ' (F6 first)' : ''}', (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          final rig = await pumpSpokenCard(tester);
          await _arrive(tester, rig, spokenFrame(people: _two));
          await _ready(tester);
          if (f6) {
            await tester.sendKeyEvent(LogicalKeyboardKey.f6);
            await tester.pump();
          }
          await tester.tap(find.byKey(composerKey));
          await tester.pump();
          await tester.enterText(find.byKey(composerKey), 'hello');
          await tester.tap(find.text('Ada'));
          await tester.pump();
          await tester.tap(_cancel);
          await tester.pump();
          expect(_card, findsNothing);
          expect(rig.composer.hasPrimaryFocus, isTrue);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    spokenTest('running out leaves focus alone when it had moved on', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame());
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      rig.other.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(seconds: 70));
      expect(_card, findsNothing);
      expect(rig.other.hasPrimaryFocus, isTrue);
    });

    spokenTest('an error leaves one pair of buttons and focus stays in the '
        'card', (tester) async {
      final rig = await pumpSpokenCard(tester, fail: true);
      await _arrive(tester, rig, spokenFrame());
      await _ready(tester);
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(find.text('Try again'), findsOneWidget);
      expect(_cancel, findsNothing);
      expect(_action, findsNothing);
      expect(rig.composer.hasFocus, isFalse);
      final focused = FocusManager.instance.primaryFocus!;
      expect(
        focused.ancestors.any((n) => n.debugLabel == 'spoken-confirm'),
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_card, findsNothing);
      expect(rig.composer.hasPrimaryFocus, isTrue);
    });

    spokenTest('F6 still reaches the card while an error is up', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester, fail: true);
      await _arrive(tester, rig, spokenFrame());
      await _ready(tester);
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      await tester.tap(_action);
      await tester.pump();
      await tester.pump();
      expect(find.text('Try again'), findsOneWidget);
      rig.composer.requestFocus();
      await tester.pump();
      expect(rig.composer.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      expect(rig.composer.hasFocus, isFalse);
      expect(_inCard(), isTrue);
      await tester.tap(find.text('Close'));
      await tester.pump();
      expect(_card, findsNothing);
    });

    spokenTest('the card never takes focus back by itself when an error '
        'clears', (tester) async {
      final rig = await pumpSpokenCard(tester, fail: true);
      await _arrive(tester, rig, spokenFrame());
      await _ready(tester);
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      await tester.tap(_action);
      await tester.pump();
      await tester.pump();
      expect(find.text('Try again'), findsOneWidget);
      rig.composer.requestFocus();
      await tester.pump();
      rig.container.read(spokenConfirmProvider.notifier).clearChoice();
      await tester.pump();
      await tester.pump();
      expect(_cancel, findsOneWidget);
      expect(rig.composer.hasPrimaryFocus, isTrue);
    });

    spokenTest('Escape closes a card redrawn with an error after F6', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(
        tester,
        fail: true,
        extra: [runningGameProvider.overrideWith(_Game.new)],
      );
      final game = rig.container.read(runningGameProvider.notifier) as _Game;
      await _arrive(tester, rig, spokenFrame());
      await _ready(tester);
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      await tester.tap(_action);
      await tester.pump();
      await tester.pump();
      game.run(GameSize.full);
      await tester.pump();
      game.run(null);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Try again'), findsOneWidget);
      rig.composer.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      expect(_inCard(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(_card, findsNothing);
    });
  });
}

bool _inCard() => FocusManager.instance.primaryFocus!.ancestors.any(
  (n) => n.debugLabel == 'spoken-confirm',
);
