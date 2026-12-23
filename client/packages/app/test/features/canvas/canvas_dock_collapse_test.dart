// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The fullscreen dock handle: a pass-through outside fullscreen, and a
/// folded dock that is out of reach as well as out of sight.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/dock_collapse.dart';
import 'package:slimm_design_system/design_system.dart';

Widget _host({required bool collapsible}) => MaterialApp(
  theme: buildTheme(Brightness.dark, AppTokens.dark),
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: DockCollapse(
        collapsible: collapsible,
        builder: (_, __) => const SizedBox(
          height: 48,
          width: 200,
          child: TextField(key: Key('dock-field')),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('outside fullscreen it is a pass-through with no handle', (
    tester,
  ) async {
    await tester.pumpWidget(_host(collapsible: false));
    expect(find.byKey(const Key('dock-field')).hitTestable(), findsOneWidget);
    expect(find.byTooltip('Show controls'), findsNothing);
    expect(find.byTooltip('Hide controls'), findsNothing);
  });

  testWidgets('folded, the dock takes no height and cannot be hit, and '
      'unfolding gives it back', (tester) async {
    await tester.pumpWidget(_host(collapsible: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('dock-field')).hitTestable(), findsNothing);
    expect(
      tester.getSize(find.byType(DockCollapse)).height,
      lessThan(dockRevealZone + 1),
    );
    expect(find.byTooltip('Show controls'), findsOneWidget);

    await tester.tap(find.byTooltip('Show controls'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('dock-field')).hitTestable(), findsOneWidget);
    expect(find.byTooltip('Hide controls'), findsOneWidget);
  });

  testWidgets('returning to non-fullscreen unfolds a pinned dock', (
    tester,
  ) async {
    await tester.pumpWidget(_host(collapsible: true));
    await tester.tap(find.byTooltip('Show controls'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_host(collapsible: false));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dock-field')).hitTestable(), findsOneWidget);

    await tester.pumpWidget(_host(collapsible: true));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('dock-field')).hitTestable(),
      findsNothing,
      reason: 'a new fullscreen starts folded, not pinned open by the last one',
    );
  });

  group('a hover-revealed dock', () {
    Future<TestGesture> hoverDock(
      WidgetTester tester, {
      bool settled = true,
    }) async {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(5, 5));
      await mouse.moveTo(tester.getCenter(find.byType(DockCollapse)));
      if (settled) await tester.pumpAndSettle();
      return mouse;
    }

    for (final (name, wait) in [
      ('as it comes up', const Duration(milliseconds: 100)),
      ('after a long look', const Duration(seconds: 5)),
    ]) {
      testWidgets('a press $name pins it open, then a second folds it', (
        tester,
      ) async {
        await tester.pumpWidget(_host(collapsible: true));
        final mouse = await hoverDock(tester, settled: false);
        await tester.pump();
        await tester.pump(wait);
        final field = find.byKey(const Key('dock-field'));

        await mouse.down(tester.getCenter(find.byTooltip('Show controls')));
        await mouse.up();
        await mouse.moveTo(const Offset(5, 5));
        await tester.pump(dockHideDelay * 2);
        await tester.pump(AppMotion.base * 2);
        await tester.pump(AppMotion.base * 2);
        expect(field.hitTestable(), findsOneWidget);

        await mouse.moveTo(tester.getCenter(find.byTooltip('Hide controls')));
        await tester.pump();
        await mouse.down(tester.getCenter(find.byTooltip('Hide controls')));
        await mouse.up();
        await mouse.moveTo(const Offset(5, 5));
        await tester.pump(dockHideDelay * 2);
        await tester.pump(AppMotion.base * 2);
        await tester.pump(AppMotion.base * 2);
        expect(field.hitTestable(), findsNothing);
      });
    }

    testWidgets('an open popup keeps it up until the popup goes', (
      tester,
    ) async {
      final open = ValueNotifier(true);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: DockCollapse(
                collapsible: true,
                builder: (_, __) => ValueListenableBuilder<bool>(
                  valueListenable: open,
                  builder: (_, isOpen, __) => SizedBox(
                    height: 48,
                    width: 200,
                    child: isOpen
                        ? const DockPopupPin(
                            child: ColoredBox(
                              key: Key('dock-field'),
                              color: Colors.red,
                            ),
                          )
                        : const ColoredBox(
                            key: Key('dock-field'),
                            color: Colors.red,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final mouse = await hoverDock(tester);
      await mouse.moveTo(const Offset(5, 5));
      await tester.pump(dockHideDelay * 3);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dock-field')).hitTestable(), findsOneWidget);

      open.value = false;
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('dock-field')).hitTestable(), findsNothing);
    });
  });

  testWidgets('a second popup opening as the first closes keeps the dock up', (
    tester,
  ) async {
    final first = ValueNotifier(true);
    final second = ValueNotifier(false);
    Widget pinned(ValueNotifier<bool> open, Key key) =>
        ValueListenableBuilder<bool>(
          valueListenable: open,
          builder: (_, isOpen, _) => isOpen
              ? DockPopupPin(child: SizedBox(key: key))
              : const SizedBox.shrink(),
        );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: DockCollapse(
              collapsible: true,
              builder: (_, _) => SizedBox(
                height: 48,
                width: 200,
                child: Column(
                  children: [
                    pinned(first, const Key('a')),
                    pinned(second, const Key('b')),
                    const SizedBox(
                      width: 100,
                      height: 20,
                      child: ColoredBox(
                        key: Key('dock-field'),
                        color: Colors.red,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dock-field')).hitTestable(), findsOneWidget);

    second.value = true;
    await tester.pump();
    await tester.pump();
    first.value = false;
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('dock-field')).hitTestable(),
      findsOneWidget,
      reason: 'the second popup still holds the dock open',
    );

    second.value = false;
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('dock-field')).hitTestable(), findsNothing);
  });

  testWidgets('the folded dock is reachable and revealed from the keyboard', (
    tester,
  ) async {
    await tester.pumpWidget(_host(collapsible: true));
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('dock-field')).hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<SizedBox>()
          ?.height,
      48,
      reason: 'the next tab stop is inside the revealed dock',
    );
  });
}
