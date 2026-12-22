// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What keeps the spoken kick and timeout card from acting on the wrong person
/// or at the wrong moment, and where keyboard focus goes while it is up.
library;

import 'dart:ui' show CheckedState;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/member_moderation_gates.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/voice/providers/spoken_confirm.dart';
import 'package:slimm_app/src/features/voice/widgets/spoken_confirm_prompt.dart';
import 'package:slimm_app/src/features/voice/widgets/spoken_confirm_row.dart';

import '../../support/spoken_confirm_rig.dart';

final _card = find.byKey(SpokenConfirmPrompt.cardKey);
final _action = find.byKey(SpokenConfirmPrompt.actionKey);
final _cancel = find.byKey(SpokenConfirmPrompt.cancelKey);

const _two = [('u1', 'Ada', 'ada'), ('u2', 'Aida', 'aida')];
const _other = [('u2', 'Aida', 'aida'), ('u3', 'Ida', 'ida')];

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

String? _chosen(SpokenRig rig) =>
    rig.container.read(spokenConfirmProvider).chosen;

class _Game extends RunningGameController {
  @override
  RunningGame? build() => null;

  void run(GameSize? size) => state = size == null
      ? null
      : RunningGame(channelId: 'v1', moduleId: 'g', size: size);
}

MemberModerationGates _gates({
  bool inCall = true,
  bool outranked = false,
  bool canTimeOut = true,
  bool canEject = true,
}) => MemberModerationGates(
  isSelf: false,
  inCallTogether: inCall,
  voiceChannelId: 'v1',
  outranked: outranked,
  canTimeOut: canTimeOut,
  canRename: canTimeOut,
  canOfferTimeoutChips: canTimeOut,
  canRemove: false,
  canManageRoles: false,
  canIssueReset: false,
  canEject: canEject,
);

void main() {
  group('who can be acted on', () {
    final profile = spokenProfile('u1');
    String? block(
      MemberModerationGates gates, {
      api.VoiceCommandAction action = api.VoiceCommandAction.eject,
      bool connected = true,
      api.UserProfile? who,
    }) => spokenRowBlock(
      gates,
      profile: who ?? profile,
      action: action,
      connected: connected,
    );

    test('an eject needs the person in the call and the right to kick', () {
      expect(block(_gates()), isNull);
      expect(block(_gates(inCall: false)), 'Not in this call now');
      expect(block(_gates(canEject: false)), 'You cannot act on them');
    });

    test('a timeout needs the right and no timeout already running', () {
      const timeOut = api.VoiceCommandAction.timeOut;
      expect(block(_gates(), action: timeOut), isNull);
      expect(
        block(_gates(canTimeOut: false), action: timeOut),
        'You cannot act on them',
      );
      expect(
        block(
          _gates(),
          action: timeOut,
          who: spokenProfile('u1', timedOutUntil: 4102444800000),
        ),
        'Already timed out',
      );
    });

    test('someone who outranks the speaker is blocked while reconnecting', () {
      expect(
        block(_gates(outranked: true), connected: false),
        'You cannot act on them',
      );
      expect(block(_gates(), connected: false), isNull);
    });
  });

  group('the one second guard', () {
    spokenTest('a prompt that replaces a ready one takes no press at once', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame(people: _two));
      await _ready(tester);
      await _arrive(tester, rig, spokenFrame(people: _other));
      await tester.tap(find.text('Ida'));
      await tester.pump();
      expect(_chosen(rig), isNull);
    });

    spokenTest('a press inside the second restarts it, so a second press '
        'soon after still counts for nothing', (tester) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame());
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      expect(_chosen(rig), isNull);
      await tester.pump(const Duration(milliseconds: 1100));
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      expect(_chosen(rig), 'u1');
    });
  });

  group('a row that cannot be acted on', () {
    final profiles = StateProvider<Set<String>>((ref) => {});

    List<Override> timedOut() => [
      userProfileProvider.overrideWith(
        (ref, id) async => spokenProfile(
          id,
          timedOutUntil: ref.watch(profiles).contains(id)
              ? 4102444800000
              : null,
        ),
      ),
    ];

    spokenTest('a chosen row that turns disabled clears the choice and the '
        'action', (tester) async {
      final rig = await pumpSpokenCard(tester, extra: timedOut());
      await _arrive(
        tester,
        rig,
        spokenFrame(action: api.VoiceCommandAction.timeOut, people: _two),
      );
      await _ready(tester);
      await tester.tap(find.text('Ada'));
      await tester.pump();
      expect(_chosen(rig), 'u1');
      rig.container.read(profiles.notifier).state = {'u1'};
      await tester.pump();
      await tester.pump();
      expect(_chosen(rig), isNull);
      await tester.tap(_action, warnIfMissed: false);
      await tester.pump();
      expect(rig.requests, isEmpty);
    });

    spokenTest('a tap on a disabled row chooses nobody', (tester) async {
      final rig = await pumpSpokenCard(
        tester,
        extra: timedOut(),
        profiles: {'u1': spokenProfile('u1', timedOutUntil: 4102444800000)},
      );
      rig.container.read(profiles.notifier).state = {'u1'};
      final seen = <String?>[];
      rig.container.listen(
        spokenConfirmProvider.select((s) => s.chosen),
        (_, next) => seen.add(next),
      );
      await _arrive(
        tester,
        rig,
        spokenFrame(action: api.VoiceCommandAction.timeOut, people: _two),
      );
      await _ready(tester);
      await tester.tap(find.text('Ada'));
      await tester.pump();
      expect(seen, isEmpty, reason: 'not even for a moment');
    });

    spokenTest('a chosen row scrolled out of a small window still clears', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(
        tester,
        size: const Size(640, 360),
        extra: timedOut(),
      );
      await _arrive(
        tester,
        rig,
        spokenFrame(
          action: api.VoiceCommandAction.timeOut,
          people: const [
            ('u1', 'Ada', 'ada'),
            ('u2', 'Bea', 'bea'),
            ('u3', 'Cal', 'cal'),
            ('u4', 'Dan', 'dan'),
            ('u5', 'Eve', 'eve'),
          ],
        ),
      );
      await _ready(tester);
      await tester.tap(find.text('Ada'));
      await tester.pump();
      await tester.drag(find.text('Eve'), const Offset(0, -600));
      await tester.pump();
      rig.container.read(profiles.notifier).state = {'u1'};
      await tester.pump();
      await tester.pump();
      expect(_chosen(rig), isNull);
    });
  });

  group('how long it stays', () {
    spokenTest('an error does not run the seen clock', (tester) async {
      final rig = await pumpSpokenCard(tester, fail: true);
      await _arrive(tester, rig, spokenFrame());
      await _ready(tester);
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      await tester.tap(_action);
      await tester.pump();
      await tester.pump();
      expect(find.text('Try again'), findsOneWidget);
      await tester.pump(const Duration(seconds: 90));
      expect(_card, findsOneWidget, reason: 'an error waits to be read');
    });

    spokenTest('a screen reader keeps a prompt with people on it', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester, accessible: true);
      await _arrive(tester, rig, spokenFrame());
      await tester.pump(const Duration(seconds: 120));
      expect(_card, findsOneWidget);
    });

    spokenTest('a notice that arrived while held is not shown afterwards', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(
        tester,
        extra: [runningGameProvider.overrideWith(_Game.new)],
      );
      final game = rig.container.read(runningGameProvider.notifier) as _Game
        ..run(GameSize.full);
      await _arrive(tester, rig, spokenFrame(people: const [], heard: 'zed'));
      game.run(null);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(SpokenConfirmPrompt.noticeKey), findsNothing);
    });

    spokenTest('a notice does not replace a prompt that is open', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame());
      await _arrive(tester, rig, spokenFrame(people: const [], heard: 'zed'));
      expect(find.byKey(SpokenConfirmPrompt.noticeKey), findsNothing);
      expect(find.text('Ada Lovelace'), findsOneWidget);
    });
  });

  group('what it shows and says', () {
    spokenTest('the more line shows only when the server says more match', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame());
      expect(find.textContaining('More people match'), findsNothing);
      await _arrive(tester, rig, spokenFrame(people: _two, more: true));
      expect(find.textContaining('More people match'), findsOneWidget);
    });

    spokenTest('a row says it is checked, the action names the person and '
        'the title is announced', (tester) async {
      final handle = tester.ensureSemantics();
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame(people: _two));
      await _ready(tester);
      await tester.tap(find.text('Aida'));
      await tester.pump();
      final row = tester.getSemantics(find.text('Aida')).getSemanticsData();
      expect(row.flagsCollection.isChecked, CheckedState.isTrue);
      final other = tester.getSemantics(find.text('Ada')).getSemanticsData();
      expect(other.flagsCollection.isChecked, CheckedState.isFalse);
      expect(find.bySemanticsLabel('Eject Aida, @aida'), findsOneWidget);
      final title = tester
          .getSemantics(find.text('Eject from this call?'))
          .getSemanticsData();
      expect(title.flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });

    spokenTest('the notice is announced', (tester) async {
      final handle = tester.ensureSemantics();
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame(people: const [], heard: 'zed'));
      final data = tester
          .getSemantics(find.byKey(SpokenConfirmPrompt.noticeKey))
          .getSemanticsData();
      expect(data.flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });

    spokenTest('the F6 hint shows with a keyboard and not on a phone', (
      tester,
    ) async {
      final rig = await pumpSpokenCard(tester);
      await _arrive(tester, rig, spokenFrame());
      expect(find.text('F6 to answer'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      final phone = await pumpSpokenCard(tester, size: const Size(390, 844));
      await _arrive(tester, phone, spokenFrame());
      expect(find.text('F6 to answer'), findsNothing);
    });

    spokenTest('the card stays above the on-screen keyboard', (tester) async {
      final rig = await pumpSpokenCard(
        tester,
        size: const Size(640, 360),
        keyboard: 200,
      );
      await _arrive(
        tester,
        rig,
        spokenFrame(
          people: const [
            ('u1', 'Ada', 'ada'),
            ('u2', 'Bea', 'bea'),
            ('u3', 'Cal', 'cal'),
            ('u4', 'Dan', 'dan'),
          ],
        ),
      );
      expect(tester.getBottomLeft(_card).dy, lessThanOrEqualTo(160));
    });

    spokenTest('a timeout refetches the rosters', (tester) async {
      var fetched = 0;
      final rig = await pumpSpokenCard(
        tester,
        extra: [
          membersProvider.overrideWith((ref) async {
            fetched++;
            return const <api.UserProfile>[];
          }),
        ],
      );
      final hold = rig.container.listen(membersProvider, (_, _) {});
      await tester.pump();
      expect(fetched, 1);
      await _arrive(
        tester,
        rig,
        spokenFrame(action: api.VoiceCommandAction.timeOut),
      );
      await _ready(tester);
      await tester.tap(find.text('Ada Lovelace'));
      await tester.pump();
      await tester.tap(_action);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(fetched, 2);
      hold.close();
    });
  });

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
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      expect(rig.composer.hasFocus, isFalse);
      await tester.tap(find.text('Close'));
      await tester.pump();
      expect(_card, findsNothing);
    });
  });
}
