// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The YouTube party's own full screen: the control sits where a stream tile's
/// does, it opens a route with the call dock and the bot's controls, Escape
/// leaves, and the room's moment survives each switch.
library;

import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/desktop/desktop_window_port.dart';
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/features/video/providers/desktop_video.dart';
import 'package:slimm_app/src/features/video/providers/embedded_video_player.dart';
import 'package:slimm_app/src/features/video/providers/video_host_capability.dart';
import 'package:slimm_app/src/features/video/providers/watch_video_host.dart';
import 'package:slimm_app/src/features/voice/providers/fullscreen_video.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/watch_room.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/youtube_watch_fullscreen.dart';
import 'package:slimm_app/src/features/voice/widgets/youtube_watch_stage.dart';
import 'package:slimm_app/src/providers/phone_landscape.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../desktop/support/desktop_shell_fixture.dart';
import '../../desktop/support/fake_desktop_window_port.dart';
import '../../support/fake_voice.dart';
import '../video/fake_video_player.dart';
import 'voice_controller_harness.dart';

final _t0 = DateTime.utc(2026, 11, 20, 20);

/// A player whose position answers only once the test lets it, like a webview round trip.
class _GatedPlayer extends FakeVideoPlayer {
  _GatedPlayer(this._gate);

  final Completer<void> _gate;

  @override
  Future<Duration> position() async {
    await _gate.future;
    return super.position();
  }
}

WatchRoom _room({bool playing = true}) => WatchRoom(
  botUserId: 'yt',
  provider: api.WatchProvider.youtube,
  itemId: 'dQw4w9WgXcQ',
  title: 'A Clip',
  playing: playing,
  position: const Duration(seconds: 30),
  sampledAtMs: _t0.millisecondsSinceEpoch,
  epoch: 1,
  ttl: const Duration(seconds: 30),
  clockOffset: Duration.zero,
);

const _bot = api.ChannelBotUi(
  botUserId: 'yt',
  botUsername: 'youtube',
  botDisplayName: 'YouTube',
  messageMenu: [],
  callControls: [
    api.BotUiEntry(id: 'pause', label: 'Play or pause', icon: 'pause'),
  ],
);

class _Rig {
  final players = <FakeVideoPlayer>[];
  final rooms = StreamController<WatchRoom?>.broadcast();
  final opened = <Duration>[];
  final port = FakeDesktopWindowPort();
  final stageShown = ValueNotifier<bool>(true);
  DateTime now = _t0;
  int released = 0;
  late ProviderContainer container;
}

Future<_Rig> _pump(
  WidgetTester tester, {
  bool playing = true,
  bool desktop = false,
  bool locked = false,
  Completer<void>? positionGate,
}) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  if (locked) {
    tester.view.padding = const FakeViewPadding(bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(bottom: 34);
  }
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final rig = _Rig();
  addTearDown(rig.rooms.close);
  WatchVideoHandle factory(
    ProviderContainer container, {
    required String videoId,
    required Duration start,
    required String title,
    required void Function(Widget, void Function()) onShowFullscreen,
    required void Function() onHideFullscreen,
  }) {
    final player = positionGate == null
        ? FakeVideoPlayer()
        : _GatedPlayer(positionGate);
    rig.players.add(player);
    rig.opened.add(start);
    return WatchVideoHandle(
      player: player,
      view: ColoredBox(
        key: Key('fake-player-${rig.players.length}'),
        color: Colors.red,
      ),
      load: (id, at, _) => player.load(id, start: at),
      release: () async => rig.released++,
    );
  }

  final shell = shellFor(rig.port, active: true, frameless: true);
  final desktopPlayer = FakeVideoPlayer();
  rig.players.add(desktopPlayer);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        watchClockProvider.overrideWithValue(() => rig.now),
        videoHostKindProvider.overrideWith(
          (ref) async => desktop ? VideoHostKind.desktop : VideoHostKind.inline,
        ),
        if (!desktop)
          watchVideoFactoryProvider.overrideWith((ref, kind) => factory),
        if (desktop) ...[
          preferencesProvider.overrideWith(
            (ref) => SharedPreferences.getInstance(),
          ),
          desktopVideoPlayerFactoryProvider.overrideWithValue(
            () => desktopPlayer,
          ),
        ],
        desktopWindowShellProvider.overrideWith((ref) => shell),
        if (locked) portraitLockedPhoneProvider.overrideWith((ref) => true),
        watchRoomProvider.overrideWith((ref, id) => rig.rooms.stream),
        channelBotUiProvider('call-1').overrideWith((ref) async => [_bot]),
        voiceControllerProvider.overrideWith(
          (ref) => FakeVoiceController(
            ref,
            recording: true,
            session: FakeSession(),
            initial: const VoiceState(
              channelId: 'call-1',
              state: VoiceSessionState.connected,
              participants: [
                VoiceParticipant(
                  identity: 'yt',
                  name: 'YouTube',
                  isSpeaking: false,
                  isMuted: false,
                  isLocal: false,
                  isScreenSharing: false,
                ),
              ],
            ),
          ),
        ),
      ],
      child: Consumer(
        builder: (context, ref, _) {
          rig.container = ProviderScope.containerOf(context);
          if (desktop) ref.watch(desktopVideoProvider);
          return MaterialApp(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  key: const Key('stage-slot'),
                  width: 480,
                  height: 270,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: rig.stageShown,
                    builder: (_, shown, _) => shown
                        ? const YoutubeWatchStage(channelId: 'call-1')
                        : const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
  await tester.pump();
  rig.rooms.add(_room(playing: playing));
  await tester.pump();
  await tester.pump();
  return rig;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _enter = find.byTooltip('Full screen');
final _exit = find.bySemanticsLabel(YoutubeWatchFullscreen.closeLabel);

void main() {
  testWidgets('over a webview the control has a row above the picture', (
    tester,
  ) async {
    await _pump(tester);
    final picture = tester.getRect(find.byKey(const Key('fake-player-2')));
    final button = tester.getRect(_enter);
    final stage = tester.getRect(find.byKey(const Key('stage-slot')));
    expect(button.bottom, lessThanOrEqualTo(picture.top));
    expect(button.right, closeTo(stage.right - AppSpacing.s4, 8));
    expect(picture.width, stage.width);
  });

  testWidgets('it opens the route with the dock and the bot controls', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await tester.tap(_enter);
    await _settle(tester);
    expect(_exit, findsOneWidget);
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
    await _settle(tester);
  });

  testWidgets('over a webview the header and dock stay up with no pointer', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(_enter);
    await _settle(tester);
    await tester.pump(const Duration(seconds: 10));
    expect(_exit, findsOneWidget);
    expect(find.byTooltip('Play or pause'), findsOneWidget);
    await tester.tap(_exit);
    await _settle(tester);
    expect(_exit, findsNothing);
  });

  testWidgets('Escape leaves and the slot plays again', (tester) async {
    await _pump(tester);
    await tester.tap(_enter);
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(_exit, findsNothing);
    expect(find.byKey(const Key('fake-player-4')), findsOneWidget);
    expect(_enter, findsOneWidget);
  });

  testWidgets('each switch lands the new player on the room moment', (
    tester,
  ) async {
    final rig = await _pump(tester);
    expect(rig.opened, [const Duration(seconds: 30)]);
    rig.now = _t0.add(const Duration(seconds: 40));
    await tester.tap(_enter);
    await _settle(tester);
    expect(rig.opened.last, const Duration(seconds: 70));
    rig.now = _t0.add(const Duration(seconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(rig.opened.last, const Duration(seconds: 130));
    expect(rig.players.last.plays, greaterThan(0));
    expect(rig.released, 2);
  });

  testWidgets('a paused room is not played by the fresh embed autoplaying', (
    tester,
  ) async {
    final rig = await _pump(tester, playing: false);
    await tester.tap(_enter);
    await _settle(tester);
    final fresh = rig.players.last..emit(const VideoPlaying());
    await tester.pump();
    expect(fresh.plays, 0);
    expect(fresh.pauses, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
  });

  testWidgets('watching on your own carries into the route and back', (
    tester,
  ) async {
    final rig = await _pump(tester);
    rig.players[1].emit(const VideoPlaying());
    rig.now = _t0.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    rig.players[1].emit(const VideoPaused());
    await tester.pump();
    expect(find.text('Rejoin the room'), findsOneWidget);

    rig.players[1].reported = const Duration(seconds: 55);
    await tester.tap(_enter);
    await _settle(tester);
    expect(rig.opened.last, const Duration(seconds: 55));
    expect(find.text('Rejoin the room'), findsOneWidget);
    final fresh = rig.players.last..emit(const VideoPlaying());
    await tester.pump();
    expect(fresh.pauses, greaterThan(0), reason: 'the autoplay is held off');
    final plays = fresh.plays;
    await tester.tap(find.text('Rejoin the room'));
    await tester.pump();
    expect(fresh.plays, plays + 1);
    expect(find.text('Rejoin the room'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
  });

  testWidgets('the stage going away pops the route and drops the hold', (
    tester,
  ) async {
    final rig = await _pump(tester);
    await tester.tap(_enter);
    await _settle(tester);
    expect(_exit, findsOneWidget);
    rig.stageShown.value = false;
    await _settle(tester);
    expect(_exit, findsNothing);
    expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    expect(rig.port.fullScreen, isFalse);
  });

  testWidgets('pinned, the header, picture and dock each have a row', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(_enter);
    await _settle(tester);
    final header = tester.getRect(_exit);
    final picture = tester.getRect(find.byKey(const Key('fake-player-3')));
    final dock = tester.getRect(find.byKey(FullscreenVideoDock.dockKey));
    expect(header.bottom, lessThanOrEqualTo(picture.top));
    expect(dock.top, greaterThanOrEqualTo(picture.bottom));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
  });

  testWidgets('the route is up at once, with no animation to wait on', (
    tester,
  ) async {
    await _pump(tester);
    await tester.tap(_enter);
    await tester.pump();
    await tester.pump();
    final route = ModalRoute.of(tester.element(_exit))!;
    expect(route.animation!.value, 1);
    expect(route.transitionDuration, Duration.zero);
    expect(route.reverseTransitionDuration, Duration.zero);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
  });

  testWidgets('the window leaving fullscreen removes the route, not a menu', (
    tester,
  ) async {
    final rig = await _pump(tester, desktop: true);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 400));
    await mouse.moveTo(const Offset(610, 400));
    await _settle(tester);
    await tester.tap(_enter);
    await _settle(tester);
    unawaited(
      showDialog<void>(
        context: tester.element(_exit),
        builder: (_) => const AlertDialog(content: Text('a menu')),
      ),
    );
    await _settle(tester);
    rig.port.emit(DesktopWindowEventKind.leaveFullScreen);
    await _settle(tester);
    expect(_exit, findsNothing);
    expect(find.text('a menu'), findsOneWidget);
    expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
  });

  testWidgets(
    'a second tap while the position is read starts no second player',
    (tester) async {
      final gate = Completer<void>();
      final rig = await _pump(tester, positionGate: gate);
      rig.players[1].emit(const VideoPlaying());
      rig.now = _t0.add(const Duration(seconds: 4));
      await tester.pump(const Duration(seconds: 4));
      rig.players[1].emit(const VideoPaused());
      await tester.pump();
      await tester.tap(_enter);
      await tester.tap(_enter);
      gate.complete();
      await _settle(tester);
      expect(rig.opened, hasLength(2));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
    },
  );

  testWidgets('playing on your own carries over playing, still on your own', (
    tester,
  ) async {
    final rig = await _pump(tester, playing: false);
    rig.players[1].emit(const VideoPlaying());
    await tester.pump();
    rig.now = _t0.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    rig.players[1].emit(const VideoPlaying());
    await tester.pump();
    expect(find.text('Rejoin the room'), findsOneWidget);
    await tester.tap(_enter);
    await _settle(tester);
    final fresh = rig.players.last..emit(const VideoPlaying());
    await tester.pump();
    expect(fresh.pauses, 0);
    expect(find.text('Rejoin the room'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
  });

  testWidgets('a locked phone keeps the band above the dock and its inset', (
    tester,
  ) async {
    final rig = await _pump(tester, desktop: true, locked: true);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 400));
    await mouse.moveTo(const Offset(610, 400));
    await _settle(tester);
    rig.players.first.emit(const VideoPlaying());
    rig.now = _t0.add(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    rig.players.first.emit(const VideoPaused());
    await tester.pump();
    await tester.tap(_enter);
    await _settle(tester);
    final band = tester.getRect(find.text('Rejoin the room'));
    final handle = tester.getRect(find.byTooltip('Hide controls'));
    expect(band.bottom, lessThanOrEqualTo(handle.top));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
  });

  group('on desktop', () {
    testWidgets('the control reveals on hover and the route holds the window', (
      tester,
    ) async {
      final rig = await _pump(tester, desktop: true);
      expect(_enter, findsNothing);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await _settle(tester);
      await tester.tap(_enter);
      await _settle(tester);
      expect(_exit, findsOneWidget);
      expect(rig.port.fullScreen, isTrue);
      expect(rig.container.read(fullscreenVideoActiveProvider), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(rig.port.fullScreen, isFalse);
      expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    });

    testWidgets('the page fullscreen inside the route ends with the route', (
      tester,
    ) async {
      final rig = await _pump(tester, desktop: true);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await _settle(tester);
      await tester.tap(_enter);
      await _settle(tester);
      final player = rig.players.first;
      player.emit(const VideoFullscreenChanged(on: true));
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(player.fullscreenExits, greaterThan(0));
      player.emit(const VideoFullscreenChanged(on: false));
      await _settle(tester);
      expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    });

    testWidgets('the window leaving fullscreen pops the route', (tester) async {
      final rig = await _pump(tester, desktop: true);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: const Offset(600, 400));
      await mouse.moveTo(const Offset(610, 400));
      await _settle(tester);
      await tester.tap(_enter);
      await _settle(tester);
      rig.port.emit(DesktopWindowEventKind.leaveFullScreen);
      await _settle(tester);
      expect(_exit, findsNothing);
      expect(rig.container.read(fullscreenVideoActiveProvider), isFalse);
    });
  });
}
