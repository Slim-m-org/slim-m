// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A menu opened from a full screen view or its dock stays while the pointer goes
/// to it, holds the view and the dock, and lets both go once it closes.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/widgets/context_menu_region.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/fake_voice.dart';
import '../../support/fullscreen_menu_rig.dart';
import '../../support/watch_player_rig.dart' show playerSession;

void main() {
  for (final window in const [Size(1920, 1080), Size(965, 700)]) {
    testWidgets('the captions menu can be reached and clicked at $window', (
      tester,
    ) async {
      final rig = await openMenuView(tester, window: window);
      final mouse = await reachIntoMenu(tester, captionsChip);
      await mouse.click(find.text('Off'));
      expect(rig.uses, ['off']);
      expect(anyMenu, findsNothing);
      await tester.pump(botUiUseTimeout);
      await lingerMenu(tester);
      expect(menuViewHeader, findsNothing, reason: 'let go once closed');
      expect(captionsChip.hitTestable(), findsNothing);
    });
  }

  // Built inside the test: a semantics finder cannot be made before semantics are on.
  final menus = <String, Finder Function()>{
    'microphone options': () => find.bySemanticsLabel('Microphone options'),
    'camera options': () => find.bySemanticsLabel('Camera options'),
    'screen share options': () => find.bySemanticsLabel('Screen share options'),
    'soundboard': () => find.byTooltip('Soundboard'),
    'more': () => find.byTooltip('More'),
  };
  for (final MapEntry(key: name, value: finder) in menus.entries) {
    testWidgets('the $name menu holds the view and the dock', (tester) async {
      final semantics = tester.ensureSemantics();
      await openMenuView(tester);
      final chip = finder();
      if (chip.evaluate().isEmpty) {
        fail('no $name control in the full screen dock');
      }
      final mouse = await reachIntoMenu(tester, chip);
      // The first closes a submenu the pointer passed over, if it opened one.
      for (var i = 0; i < 2 && anyMenu.evaluate().isNotEmpty; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await settleMenu(tester);
      }
      expect(anyMenu, findsNothing);
      expect(menuDock, findsOneWidget, reason: 'Escape closed the menu alone');
      // Back onto the picture and left alone, as after watching again.
      await mouse.walk(const Offset(400, 200));
      await lingerMenu(tester);
      expect(menuViewHeader, findsNothing, reason: 'the view lets go');
      expect(captionsChip.hitTestable(), findsNothing, reason: 'the dock too');
      semantics.dispose();
    });
  }

  testWidgets('Escape with the pointer off the window lingers, then hides', (
    tester,
  ) async {
    await openMenuView(tester);
    final mouse = await reachIntoMenu(tester, captionsChip);
    await mouse.gesture.removePointer();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleMenu(tester);
    expect(anyMenu, findsNothing);
    expect(menuViewHeader, findsOneWidget, reason: 'the usual delay first');
    await lingerMenu(tester);
    expect(menuViewHeader, findsNothing);
    expect(captionsChip.hitTestable(), findsNothing);
  });

  testWidgets('a click outside closes the menu and lets the view idle again', (
    tester,
  ) async {
    await openMenuView(tester);
    final mouse = await reachIntoMenu(tester, captionsChip);
    await mouse.walk(const Offset(300, 200));
    await mouse.gesture.down(mouse.at);
    await mouse.gesture.up();
    await settleMenu(tester);
    expect(anyMenu, findsNothing);
    await lingerMenu(tester);
    expect(menuViewHeader, findsNothing);
  });

  testWidgets('the cursor stays while a menu is open and hides after', (
    tester,
  ) async {
    await openMenuView(tester);
    final mouse = await reachIntoMenu(tester, captionsChip);
    await mouse.walk(const Offset(300, 200));
    await lingerMenu(tester);
    expect(cursorHidden(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await lingerMenu(tester);
    expect(cursorHidden(), isTrue);
  });

  testWidgets('sound starting on the stream leaves an open menu alone', (
    tester,
  ) async {
    final rig = await openMenuView(tester, sound: false);
    final mouse = await reachIntoMenu(tester, captionsChip);
    expect(find.byIcon(AppIcons.speaker), findsNothing);
    rig.session.sound = true;
    // The view learns of the new track from the roster.
    final container = ProviderScope.containerOf(tester.element(menuDock));
    (container.read(voiceControllerProvider.notifier) as FakeVoiceController)
        .update(
          (voice) => voice.copyWith(
            participants: [menuSharer.copyWith(isMuted: true)],
          ),
        );
    await settleMenu(tester);
    expect(find.byIcon(AppIcons.speaker), findsOneWidget, reason: 'the pill');
    await mouse.walk(mouse.at + const Offset(2, 2));
    expect(anyMenu, findsOneWidget);
  });

  testWidgets('a folded dock stays folded when the controls come back', (
    tester,
  ) async {
    await openMenuView(tester);
    final mouse = await MenuMouse.over(tester);
    await mouse.click(find.byTooltip('Hide controls'));
    await mouse.walk(const Offset(400, 300));
    await lingerMenu(tester);
    await mouse.walk(const Offset(500, 300));
    await settleMenu(tester);
    expect(menuViewHeader, findsOneWidget);
    expect(captionsChip.hitTestable(), findsNothing);
  });

  testWidgets('an open menu follows the bot and survives hidden controls', (
    tester,
  ) async {
    final rig = await openMenuView(tester);
    await reachIntoMenu(tester, captionsChip);
    expect(find.text('Francais'), findsOneWidget);
    final next = playerSession(
      revision: 2,
      tracks: const [
        {'id': 'off', 'label': 'Off'},
        {'id': 'de', 'label': 'Deutsch'},
      ],
    );
    // One chip before captions goes, which moves every chip after it along.
    (next['player']! as Map)['hidden_control_ids'] = ['jf-back', 'jf-stop'];
    rig.watch = next;
    rig.events.add(watchTick(revision: 2));
    await settleMenu(tester);
    expect(find.text('Deutsch'), findsOneWidget);
    expect(find.text('Francais'), findsNothing);
    expect(menuViewHeader, findsOneWidget);
  });

  testWidgets('a control the bot withdraws takes its menu and lets go', (
    tester,
  ) async {
    final rig = await openMenuView(tester);
    final mouse = await reachIntoMenu(tester, captionsChip);
    final next = playerSession(revision: 2);
    (next['player']! as Map)['hidden_control_ids'] = ['jf-captions'];
    rig.watch = next;
    rig.events.add(watchTick(revision: 2));
    await settleMenu(tester);
    expect(anyMenu, findsNothing);
    await mouse.gesture.removePointer();
    await lingerMenu(tester);
    expect(menuViewHeader, findsNothing);
  });

  testWidgets('a region tells each listener once per open and close', (
    tester,
  ) async {
    final region = GlobalKey<ContextMenuRegionState>();
    final seen = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Center(
            child: ContextMenuRegion(
              key: region,
              onOpenChanged: (open) => seen.add('pin $open'),
              onVisibilityChanged: (open) => seen.add('shown $open'),
              itemsBuilder: (_, _) => const [AppMenuLabel('Menu')],
              child: const Text('target'),
            ),
          ),
        ),
      ),
    );
    region.currentState!.open();
    region.currentState!.open();
    await settleMenu(tester);
    region.currentState!.close();
    await settleMenu(tester);
    expect(seen, ['shown true', 'pin true', 'shown false', 'pin false']);

    // A long press pins nothing, so its close must not let go of someone else's hold.
    seen.clear();
    await tester.longPress(find.text('target'));
    await settleMenu(tester);
    region.currentState!.close();
    await settleMenu(tester);
    expect(seen, ['shown true', 'shown false']);
  });

  testWidgets('a plain dock over a share with no bot is held too', (
    tester,
  ) async {
    await openMenuView(tester, bot: false);
    final mouse = await MenuMouse.over(tester);
    await mouse.click(find.byTooltip('Show controls'));
    await mouse.click(find.byTooltip('More'));
    await mouse.walk(tester.getRect(anyMenu).center);
    await lingerMenu(tester);
    expect(anyMenu.hitTestable(), findsWidgets);
    expect(menuDock.hitTestable(), findsOneWidget);
    expect(menuViewHeader, findsOneWidget);
  });

  testWidgets('More keeps the view through its soundboard submenu', (
    tester,
  ) async {
    await openMenuView(tester, pinned: false);
    final mouse = await reachIntoMenu(tester, find.byTooltip('More'));
    await mouse.click(find.text('Soundboard'));
    await lingerMenu(tester);
    expect(anyMenu.hitTestable(), findsWidgets);
    expect(menuViewHeader, findsOneWidget);
  });

  testWidgets('the YouTube full screen holds for a menu as well', (
    tester,
  ) async {
    await openMenuView(tester, youtube: true);
    final mouse = await reachIntoMenu(tester, captionsChip);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await mouse.gesture.removePointer();
    await lingerMenu(tester);
    expect(menuViewHeader, findsNothing);
  });

  testWidgets('leaving full screen with a menu open leaves nothing held', (
    tester,
  ) async {
    await openMenuView(tester);
    await reachIntoMenu(tester, captionsChip);
    Navigator.of(tester.element(menuDock), rootNavigator: true).pop();
    await lingerMenu(tester);
    expect(anyMenu, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
