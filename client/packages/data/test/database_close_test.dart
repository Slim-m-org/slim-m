// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Closing while a watch that just ended is still waiting to be forgotten.
library;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_data/data.dart';

void main() {
  test('closes while an ended watch is still being dropped', () async {
    final db = SlimmDatabase(NativeDatabase.memory());
    final held = db.customSelect('SELECT 1').watch().listen((_) {});
    final ended = db.customSelect('SELECT 2').watch().listen((_) {});
    await db.customSelect('SELECT 3').get();
    held.pause();
    await ended.cancel();

    final closing = db.close();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    held.resume();

    await closing;
  });
}
