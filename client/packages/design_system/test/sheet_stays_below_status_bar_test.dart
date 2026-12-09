// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone sheet taller than the screen stops below the status bar, so its
/// handle never sits under the clock or a camera cutout where it cannot be
/// dragged or tapped.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('a tall phone sheet starts below the status bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 59, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 59, bottom: 34);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showAppSheet<void>(
                  context,
                  handleOverContent: true,
                  builder: (_) => const SizedBox(
                    height: 2000,
                    child: Text('profile'),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final sheet = find.byType(BottomSheet);
    expect(tester.getTopLeft(sheet).dy, greaterThanOrEqualTo(59));
    expect(tester.getBottomLeft(sheet).dy, 932);
  });
}
