// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The seek bar's keyboard: arrows move 10 seconds, Page Up and Down a minute, Home and End go to the ends.
library;

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/watch_player_rig.dart';

const _start = 5025000;
const _film = 7200000;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await pastMs(tester, const Duration(milliseconds: 400));
}

void main() {
  testWidgets('arrows, pages and the ends each send one seek', (tester) async {
    final rig = await pumpPlayerDock(tester);
    await focusSlider(tester);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.pageUp);
    await _press(tester, LogicalKeyboardKey.pageDown);
    await _press(tester, LogicalKeyboardKey.end);
    await _press(tester, LogicalKeyboardKey.home);
    expect(rig.seeks, [
      _start + 10000,
      _start + 70000,
      _start + 10000,
      _film,
      0,
    ]);
    await drainUses(tester);
  });

  testWidgets('the browser focusing the seek node hands it the keys', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final rig = await pumpPlayerDock(tester);
    tester.semantics.performAction(
      find.semantics.byLabel('Seek').last,
      SemanticsAction.focus,
    );
    await tester.pump();
    await _press(tester, LogicalKeyboardKey.pageUp);
    expect(rig.seeks, [_start + 60000]);
    await drainUses(tester);
    handle.dispose();
  });
}
