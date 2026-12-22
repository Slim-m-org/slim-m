// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card a spoken kick or timeout opens: nobody chosen, a one second guard,
/// no focus of its own, clocks that run only while it is seen, and one press
/// that calls the ordinary route.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/voice/providers/spoken_confirm.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/spoken_confirm_prompt.dart';
import 'package:slimm_app/src/providers/chrome_cover.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/spoken_confirm_rig.dart';

final _card = find.byKey(SpokenConfirmPrompt.cardKey);
final _action = find.byKey(SpokenConfirmPrompt.actionKey);

const _second = Duration(seconds: 1);

/// The frame fades in; one second also lets the guard pass.
Future<void> _arrive(
  WidgetTester tester,
  SpokenRig rig,
  api.VoiceCommandConfirm frame,
) async {
  rig.send(frame);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _ready(WidgetTester tester) => tester.pump(_second);

class _Game extends RunningGameController {
  @override
  RunningGame? build() => null;

  void run(GameSize size) =>
      state = RunningGame(channelId: 'v1', moduleId: 'g', size: size);
}

void main() {
  spokenTest('a frame for another call is ignored', (tester) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame(channel: 'other'));
    expect(_card, findsNothing);
  });

  spokenTest('one person is listed, nobody is chosen and the action waits', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame());
    expect(_card, findsOneWidget);
    expect(find.text('Eject from this call?'), findsOneWidget);
    expect(find.text('Your microphone heard "kick ada".'), findsOneWidget);
    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('@ada'), findsOneWidget);
    expect(rig.container.read(spokenConfirmProvider).chosen, isNull);
    await _ready(tester);
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    expect(rig.container.read(spokenConfirmProvider).chosen, 'u1');
  });

  spokenTest('a press in the first second does nothing and restarts it', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame());
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump(const Duration(milliseconds: 700));
    expect(rig.container.read(spokenConfirmProvider).chosen, isNull);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    expect(rig.container.read(spokenConfirmProvider).chosen, 'u1');
  });

  spokenTest('the time the app is not focused does not count toward ready', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    await _arrive(tester, rig, spokenFrame());
    await tester.pump(const Duration(seconds: 5));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    expect(rig.container.read(spokenConfirmProvider).chosen, isNull);
    await tester.pump(_second);
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    expect(rig.container.read(spokenConfirmProvider).chosen, 'u1');
  });

  spokenTest('timing out sends only-if-none and the card closes', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(
      tester,
      rig,
      spokenFrame(
        action: api.VoiceCommandAction.timeOut,
        length: const Duration(minutes: 1),
      ),
    );
    expect(find.text('Time out for 1 minute?'), findsOneWidget);
    await _ready(tester);
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    await tester.tap(_action);
    await tester.pump();
    await tester.pump();
    expect(rig.requests.where((r) => r.contains('/timeout')).single, '''
PUT /members/u1/timeout {"duration_seconds":60,"only_if_none":true}''');
    expect(_card, findsNothing);
  });

  spokenTest('ejecting calls the kick route for the chosen row only', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u1', 'Ada', 'ada'), ('u2', 'Aida', 'aida')]),
    );
    await _ready(tester);
    await tester.tap(find.text('Aida'));
    await tester.pump();
    await tester.tap(_action);
    await tester.pump();
    await tester.pump();
    expect(
      rig.requests.where((r) => r.contains('/kick')).single,
      startsWith('POST /channels/v1/voice/participants/u2/kick'),
    );
    expect(_card, findsNothing);
  });

  spokenTest('a failure stays in the card with Try again, and a new command '
      'during it is ignored', (tester) async {
    final rig = await pumpSpokenCard(tester, fail: true);
    await _arrive(tester, rig, spokenFrame());
    await _ready(tester);
    await tester.tap(find.text('Ada Lovelace'));
    await tester.pump();
    await tester.tap(_action);
    await tester.pump();
    await tester.pump();
    expect(find.text('Try again'), findsOneWidget);
    expect(_card, findsOneWidget);
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u2', 'Aida', 'aida')]),
    );
    expect(find.text('Aida'), findsNothing);
    expect(find.text('Ada Lovelace'), findsOneWidget);
  });

  spokenTest('a new command clears the choice, and a repeat changes nothing', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u1', 'Ada', 'ada'), ('u2', 'Aida', 'aida')]),
    );
    await _ready(tester);
    await tester.tap(find.text('Aida'));
    await tester.pump();
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u1', 'Ada', 'ada'), ('u2', 'Aida', 'aida')]),
    );
    expect(rig.container.read(spokenConfirmProvider).chosen, 'u2');
    await _arrive(
      tester,
      rig,
      spokenFrame(people: const [('u2', 'Aida', 'aida'), ('u3', 'Ida', 'ida')]),
    );
    expect(rig.container.read(spokenConfirmProvider).chosen, isNull);
    await _ready(tester);
    await tester.tap(_action, warnIfMissed: false);
    await tester.pump();
    expect(rig.requests, isEmpty);
  });

  spokenTest('the composer keeps its focus and keys; F6 reaches Cancel and '
      'Escape hands focus back', (tester) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame());
    await _ready(tester);
    expect(rig.composer.hasPrimaryFocus, isTrue);
    for (final key in [
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.tab,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.escape,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    expect(rig.requests, isEmpty);
    expect(_card, findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.f6);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'spoken-confirm-cancel',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(_card, findsNothing);
    expect(rig.composer.hasPrimaryFocus, isTrue);
  });

  spokenTest('it runs out after a minute seen, not while away, and at five '
      'minutes whatever else', (tester) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame());
    await tester.pump(const Duration(seconds: 50));
    expect(_card, findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 120));
    expect(_card, findsOneWidget, reason: 'time away is not seen');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(seconds: 12));
    expect(_card, findsNothing);

    await _arrive(tester, rig, spokenFrame(heard: 'again'));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(_card));
    await tester.pump(const Duration(minutes: 3));
    expect(_card, findsOneWidget, reason: 'the pointer is on it');
    await tester.pump(const Duration(minutes: 3));
    expect(_card, findsNothing, reason: 'five minutes is the limit');
  });

  spokenTest('it waits while a game fills the screen or a question is up, '
      'and is drawn afterwards', (tester) async {
    final rig = await pumpSpokenCard(
      tester,
      extra: [runningGameProvider.overrideWith(_Game.new)],
    );
    final game = rig.container.read(runningGameProvider.notifier) as _Game
      ..run(GameSize.full);
    await _arrive(tester, rig, spokenFrame());
    expect(_card, findsNothing);
    await tester.pump(const Duration(seconds: 90));
    game.run(GameSize.small);
    await tester.pump(const Duration(milliseconds: 400));
    expect(_card, findsOneWidget, reason: 'its clock did not run while held');
  });

  spokenTest('the card never covers a running game', (tester) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame());
    expect(_card, findsOneWidget);
    expect(rig.container.read(appChromeCoversPageProvider), isFalse);
  });

  spokenTest('nobody matched shows a notice that goes by itself', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame(people: const [], heard: 'aida'));
    expect(find.text('No one called "aida" in this call.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(find.byKey(SpokenConfirmPrompt.noticeKey), findsNothing);
  });

  spokenTest('the call ending closes it', (tester) async {
    final rig = await pumpSpokenCard(tester);
    await _arrive(tester, rig, spokenFrame());
    rig.container.read(rig.flags.notifier).state = const VoiceFlags();
    await tester.pump();
    expect(_card, findsNothing);
  });

  spokenTest('the card draws the frame names, not the live ones', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(
      tester,
      profiles: {'u1': spokenProfile('u1').copyWithName('Renamed')},
    );
    await _arrive(tester, rig, spokenFrame(was: 'Aida'));
    expect(find.text('Ada Lovelace'), findsOneWidget);
    expect(find.text('Renamed'), findsNothing);
    expect(find.text('Was Aida'), findsOneWidget);
  });

  spokenTest('a person who left the call cannot be ejected but can be timed '
      'out, and one already timed out cannot be timed out again', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(
      tester,
      profiles: {'u1': spokenProfile('u1')},
    );
    await _arrive(tester, rig, spokenFrame());
    expect(find.text('Not in this call now'), findsOneWidget);
    rig.send(
      spokenFrame(
        action: api.VoiceCommandAction.timeOut,
        people: const [('u1', 'Ada Lovelace', 'ada')],
      ),
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Not in this call now'), findsNothing);
    expect(find.text('Already timed out'), findsNothing);
  });

  spokenTest('a person already timed out is disabled for a timeout', (
    tester,
  ) async {
    final rig = await pumpSpokenCard(
      tester,
      profiles: {'u1': spokenProfile('u1', timedOutUntil: 4102444800000)},
    );
    await _arrive(
      tester,
      rig,
      spokenFrame(action: api.VoiceCommandAction.timeOut),
    );
    expect(find.text('Already timed out'), findsOneWidget);
  });

  spokenTest('while reconnecting the eject row stays enabled', (tester) async {
    final rig = await pumpSpokenCard(
      tester,
      profiles: {'u1': spokenProfile('u1')},
      flags: const VoiceFlags(
        channelId: 'v1',
        state: VoiceSessionState.connecting,
      ),
    );
    await _arrive(tester, rig, spokenFrame());
    expect(find.text('Not in this call now'), findsNothing);
  });
}

extension on api.UserProfile {
  api.UserProfile copyWithName(String name) => api.UserProfile(
    id: id,
    username: username,
    displayName: name,
    createdAt: createdAt,
  );
}
