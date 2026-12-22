// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// After a jump, the list stops being pulled back once the reader scrolls.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_jump.dart';
import 'package:slimm_design_system/design_system.dart';

Future<ScrollController> _mount(WidgetTester tester) async {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: SingleChildScrollView(
          controller: controller,
          child: Column(
            children: [
              for (var i = 0; i < 40; i++)
                i == 20
                    ? MessageJumpHighlight(
                        onArrived: () {},
                        child: const SizedBox(height: 100),
                      )
                    : const SizedBox(height: 100),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  return controller;
}

void main() {
  testWidgets('a trackpad scroll is not pulled back to the target', (
    tester,
  ) async {
    final controller = await _mount(tester);
    final centred = controller.offset;

    final pad = await tester.createGesture(kind: PointerDeviceKind.trackpad);
    await pad.panZoomStart(const Offset(200, 200));
    controller.jumpTo(centred - 300);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(controller.offset, centred - 300);
    await pad.panZoomEnd();
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a key press stops the pull back too', (tester) async {
    final controller = await _mount(tester);
    final centred = controller.offset;

    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    controller.jumpTo(centred - 300);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 50));

    expect(controller.offset, centred - 300);
    await tester.pump(const Duration(seconds: 5));
  });
}
