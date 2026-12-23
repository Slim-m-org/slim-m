// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Random typing over a real pane and a slow, refusing server, checked against a small model: nothing typed is lost, sent twice or written into another object.
library;

import 'dart:math';

import '../../support/fuzz_budget.dart';
import 'canvas_typing_fuzz_model.dart';
import 'canvas_typing_support.dart';

void main() {
  final first = seedEnv('TYPING_FUZZ_FIRST', 0);
  final seeds = seedEnv('TYPING_FUZZ_SEEDS', fuzzSeeds(full: 400, quick: 5));
  final length = seedEnv('TYPING_FUZZ_STEPS', fuzzSeeds(full: 60, quick: 30));
  for (var from = first; from < first + seeds; from += 25) {
    final end = min(from + 25, first + seeds);
    typingTest('typing survives seeds $from to ${end - 1}', (pane, _) async {
      await pane.close();
      for (var seed = from; seed < end; seed++) {
        final rig = await openTyping(pane.tester);
        final model = TypingModel(rig, seed);
        for (var i = 0; i < length; i++) {
          await model.step();
          await model.check();
        }
        await model.finish();
        await rig.close();
        await letPlatformAnswer(rig.tester);
      }
      await pane.open();
    });
  }
}
