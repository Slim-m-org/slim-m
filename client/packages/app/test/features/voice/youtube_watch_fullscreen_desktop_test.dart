// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The YouTube party's full screen on desktop: the shared texture player, the
/// window hold, and the page's own fullscreen ending with the route.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/features/video/providers/embedded_video_player.dart';
import 'package:slimm_app/src/features/voice/providers/fullscreen_video.dart';
import '../../support/youtube_party_rig.dart';

void main() {
  group('on desktop', () {
    testWidgets('the control reveals on hover and the route holds the window', (
      tester,
    ) async {
      final rig = await pumpParty(tester, desktop: true);
      expect(partyEnter, findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await settleParty(tester);
      await tester.tap(partyEnter);
      await settleParty(tester);
      expect(partyExit, findsOneWidget);
      expect(rig.port.fullScreen, isTrue);
      expect(rig.container.read(fullscreenVideoActiveProvider), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleParty(tester);
      expect(rig.port.fullScreen, isFalse);
      expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    });

    testWidgets('the page fullscreen inside the route ends with the route', (
      tester,
    ) async {
      final rig = await pumpParty(tester, desktop: true);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await settleParty(tester);
      await tester.tap(partyEnter);
      await settleParty(tester);
      final player = rig.players.first;
      player.emit(const VideoFullscreenChanged(on: true));
      await settleParty(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleParty(tester);
      expect(player.fullscreenExits, greaterThan(0));
      player.emit(const VideoFullscreenChanged(on: false));
      await settleParty(tester);
      expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    });

    testWidgets('the window leaving fullscreen pops the route', (tester) async {
      final rig = await pumpParty(tester, desktop: true);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await settleParty(tester);
      await tester.tap(partyEnter);
      await settleParty(tester);
      rig.port.emit(DesktopWindowEventKind.leaveFullScreen);
      await settleParty(tester);
      expect(partyExit, findsNothing);
      expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    });
    testWidgets('a mouse resting on the picture hides the header', (
      tester,
    ) async {
      await pumpParty(tester, desktop: true);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await settleParty(tester);
      await tester.tap(partyEnter);
      await settleParty(tester);
      await mouse.moveTo(const Offset(620, 400));
      await tester.pump();
      expect(partyExit, findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      expect(partyExit, findsNothing);

      await mouse.moveTo(const Offset(640, 400));
      await tester.pump();
      expect(partyExit, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleParty(tester);
    });

    testWidgets('Tab brings the hidden header back', (tester) async {
      await pumpParty(tester, desktop: true);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await settleParty(tester);
      await tester.tap(partyEnter);
      await settleParty(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(partyExit, findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await settleParty(tester);
      expect(partyExit, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleParty(tester);
    });

    testWidgets('turning the phone moves the header with the new safe area', (
      tester,
    ) async {
      await pumpParty(tester, desktop: true, locked: true);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await settleParty(tester);
      await tester.tap(partyEnter);
      await settleParty(tester);
      final before = tester.getRect(partyExit).top;

      tester.view.padding = const FakeViewPadding(top: 40, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 40, bottom: 34);
      await tester.pump();

      expect(tester.getRect(partyExit).top, greaterThan(before));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleParty(tester);
    });
  });
}
