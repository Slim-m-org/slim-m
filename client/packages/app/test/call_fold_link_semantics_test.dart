// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A fold link announced as a button exposes the tap a screen reader fires.
///
/// `excludeSemantics` drops the child's own tap action, so the link carries it itself.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/call_fold_link.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('Show more has a tap action and runs it', (tester) async {
    final semantics = tester.ensureSemantics();
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: CallFoldLink(label: 'Show more', onPressed: () => taps++),
        ),
      ),
    );

    final node = tester.getSemantics(find.bySemanticsLabel('Show more'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.tap(find.semantics.byLabel('Show more'));
    expect(taps, 1);
    semantics.dispose();
  });
}
