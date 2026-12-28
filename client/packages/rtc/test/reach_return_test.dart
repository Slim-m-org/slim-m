// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A repair starts as the network returns, and no sooner while the host was there all along.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_rtc/src/reach_return.dart';

void main() {
  (int returns, int asked) run(List<bool> answers, {int? cancelAfter}) =>
      fakeAsync((time) {
        var returns = 0;
        var asked = 0;
        final watch = ReachReturn(
          () => returns++,
          reach: (_, __) async => answers[asked++],
        )..watch(Uri.parse('wss://calls.example.com'));
        for (var second = 0; second < answers.length + 2; second++) {
          if (second == cancelAfter) watch.cancel();
          time.elapse(const Duration(seconds: 1));
        }
        return (returns, asked);
      });

  test('tells once when the host answers after it did not', () {
    expect(run([false, false, true, true]), (1, 3));
  });

  test('says nothing about a host that was never gone', () {
    expect(run([true, true]), (0, 1));
  });

  test('stops asking once cancelled', () {
    expect(run([false, false, false, true], cancelAfter: 1).$1, 0);
  });
}
