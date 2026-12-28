// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rules of `ListCheck` by themselves, to the second: one app, and what one other person says.
library;

import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:slimm_call_keys/src/call_card.dart';
import 'package:slimm_call_keys/src/list_check.dart';
import 'package:test/test.dart';

List<Uint8List> _ids(List<int> all) => [
  for (final n in all) Uint8List(32)..[0] = n,
];

class _Two {
  _Two(this._async);

  final FakeAsync _async;
  final _other = hexOf(_ids([2]).single);
  var _here = [1, 2, 3];
  int _order = 0;

  late final check = ListCheck(
    ListCheckHost(
      cardIds: () => _ids(_here),
      isComplete: () => true,
      read: () async => true,
      tell: (_) {},
      onChange: () {},
    ),
  );

  bool get isShown => check.disagreeing.isNotEmpty;

  void isHere(List<int> all) {
    _here = all;
    check.changed();
  }

  void says(List<int> all) => _sends(all, ++_order);

  /// The very first message comes once more.
  void isRepeated(List<int> first) => _sends(first, 1);

  void _sends(List<int> all, int order) =>
      check.heard(_other, callListHash(_ids(all)), order);

  void isTakenOut() => check.gone(_other);

  void pass(int seconds) => _async.elapse(Duration(seconds: seconds));

  /// The second in which it is shown first, if within [seconds].
  int? shownWithin(int seconds) {
    for (var second = 1; second <= seconds; second++) {
      pass(1);
      if (isShown) return second;
    }
    return null;
  }
}

void main() {
  void rule(String name, void Function(_Two two) run) => test(
    name,
    () => fakeAsync((async) {
      final two = _Two(async);
      run(two);
      two.check.dispose();
      expect(async.pendingTimers, isEmpty);
    }),
  );

  rule('what is said again after ten seconds is shown', (two) {
    two.says([1, 2, 4]);
    two.pass(7);
    two.says([1, 2, 4]);
    two.pass(2);
    expect(two.isShown, isFalse);
    expect(two.shownWithin(4), isNotNull);
  });

  rule('an older message does not take it back', (two) {
    two.says([1, 2, 3]);
    two.pass(1);
    two.says([1, 2, 4]);
    two.pass(8);
    two.says([1, 2, 4]);
    expect(two.shownWithin(5), isNotNull);
    two.isRepeated([1, 2, 3]);
    two.pass(20);
    expect(two.isShown, isTrue);
  });

  rule('it goes after ten seconds of agreement, not after an instant', (two) {
    two.says([1, 2, 4]);
    two.pass(8);
    two.says([1, 2, 4]);
    expect(two.shownWithin(5), isNotNull);
    two.says([1, 2, 3]);
    two.pass(9);
    expect(two.isShown, isTrue);
    two.pass(2);
    expect(two.isShown, isFalse);
  });

  rule('what was said before this app\'s own list changed does not count', (
    two,
  ) {
    two.says([1, 2, 4]);
    two.pass(1);
    two.isHere([1, 2, 3, 4]);
    two.pass(6);
    two.says([1, 2, 4]);
    two.pass(1);
    two.isHere([1, 2, 3, 4, 5]);
    expect(two.shownWithin(20), isNull);
  });

  rule('a list this app had is shown after a minute', (two) {
    two.says([1, 2, 3]);
    two.isHere([1, 2]);
    expect(two.shownWithin(100), inInclusiveRange(59, 61));
  });

  rule('another list each time is still a difference', (two) {
    two.says([1, 2, 3]);
    int? shownAt;
    for (var turn = 0; turn < 6; turn++) {
      two.says([1, 2, 3, 10 + turn]);
      final second = two.shownWithin(12);
      if (second != null) shownAt ??= turn * 12 + second;
    }
    expect(shownAt, inInclusiveRange(59, 61));
  });

  rule('agreeing for an instant does not start the time again', (two) {
    var isEverShown = false;
    for (var turn = 0; turn < 4; turn++) {
      two.says([1, 2, 3, 4]);
      isEverShown |= two.shownWithin(20) != null;
      two.says([1, 2, 3]);
    }
    expect(isEverShown, isTrue);
  });

  rule('neither does being taken out for an instant', (two) {
    var isEverShown = false;
    for (var turn = 0; turn < 4; turn++) {
      two.says([1, 2, 3, 4]);
      isEverShown |= two.shownWithin(20) != null;
      two.isTakenOut();
    }
    expect(isEverShown, isTrue);
  });

  rule('an old message of somebody who was taken out says nothing', (two) {
    two.says([1, 2]);
    two.isHere([1, 2]);
    two.says([1, 2]);
    two.isTakenOut();
    two.isHere([1, 2, 3]);
    two.isRepeated([1, 2]);
    expect(two.shownWithin(100), isNull);
  });

  rule('people who stay too shortly to be named add up', (two) {
    two.says([1, 2, 3]);
    int? shownAt;
    for (var turn = 0; turn < 15; turn++) {
      two.isHere([1, 2, 3, 10 + turn]);
      final second = two.shownWithin(9);
      if (second != null) shownAt ??= turn * 10 + second;
      two.isHere([1, 2, 3]);
      two.pass(1);
    }
    expect(shownAt, inInclusiveRange(95, 105));
  });

  rule('but not over a longer time', (two) {
    two.says([1, 2, 3]);
    for (var turn = 0; turn < 20; turn++) {
      two.isHere([1, 2, 3, 10 + turn]);
      expect(two.shownWithin(9), isNull, reason: 'turn $turn');
      two.isHere([1, 2, 3]);
      two.pass(40);
    }
  });

  rule('nor do lists that somebody is early with now and then', (two) {
    for (var turn = 0; turn < 15; turn++) {
      two.says([1, 2, 3, 10 + turn]);
      expect(two.shownWithin(9), isNull, reason: 'turn $turn');
      two.says([1, 2, 3]);
      two.pass(100);
    }
  });

  rule('whoever is still there has the free seconds', (two) {
    two.says([1, 2, 3]);
    for (var turn = 0; turn < 5; turn++) {
      two.isHere([1, 2, 3, 10 + turn]);
      two.pass(8);
      two.isHere([1, 2, 3]);
      two.pass(2);
    }
    two.isHere([1, 2, 3, 20]);
    expect(two.shownWithin(54), isNull);
  });

  rule('and many at the same time count as one', (two) {
    two.says([1, 2, 3]);
    for (var turn = 0; turn < 5; turn++) {
      two.isHere([1, 2, 3, for (var n = 10; n < 30; n++) 20 * turn + n]);
      expect(two.shownWithin(9), isNull, reason: 'turn $turn');
      two.isHere([1, 2, 3]);
      two.pass(1);
    }
  });

  rule('whoever is slow each time somebody joins makes no difference', (two) {
    final here = [1, 2, 3];
    for (var n = 10; n < 18; n++) {
      two.isHere([...here..add(n)]);
      expect(two.shownWithin(14), isNull, reason: '$n joined');
      two.says(here);
      two.pass(1);
    }
  });

  rule('whoever is faster each time makes none either', (two) {
    for (var turn = 0; turn < 8; turn++) {
      two.says([1, 2, 3, 4]);
      expect(two.shownWithin(14), isNull, reason: 'turn $turn');
      two.isHere([1, 2, 3, 4]);
      two.pass(61);
      two.isHere([1, 2, 3]);
      two.says([1, 2, 3]);
      two.pass(61);
    }
  });
}
