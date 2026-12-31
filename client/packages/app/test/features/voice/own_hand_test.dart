// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// This device's own hand: taking its place back after a dropped connection, and going down once
/// its owner has been talking.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/own_hand.dart';

import 'raised_hand_rig.dart';

const _second = Duration(seconds: 1);

void _scripted(
  String name,
  void Function(HandRig rig, OwnHandController hand, FakeAsync time) body,
) => test(name, () {
  fakeAsync((time) {
    final rig = HandRig();
    final container = ProviderContainer(overrides: rig.overrides);
    container.listen(ownHandProvider, (_, _) {});
    body(rig, container.read(ownHandProvider.notifier), time);
    container.dispose();
    time.flushTimers();
  });
});

void _raise(HandRig rig, OwnHandController hand, FakeAsync time) {
  hand.set(handCall, raised: true);
  time.flushMicrotasks();
  expect(rig.mine, isNotNull);
}

void main() {
  group('a dropped connection', () {
    _scripted('that comes back raises the hand again', (rig, hand, time) {
      _raise(rig, hand, time);
      rig.voice.show(HandRig.call(mine: rig.mine, rejoining: true));
      time.elapse(_second * 20);
      rig.voice.show(HandRig.call());
      time.flushMicrotasks();
      expect(rig.sent, [true, true]);
      expect(rig.mine, isNotNull);
    });

    _scripted('rebuilt without leaving the call does too', (rig, hand, time) {
      _raise(rig, hand, time);
      rig.restarting.value = true;
      rig.voice.show(HandRig.call());
      time.elapse(_second);
      rig.restarting.value = false;
      time.flushMicrotasks();
      expect(rig.sent, [true, true]);
    });

    _scripted('is tried once more when the server is not ready for it', (
      rig,
      hand,
      time,
    ) {
      _raise(rig, hand, time);
      rig.voice.show(HandRig.call(mine: rig.mine, rejoining: true));
      rig.refusals.add((409, 'join the call to raise a hand'));
      rig.voice.show(HandRig.call());
      time.elapse(kHandRetryAfter);
      expect(rig.sent, [true, true, true]);
      expect(rig.mine, isNotNull);
      expect(hand.state.failure, isNull);
    });
  });

  _scripted('a hand up in a Space that switched hands off is let go quietly', (
    rig,
    hand,
    time,
  ) {
    _raise(rig, hand, time);
    rig.voice.show(HandRig.call(mine: rig.mine, rejoining: true));
    rig.refusals.add((403, 'raised hands are switched off in this Space'));
    rig.refusalCode = 'raised_hands_off';
    rig.voice.show(HandRig.call());
    time.elapse(_second * 10);
    expect(rig.sent, [true, true], reason: 'asked once, not again');
    expect(hand.state.failure, isNull);
  });

  _scripted('a hand somebody else lowered stays down after a reconnect', (
    rig,
    hand,
    time,
  ) {
    _raise(rig, hand, time);
    rig.voice.show(HandRig.call());
    time.elapse(kHandLostAfter);
    rig.voice.show(HandRig.call(rejoining: true));
    rig.voice.show(HandRig.call());
    time.elapse(_second * 5);
    expect(rig.sent, [true]);
  });

  _scripted('leaving forgets the hand', (rig, hand, time) {
    _raise(rig, hand, time);
    rig.voice.hangUp();
    rig.voice.show(HandRig.call());
    time.elapse(_second * 5);
    expect(rig.sent, [true]);
  });

  _scripted('one word before the connection drops is not ten seconds of talk', (
    rig,
    hand,
    time,
  ) {
    _raise(rig, hand, time);
    rig.speak(true);
    time.elapse(_second);
    // As a restarted connection shows it: a new participant without the attribute, silent.
    rig.voice.show(HandRig.call(rejoining: true));
    time.elapse(_second * 20);
    expect(hand.state.lowering, isFalse);
    expect(rig.sent, [true], reason: 'nobody spoke for ten seconds');
    rig.voice.show(HandRig.call());
    time.flushMicrotasks();
    expect(rig.sent, [true, true], reason: 'the place is taken back');
  });

  _scripted('talking to the room with the mic muted lowers nothing', (
    rig,
    hand,
    time,
  ) {
    _raise(rig, hand, time);
    // A screen shared with sound: its open track reads as speaking while the mic is muted.
    rig.speak(true, micOpen: false);
    time.elapse(kHandAnsweredAfter + kHandKeepOffered);
    expect(rig.sent, [true], reason: 'nobody in the call heard a word');
  });

  group('talking', () {
    _scripted('for ten seconds offers to keep it, then lowers it', (
      rig,
      hand,
      time,
    ) {
      _raise(rig, hand, time);
      rig.speak(true);
      time.elapse(kHandAnsweredAfter - _second);
      expect(hand.state.lowering, isFalse);
      time.elapse(_second);
      expect(hand.state.lowering, isTrue);
      expect(rig.mine, isNotNull);
      time.elapse(kHandKeepOffered);
      expect(rig.sent, [true, false]);
      expect(rig.mine, isNull);
      expect(hand.state.lowering, isFalse);
    });

    _scripted('goes on through a breath but not through a real stop', (
      rig,
      hand,
      time,
    ) {
      _raise(rig, hand, time);
      rig.speak(true);
      time.elapse(_second * 4);
      rig.speak(false);
      time.elapse(_second);
      rig.speak(true);
      time.elapse(_second);
      rig.speak(false);
      time.elapse(_second * 3);
      rig.speak(true);
      time.elapse(_second * 9);
      expect(hand.state.lowering, isFalse, reason: 'the count began again');
      time.elapse(_second);
      expect(hand.state.lowering, isTrue);
    });

    _scripted('leaves a hand alone that its owner keeps up', (rig, hand, time) {
      _raise(rig, hand, time);
      rig.speak(true);
      time.elapse(kHandAnsweredAfter);
      hand.keepUp();
      time.elapse(_second * 60);
      expect(rig.sent, [true]);
      expect(hand.state.lowering, isFalse);
    });

    _scripted('with the hand down does nothing', (rig, hand, time) {
      rig.speak(true);
      time.elapse(_second * 60);
      expect(rig.sent, isEmpty);
    });
  });

  _scripted('push to talk counts while the key is held', (rig, hand, time) {
    _raise(rig, hand, time);
    rig.speak(true, micOpen: false);
    time.elapse(_second * 20);
    expect(hand.state.lowering, isFalse);
    rig.speak(true);
    time.elapse(kHandAnsweredAfter);
    expect(hand.state.lowering, isTrue);
  });

  _scripted('a drop while the hand is on its way down keeps it up', (
    rig,
    hand,
    time,
  ) {
    _raise(rig, hand, time);
    rig.speak(true);
    time.elapse(kHandAnsweredAfter + _second);
    expect(hand.state.lowering, isTrue);
    rig.voice.show(HandRig.call(mine: rig.mine, rejoining: true));
    expect(hand.state.lowering, isFalse);
    time.elapse(_second * 20);
    expect(rig.sent, [true]);
  });

  _scripted('a refusal that comes after the call was left is not shown', (
    rig,
    hand,
    time,
  ) {
    rig.refusals.add((409, 'join the call to raise a hand'));
    hand.set(handCall, raised: true);
    rig.voice.show(HandRig.call(channelId: 'c2'));
    time.flushMicrotasks();
    expect(hand.state.failure, isNull);
  });

  _scripted('a refused press is not said again in the next call', (
    rig,
    hand,
    time,
  ) {
    rig.refusals.add((409, 'join the call to raise a hand'));
    hand.set(handCall, raised: true);
    time.flushMicrotasks();
    expect(hand.state.failure, isNotNull);
    rig.voice.hangUp();
    time.elapse(_second);
    rig.voice.show(HandRig.call(channelId: 'c2'));
    time.elapse(_second);
    expect(hand.state.failure, isNull);
  });

  _scripted('a refused press says why until it is closed', (rig, hand, time) {
    rig.refusals.add((409, 'join the call to raise a hand'));
    hand.set(handCall, raised: true);
    time.flushMicrotasks();
    expect(
      hand.state.failure,
      'Could not raise your hand. Join the call to raise a hand.',
    );
    hand.dismissFailure();
    expect(hand.state.failure, isNull);
  });
}
