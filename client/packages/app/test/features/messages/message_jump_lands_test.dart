// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A search hit ends lit and in the middle of the list, whatever the rows
/// around it are made of, and stays there while pictures load.
///
/// Reported as "trying to jump to a message jumps to wrong place", for a
/// message with more newer ones than the live window ever holds.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/providers/message_jump.dart';

import '../../channel_history_harness.dart';
import 'far_jump_rig.dart';

const _wayBack = ValueKey('jump-to-latest-visible');

/// Forty short messages, then forty long ones, and so on.
const _uneven = FarChannel(linesOf: _unevenLines);
int _unevenLines(int seq) => (seq ~/ 40).isEven ? 1 : 7;

const _slowToFind = FarChannel(
  linesOf: _unevenLines,
  findDelay: Duration(seconds: 1),
);

/// A channel whose newest hundred messages are shorter than all before them.
const _shortLately = FarChannel(linesOf: _shortLatelyLines);
int _shortLatelyLines(int seq) => seq > farNewest - 100 ? 1 : 5;

/// Too old for the live window, so the app shows the hundred rows around it.
const _old = 600;
const _older = 260;

/// Near enough for the live window to be widened down to it.
const _recent = 1500;

/// Longer than the flash, after which nothing holds the row in place.
const _flash = Duration(seconds: 4);

const _latePictures = FarChannel(
  linesOf: _oneLine,
  isPicture: _rightAboveOld,
  pictureDelay: Duration(seconds: 5),
);
int _oneLine(int _) => 1;
bool _rightAboveOld(int seq) => seq == _old - 1 || seq == _old - 2;

/// Long enough for a jump to start looking, shorter than [_slowToFind] takes to answer.
const _opening = Duration(milliseconds: 100);
final _isSeeking = isA<MessageJumpSeeking>();

/// A channel left again after a hit so old that its live window filled up on the way.
Future<HistoryHarness> _leftAfterOldHit(WidgetTester tester) async {
  final harness = await openFarChannel(tester, _slowToFind);
  await jumpTo(tester, harness, _old);
  await runFrames(tester, _flash);
  await tester.pumpWidget(const SizedBox.shrink());
  await runFrames(tester, _opening);
  return harness;
}

void main() {
  farJumpTest('a hit too old for the live window lands', (tester) async {
    final harness = await openFarChannel(tester, _uneven);
    await jumpTo(tester, harness, _old);
    await expectLanded(tester, _old);
    await runFrames(tester, _flash);
  });

  farJumpTest('it lands when the newest messages are shorter than the old', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _shortLately);
    await jumpTo(tester, harness, _old);
    await expectLanded(tester, _old);
    await runFrames(tester, _flash);
  });

  farJumpTest('a second hit, opened from the first one, lands too', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _uneven);
    await jumpTo(tester, harness, _old);
    await runFrames(tester, _flash);
    await jumpTo(tester, harness, _older);
    await expectLanded(tester, _older);
    await runFrames(tester, _flash);
  });

  farJumpTest('a hit the live window reaches lands', (tester) async {
    final harness = await openFarChannel(tester, _uneven);
    await jumpTo(tester, harness, _recent);
    await expectLanded(tester, _recent);
    await runFrames(tester, _flash);
  });

  farJumpTest('pictures that load after the flash leave the hit in place', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _latePictures);
    await jumpTo(tester, harness, _old);
    await expectLanded(tester, _old);
    await runFrames(tester, const Duration(seconds: 7));
    expect(fromMiddle(tester, _old)?.abs(), lessThan(40));
  });

  farJumpTest('scrolling to the hit long after the jump is not taken over', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _shortLately);
    await jumpTo(tester, harness, _recent);
    await runFrames(tester, const Duration(seconds: 10));
    await scrollUntilBuilt(tester, find.byKey(const ValueKey('m$_recent')));
    final before = fromMiddle(tester, _recent)!;
    await runFrames(tester, const Duration(seconds: 1));
    expect(fromMiddle(tester, _recent), closeTo(before, 2));
    await runFrames(tester, _flash);
  });

  farJumpTest('a hit found before its channel is on screen lands', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _uneven);
    await tester.pumpWidget(const SizedBox.shrink());
    await jumpTo(tester, harness, _old);
    await showFarChannel(tester, harness);
    await expectLanded(tester, _old);
    await runFrames(tester, _flash);
  });

  farJumpTest('a second hit, looked for while its channel opens, lands', (
    tester,
  ) async {
    final harness = await _leftAfterOldHit(tester);
    startJump(harness, _older);
    await runFrames(tester, _opening);
    expect(harness.container.read(messageJumpProvider), _isSeeking);
    await showFarChannel(tester, harness);
    await runFrames(tester, const Duration(seconds: 1));
    await expectLanded(tester, _older);
    await runFrames(tester, const Duration(seconds: 6));
    expect(fromMiddle(tester, _older)?.abs(), lessThan(40));
    expect(find.textContaining('Could not'), findsNothing);
  });

  farJumpTest('a window left behind stays gone when the next hit is missing', (
    tester,
  ) async {
    final harness = await _leftAfterOldHit(tester);
    startJump(harness, farNewest + 1);
    await runFrames(tester, _opening);
    await showFarChannel(tester, harness);
    await runFrames(tester, const Duration(milliseconds: 300));
    expect(harness.container.read(messageJumpProvider), _isSeeking);
    expect(fromMiddle(tester, farNewest), isNotNull);
    await runFrames(tester, const Duration(seconds: 2));
    expect(find.textContaining('Could not find that message'), findsOneWidget);
    expect(fromMiddle(tester, farNewest), isNotNull);
  });

  farJumpTest('going back to the present ends a jump still looking', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _slowToFind);
    await jumpTo(tester, harness, _old);
    await runFrames(tester, _flash);
    startJump(harness, _older);
    await runFrames(tester, _opening);
    expect(harness.container.read(messageJumpProvider), _isSeeking);
    await tester.tap(find.text('Jump to present'));
    await runFrames(tester, const Duration(seconds: 2));
    expect(harness.container.read(messageJumpProvider), isA<MessageJumpIdle>());
    expect(fromMiddle(tester, farNewest), isNotNull);
  });

  farJumpTest('a first hit far back offers the way back at once', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _uneven);
    await jumpTo(tester, harness, _recent);
    await expectLanded(tester, _recent);
    expect(find.byKey(_wayBack), findsOneWidget);
    await runFrames(tester, _flash);
    expect(find.byKey(_wayBack), findsOneWidget);
    await tester.tap(find.byKey(const Key('jump-to-latest-tap-target')));
    await runFrames(tester, const Duration(seconds: 1));
    expect(fromMiddle(tester, farNewest), isNotNull);
    expect(find.byKey(_wayBack), findsNothing);
  });

  farJumpTest('no way back is left over after Jump to present', (tester) async {
    final harness = await openFarChannel(tester, _uneven);
    await jumpTo(tester, harness, _old);
    await runFrames(tester, _flash);
    await tester.tap(find.text('Jump to present'));
    await runFrames(tester, const Duration(seconds: 1));
    expect(fromMiddle(tester, farNewest), isNotNull);
    expect(find.byKey(_wayBack), findsNothing);
  });

  farJumpTest('a hit near the newest message takes the way back away', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _uneven);
    final arrow = find.byKey(_wayBack);
    transcriptScroll(tester).jumpTo(900);
    await runFrames(tester, const Duration(milliseconds: 300));
    transcriptScroll(tester).jumpTo(700);
    await runFrames(tester, const Duration(milliseconds: 300));
    expect(arrow, findsOneWidget);
    await jumpTo(tester, harness, farNewest - 1);
    await runFrames(tester, const Duration(seconds: 1));
    expect(transcriptScroll(tester).offset, 0);
    expect(arrow, findsNothing);
    await runFrames(tester, _flash);
  });

  farJumpTest('a hit from somebody the reader blocked is explained', (
    tester,
  ) async {
    final harness = await openFarChannel(
      tester,
      _uneven,
      blockedUserIds: const ['ann'],
    );
    startJump(harness, _old);
    await runFrames(tester, const Duration(seconds: 2));
    expect(find.textContaining('because you blocked'), findsOneWidget);
    expect(fromMiddle(tester, _old), isNull);
  });

  farJumpTest('leaving while the message is still looked for ends the jump', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _slowToFind);
    MessageJumpState state() => harness.container.read(messageJumpProvider);
    startJump(harness, _old);
    await runFrames(tester, const Duration(milliseconds: 100));
    expect(state(), isA<MessageJumpSeeking>());
    await tester.pumpWidget(const SizedBox.shrink());
    await runFrames(tester, const Duration(seconds: 2));
    expect(state(), isA<MessageJumpIdle>());
  });

  farJumpTest('leaving the channel during the flash ends the jump', (
    tester,
  ) async {
    final harness = await openFarChannel(tester, _uneven);
    await jumpTo(tester, harness, _old);
    await expectLanded(tester, _old);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(harness.container.read(messageJumpProvider), isA<MessageJumpIdle>());
  });
}
