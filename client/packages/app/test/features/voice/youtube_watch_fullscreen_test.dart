// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The YouTube party's own full screen: the control sits where a stream tile's
/// does, it opens a route with the call dock and the bot's controls, Escape
/// leaves, and the room's moment survives each switch.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/features/video/providers/embedded_video_player.dart';
import 'package:slimm_app/src/features/video/providers/video_host_capability.dart';
import 'package:slimm_app/src/features/video/providers/watch_video_host.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/watch_room.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/youtube_watch_fullscreen.dart';
import 'package:slimm_app/src/features/voice/widgets/youtube_watch_stage.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import '../video/fake_video_player.dart';
import 'voice_controller_harness.dart';

final _t0 = DateTime.utc(2026, 11, 20, 20);

WatchRoom _room() => WatchRoom(
  botUserId: 'yt',
  provider: api.WatchProvider.youtube,
  itemId: 'dQw4w9WgXcQ',
  title: 'A Clip',
  playing: true,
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
  int released = 0;
}

Future<_Rig> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1200, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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
    final player = FakeVideoPlayer();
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

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        watchClockProvider.overrideWithValue(() => _t0),
        videoHostKindProvider.overrideWith((ref) async => VideoHostKind.inline),
        watchVideoFactoryProvider.overrideWith((ref, kind) => factory),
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
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 480,
              height: 270,
              child: YoutubeWatchStage(channelId: 'call-1'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  rig.rooms.add(_room());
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

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('the control sits at the top right of the tile', (tester) async {
    await _pump(tester);
    final tile = tester.getRect(find.byKey(const Key('fake-player-1')));
    final button = tester.getRect(_enter);
    expect(button.right, closeTo(tile.right - AppSpacing.s8, 1));
    expect(button.top, closeTo(tile.top + AppSpacing.s8, 1));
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
    expect(find.byKey(const Key('fake-player-2')), findsOneWidget);
    expect(
      find.byKey(const Key('fake-player-1')),
      findsNothing,
      reason: 'one picture plays, never the slot and the route together',
    );
    expect(rig.released, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    await _unmount(tester);
  });

  testWidgets('Escape leaves and the slot plays again', (tester) async {
    await _pump(tester);
    await tester.tap(_enter);
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(_exit, findsNothing);
    expect(find.byKey(const Key('fake-player-3')), findsOneWidget);
    expect(_enter, findsOneWidget);
  });

  testWidgets('the close button leaves too', (tester) async {
    await _pump(tester);
    await tester.tap(_enter);
    await _settle(tester);
    await tester.tap(_exit);
    await _settle(tester);
    expect(_exit, findsNothing);
  });

  testWidgets('each switch lands the new player on the room moment', (
    tester,
  ) async {
    final rig = await _pump(tester);
    expect(rig.opened, [const Duration(seconds: 30)]);
    await tester.tap(_enter);
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(rig.opened, everyElement(const Duration(seconds: 30)));
    expect(rig.opened, hasLength(3));
    rig.players.last.emit(const VideoReady());
    await tester.pump();
    expect(rig.players.last.plays, greaterThan(0));
    expect(rig.released, 2);
  });
}
