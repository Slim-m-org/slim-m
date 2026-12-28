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
            menu: const ColoredBox(
              key: _menuKey,
              color: Color(0xFF000000),
              child: SizedBox(width: 160, height: 200),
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

  for (final place in [Alignment.centerLeft, Alignment.centerRight]) {
    testWidgets('a trigger at $place keeps its menu in the window, pressable', (
      tester,
    ) async {
      await _open(tester, place);
      final menu = tester.getRect(find.byKey(_menuKey));
      final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(menu.left, greaterThanOrEqualTo(8));
      expect(menu.right, lessThanOrEqualTo(screen.width));
      for (final edge in const [Alignment(-0.98, 0), Alignment(0.98, 0)]) {
        expect(find.byKey(_menuKey).hitTestable(at: edge), findsOneWidget);
      }
    });
  }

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

  testWidgets('a menu ends above the keyboard and still scrolls to its last '
      'item', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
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
    expect(menu.bottom, lessThanOrEqualTo(340));
    await tester.dragFrom(menu.center, const Offset(0, -640.0 * 20));
    await tester.pump();
    expect(menu.contains(tester.getRect(find.text('role-45')).center), isTrue);
  });

  testWidgets('a small menu near the bottom still opens at its own height', (
    tester,
  ) async {
    await _open(tester, Alignment.bottomCenter);
    expect(tester.getSize(find.byKey(_menuKey)).height, 200);
  });

  testWidgets('a submenu is not capped by its parent menu room', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: AppMenuRoom(
              height: 100,
              child: AppMenu(
                width: 240,
                maxHeight: 100,
                children: [
                  AppSubmenuItem(
                    label: 'more',
                    itemsBuilder: (_) => [
                      for (var i = 0; i < 8; i++)
                        AppMenuItem(label: 'sub-$i', onTap: () {}),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('more'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final panel = tester.getRect(find.byKey(const Key('menu-submenu-panel')));
    expect(panel.height, greaterThan(150));
  });
}
