// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// When a join that waits for its server is still made, and when it is left to the person.
library;

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/join_when_back.dart';

void main() {
  late bool back;
  late bool seen;
  late int givenUp;
  late List<DateTime> joins;
  late JoinWhenBack wait;

  setUp(() {
    back = false;
    seen = true;
    givenUp = 0;
    joins = [];
    wait = JoinWhenBack(
      isBack: () async => back,
      isLookedAt: () => seen,
      onGivenUp: () => givenUp++,
    );
  });

  void hold({DateTime? until}) =>
      wait.set(JoinHold.serverAway, join: joins.add, until: until);

  test('a server that answers gets the join', () {
    fakeAsync((async) {
      hold();
      async.elapse(const Duration(seconds: 30));
      expect(joins, isEmpty);
      back = true;
      async.elapse(const Duration(seconds: 17));
      expect(joins, hasLength(1));
      expect(wait.waiting, isFalse);
    });
  });

  test('a page nobody looks at any more does not join', () {
    fakeAsync((async) {
      hold();
      seen = false;
      back = true;
      async.elapse(const Duration(minutes: 5));
      expect(joins, isEmpty);
      expect(givenUp, 1);
      expect(wait.message, JoinHold.serverAway.message);
    });
  });

  test('a computer that slept for hours does not join when it wakes', () {
    fakeAsync((async) {
      var slept = Duration.zero;
      final start = DateTime(2026);
      withClock(Clock(() => start.add(async.elapsed + slept)), () {
        hold();
        async.elapse(const Duration(seconds: 1));
        slept = const Duration(hours: 3);
        back = true;
        async.elapse(const Duration(minutes: 5));
      });
      expect(joins, isEmpty);
      expect(givenUp, 1);
    });
  });

  test('a server that comes and goes does not prolong the wait', () {
    fakeAsync((async) {
      final begun = clock.now();
      // Each join meets an absent server again, which hands the wait back.
      wait.set(
        JoinHold.serverAway,
        join: (until) {
          joins.add(clock.now());
          _again(wait, joins, until);
        },
      );
      back = true;
      async.elapse(const Duration(minutes: 10));
      expect(joins.length, greaterThan(3));
      expect(
        joins.last.difference(begun),
        lessThanOrEqualTo(JoinWhenBack.patience),
      );
      expect(wait.waiting, isFalse);
    });
  });
}

void _again(JoinWhenBack wait, List<DateTime> joins, DateTime until) =>
    wait.set(
      JoinHold.serverAway,
      until: until,
      join: (until) {
        joins.add(clock.now());
        _again(wait, joins, until);
      },
    );
