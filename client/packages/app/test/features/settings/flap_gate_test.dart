// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A flapping connection is announced once, not on every drop and return.
library;

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/flap_gate.dart';

const _gap = Duration(seconds: 5);

void main() {
  test('five flaps sound one leave and no return', () {
    fakeAsync((clock) {
      final gate = FlapGate();
      var leaves = 0;
      var joins = 0;
      for (var i = 0; i < 5; i++) {
        if (gate.left('a')) leaves++;
        clock.elapse(_gap);
        if (gate.joined('a')) joins++;
        clock.elapse(_gap);
      }
      expect((leaves, joins), (1, 0));
    });
  });

  test('two people do not silence each other', () {
    fakeAsync((clock) {
      final gate = FlapGate();
      expect(gate.left('a'), isTrue);
      expect(gate.left('b'), isTrue);
      expect(gate.joined('c'), isTrue);
    });
  });

  test('a return or a leave after being steady sounds as usual', () {
    fakeAsync((clock) {
      final gate = FlapGate();
      gate.left('a');
      clock.elapse(const Duration(minutes: 1));
      expect(gate.joined('a'), isTrue);
      clock.elapse(_gap);
      expect(gate.left('a'), isTrue);
    });
  });

  test('a new call starts with nothing remembered', () {
    fakeAsync((clock) {
      final gate = FlapGate()..left('a');
      gate.clear();
      expect(gate.joined('a'), isTrue);
    });
  });
}
