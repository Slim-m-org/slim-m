// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The YouTube party's own full screen: the control sits where a stream tile's
/// does, it opens a route with the call dock and the bot's controls, Escape
/// leaves, and the room's moment survives each switch.
library;

import 'dart:async';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/features/video/providers/embedded_video_player.dart';
import 'package:slimm_app/src/features/voice/providers/call_arrivals.dart';
import 'package:slimm_app/src/features/voice/providers/fullscreen_video.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';
import '../../support/fake_voice.dart';
import '../../support/youtube_party_rig.dart';

void main() {
  testWidgets('over a webview the control has a row above the picture', (
    tester,
  ) async {
    await pumpParty(tester);
    final picture = tester.getRect(find.byKey(const Key('fake-player-2')));
    final button = tester.getRect(partyEnter);
    final stage = tester.getRect(find.byKey(const Key('stage-slot')));
    expect(button.bottom, lessThanOrEqualTo(picture.top));
    expect(button.right, closeTo(stage.right - AppSpacing.s4, 8));
    expect(picture.width, stage.width);
  });

  testWidgets('it opens the route with the dock and the bot controls', (
    tester,
  ) async {
    final rig = await pumpParty(tester);
    await tester.tap(partyEnter);
    await settleParty(tester);
    expect(partyExit, findsOneWidget);
    expect(find.byKey(FullscreenVideoDock.dockKey), findsOneWidget);
    expect(find.byTooltip('Play or pause'), findsOneWidget);
    expect(find.byIcon(AppIcons.leaveCall), findsOneWidget);
    expect(find.byKey(const Key('fake-player-3')), findsOneWidget);
    expect(
      find.byKey(const Key('fake-player-2')),
      findsNothing,
      reason: 'one picture plays, never the slot and the route together',
    );
    expect(rig.released, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets('over a webview the header and dock stay up with no pointer', (
    tester,
  ) async {
    await pumpParty(tester);
    await tester.tap(partyEnter);
    await settleParty(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(partyExit, findsOneWidget);
    expect(find.byTooltip('Play or pause'), findsOneWidget);
    await tester.tap(partyExit);
    await settleParty(tester);
    expect(partyExit, findsNothing);
  });

  testWidgets('Escape leaves and the slot plays again', (tester) async {
    await pumpParty(tester);
    await tester.tap(partyEnter);
    await settleParty(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
    expect(partyExit, findsNothing);
    expect(find.byKey(const Key('fake-player-4')), findsOneWidget);
    expect(partyEnter, findsOneWidget);
  });

  testWidgets('each switch lands the new player on the room moment', (
    tester,
  ) async {
    final rig = await pumpParty(tester);
    expect(rig.opened, [const Duration(seconds: 30)]);
    rig.now = partyT0.add(const Duration(seconds: 40));
    await tester.tap(partyEnter);
    await settleParty(tester);
    expect(rig.opened.last, const Duration(seconds: 70));
    rig.now = partyT0.add(const Duration(seconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
    expect(rig.opened.last, const Duration(seconds: 130));
    expect(rig.players.last.plays, greaterThan(0));
    expect(rig.released, 2);
  });

  testWidgets('a paused room is not played by the fresh embed autoplaying', (
    tester,
  ) async {
    final rig = await pumpParty(tester, playing: false);
    await tester.tap(partyEnter);
    await settleParty(tester);
    final fresh = rig.players.last..emit(const VideoPlaying());
    await tester.pump();
    expect(fresh.plays, 0);
    expect(fresh.pauses, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets('watching on your own carries into the route and back', (
    tester,
  ) async {
    final rig = await pumpParty(tester);
    rig.players[1].emit(const VideoPlaying());
    rig.now = partyT0.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    rig.players[1].emit(const VideoPaused());
    await tester.pump();
    expect(find.text('Rejoin the room'), findsOneWidget);

    rig.players[1].reported = const Duration(seconds: 55);
    await tester.tap(partyEnter);
    await settleParty(tester);
    expect(rig.opened.last, const Duration(seconds: 55));
    expect(find.text('Rejoin the room'), findsOneWidget);
    final fresh = rig.players.last;
    expect(rig.autoplays.last, isFalse, reason: 'waits where they paused');
    final plays = fresh.plays;
    await tester.tap(find.text('Rejoin the room'));
    await tester.pump();
    expect(fresh.plays, plays + 1);
    expect(find.text('Rejoin the room'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets('the stage going away pops the route and drops the hold', (
    tester,
  ) async {
    final rig = await pumpParty(tester);
    await tester.tap(partyEnter);
    await settleParty(tester);
    expect(partyExit, findsOneWidget);
    rig.stageShown.value = false;
    await settleParty(tester);
    expect(partyExit, findsNothing);
    expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    expect(rig.port.fullScreen, isFalse);
  });

  testWidgets('pinned, the header, picture and dock each have a row', (
    tester,
  ) async {
    await pumpParty(tester);
    await tester.tap(partyEnter);
    await settleParty(tester);
    final header = tester.getRect(partyExit);
    final picture = tester.getRect(find.byKey(const Key('fake-player-3')));
    final dock = tester.getRect(find.byKey(FullscreenVideoDock.dockKey));
    expect(header.bottom, lessThanOrEqualTo(picture.top));
    expect(dock.top, greaterThanOrEqualTo(picture.bottom));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets('the route is up at once, with no animation to wait on', (
    tester,
  ) async {
    await pumpParty(tester);
    await tester.tap(partyEnter);
    await tester.pump();
    await tester.pump();
    final route = ModalRoute.of(tester.element(partyExit))!;
    expect(route.animation!.value, 1);
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets('the window leaving fullscreen removes the route, not a menu', (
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
    unawaited(
      showDialog<void>(
        context: tester.element(partyExit),
        builder: (_) => const AlertDialog(content: Text('a menu')),
      ),
    );
    await settleParty(tester);
    rig.port.emit(DesktopWindowEventKind.leaveFullScreen);
    await settleParty(tester);
    expect(partyExit, findsNothing);
    expect(find.text('a menu'), findsOneWidget);
    expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
  });

  testWidgets(
    'a second tap while the position is read starts no second player',
    (tester) async {
      final gate = Completer<void>();
      final rig = await pumpParty(tester, positionGate: gate);
      rig.players[1].emit(const VideoPlaying());
      rig.now = partyT0.add(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 4));
      rig.players[1].emit(const VideoPaused());
      await tester.pump();
      await tester.tap(partyEnter);
      await tester.tap(partyEnter);
      gate.complete();
      await settleParty(tester);
      expect(rig.opened, hasLength(2));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleParty(tester);
    },
  );

  testWidgets('playing on your own carries over playing, still on your own', (
    tester,
  ) async {
    final rig = await pumpParty(tester, playing: false);
    rig.players[1].emit(const VideoPlaying());
    await tester.pump();
    rig.now = partyT0.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    rig.players[1].emit(const VideoPlaying());
    await tester.pump();
    expect(find.text('Rejoin the room'), findsOneWidget);
    await tester.tap(partyEnter);
    await settleParty(tester);
    final fresh = rig.players.last..emit(const VideoPlaying());
    await tester.pump();
    expect(rig.autoplays.last, isTrue);
    expect(fresh.pauses, 0);
    expect(find.text('Rejoin the room'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets('a locked phone keeps the band above the dock and its inset', (
    tester,
  ) async {
    final rig = await pumpParty(tester, desktop: true, locked: true);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 400));
    await mouse.moveTo(const Offset(610, 400));
    await settleParty(tester);
    rig.players.first.emit(const VideoPlaying());
    rig.now = partyT0.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    rig.players.first.emit(const VideoPaused());
    await tester.pump();
    await tester.tap(partyEnter);
    await settleParty(tester);
    final band = tester.getRect(find.text('Rejoin the room'));
    final handle = tester.getRect(find.byTooltip('Hide controls'));
    expect(band.bottom, lessThanOrEqualTo(handle.top));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets(
    'a paused room loads the fresh embed waiting, a playing one not',
    (tester) async {
      final paused = await pumpParty(tester, playing: false);
      expect(paused.autoplays, [false]);
      await tester.tap(partyEnter);
      await settleParty(tester);
      expect(paused.autoplays, [false, false]);
      paused.rooms.add(partyRoom());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(paused.players.last.plays, greaterThan(0), reason: 'resumes');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settleParty(tester);
      expect(paused.autoplays.last, isTrue);
    },
  );

  testWidgets('a play the viewer makes in a waiting embed is their own', (
    tester,
  ) async {
    final rig = await pumpParty(tester, playing: false);
    rig.players[1].emit(const VideoPlaying());
    await tester.pump();
    expect(rig.players[1].pauses, 1, reason: 'only the asked-once pause');
    expect(find.text('Rejoin the room'), findsOneWidget);
  });

  testWidgets('a playing room loads the fresh embed playing', (tester) async {
    final rig = await pumpParty(tester);
    await tester.tap(partyEnter);
    await settleParty(tester);
    expect(rig.autoplays, [true, true]);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });

  testWidgets('who joins is named in the header row, never over a webview', (
    tester,
  ) async {
    final rig = await pumpParty(tester);
    await tester.tap(partyEnter);
    await settleParty(tester);
    final voice =
        rig.container.read(voiceControllerProvider.notifier)
            as FakeVoiceController;
    final call = rig.container.read(voiceControllerProvider);
    voice.show(
      call.copyWith(
        participants: [
          ...call.participants,
          const VoiceParticipant(
            identity: 'kiki',
            name: 'Kiki',
            isSpeaking: false,
            isMuted: false,
            isLocal: false,
            isScreenSharing: false,
          ),
        ],
      ),
    );
    await settleParty(tester);

    final notice = find.byKey(const Key('call-joined-notice'));
    final picture = tester.getRect(find.byKey(const Key('fake-player-3')));
    expect(notice, findsOneWidget);
    expect(tester.getRect(notice).bottom, lessThanOrEqualTo(picture.top));
    await tester.pump(kArrivalShown);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settleParty(tester);
  });
}
