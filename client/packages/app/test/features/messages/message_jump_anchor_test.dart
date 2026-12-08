// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A jumped-to message stays put while the rows around it finish loading.
///
/// A picture or poll appearing in a newer row pushed the target away from
/// where the jump had centred it, which read as the list scrolling by itself.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_jump.dart';
import 'package:slimm_design_system/design_system.dart';

const _target = 20;

void main() {
  testWidgets(
    'a visible row growing below the target does not move it off centre',
    (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final growth = ValueNotifier<double>(0);
      addTearDown(growth.dispose);
      final controller = ScrollController(initialScrollOffset: 1800);
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: ValueListenableBuilder<double>(
              valueListenable: growth,
              builder: (context, extra, _) => ListView.builder(
                controller: controller,
                reverse: true,
                itemCount: 60,
                itemBuilder: (context, index) {
                  final row = SizedBox(
                    height: index == _target - 2 ? 100 + extra : 100,
                    child: Text('row $index'),
                  );
                  return index == _target
                      ? MessageJumpHighlight(onArrived: () {}, child: row)
                      : row;
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 800));
      final centre = tester.getCenter(find.text('row $_target')).dy;

      growth.value = 300;
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }

      expect(
        tester.getCenter(find.text('row $_target')).dy,
        closeTo(centre, 4),
        reason: 'the target stays where the jump put it',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 4));
    },
  );
}
