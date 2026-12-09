// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/anchored_menu.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_app/src/widgets/animated_menu_portal.dart';

import '../support/mid_flight_capture.dart';

const _menuKey = Key('flip-menu');
const _triggerKey = Key('flip-trigger');

Future<void> _open(WidgetTester tester, Alignment place) async {
  final controller = AnimatedMenuController();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: place,
          child: AnchoredMenu(
            controller: controller,
            menu: const SizedBox(key: _menuKey, width: 160, height: 200),
            child: TextButton(
              key: _triggerKey,
              onPressed: controller.show,
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(_triggerKey));
  await expectSettled(tester, 'anchored-menu-open');
}

void main() {
  testWidgets('a trigger near the top opens its menu below it', (tester) async {
    await _open(tester, Alignment.topCenter);
    final trigger = tester.getRect(find.byKey(_triggerKey));
    final menu = tester.getRect(find.byKey(_menuKey));
    expect(menu.top, greaterThanOrEqualTo(trigger.bottom));
  });

  testWidgets('a trigger near the bottom opens its menu above it', (
    tester,
  ) async {
    await _open(tester, Alignment.bottomCenter);
    final trigger = tester.getRect(find.byKey(_triggerKey));
    final menu = tester.getRect(find.byKey(_menuKey));
    final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
    expect(menu.bottom, lessThanOrEqualTo(trigger.top));
    expect(menu.top, greaterThanOrEqualTo(0));
    expect(menu.bottom, lessThanOrEqualTo(screen.height));
  });

  for (final size in [const Size(360, 640), const Size(1280, 500)]) {
    testWidgets('a tall menu stays inside a ${size.width.toInt()}x'
        '${size.height.toInt()} window and scrolls to its last item', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = AnimatedMenuController();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.center,
              child: AnchoredMenu(
                controller: controller,
                menu: AppMenu(
                  key: _menuKey,
                  width: 240,
                  children: [
                    for (var i = 0; i < 46; i++)
                      AppMenuItem(label: 'role-$i', onTap: () {}),
                  ],
                ),
                child: TextButton(
                  key: _triggerKey,
                  onPressed: controller.show,
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(_triggerKey));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final menu = tester.getRect(find.byKey(_menuKey));
      expect(menu.top, greaterThanOrEqualTo(0));
      expect(menu.bottom, lessThanOrEqualTo(size.height));
      await tester.dragFrom(menu.center, Offset(0, -size.height * 20));
      await tester.pump();
      final last = tester.getRect(find.text('role-45'));
      expect(menu.contains(last.center), isTrue);
    });
  }
}
