// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A button inside a callout keeps its own semantics node.
///
/// Without one, the button's tap merged into the callout's container node, so
/// the whole banner read as a single button and "Keep it" on the trial banner
/// could not be reached by a screen reader or the web harness.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('a callout action is its own tappable node', (tester) async {
    final handle = tester.ensureSemantics();
    var pressed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: AppCallout(
            child: Row(
              children: [
                const Expanded(child: Text('Trial account.')),
                AppButton(label: 'Keep it', onPressed: () => pressed++),
              ],
            ),
          ),
        ),
      ),
    );

    final button = find.bySemanticsLabel('Keep it');
    expect(button, findsOneWidget);
    final data = tester.getSemantics(button).getSemanticsData();
    expect(data.label, 'Keep it', reason: 'merged with the callout text');
    expect(data.hasAction(SemanticsAction.tap), isTrue);
    tester.semantics.tap(find.semantics.byLabel('Keep it'));
    expect(pressed, 1);
    handle.dispose();
  });
}
