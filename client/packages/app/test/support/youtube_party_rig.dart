// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A YouTube party stage over fakes, shared by the party full screen tests.
library;

import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/features/video/providers/desktop_video.dart';
import 'package:slimm_app/src/features/video/providers/video_host_capability.dart';
import 'package:slimm_app/src/features/video/providers/watch_video_host.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/watch_room.dart';
import 'package:slimm_app/src/features/voice/widgets/youtube_watch_fullscreen.dart';
import 'package:slimm_app/src/features/voice/widgets/youtube_watch_stage.dart';
import 'package:slimm_app/src/providers/phone_landscape.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../desktop/support/desktop_shell_fixture.dart';
import '../desktop/support/fake_desktop_window_port.dart';
import 'fake_voice.dart';
import '../features/video/fake_video_player.dart';
import '../features/voice/voice_controller_harness.dart';

final partyT0 = DateTime.utc(2026, 11, 20, 20);

/// A player whose position answers only once the test lets it, like a webview round trip.
class GatedPlayer extends FakeVideoPlayer {
  GatedPlayer(this._gate);

  final Completer<void> _gate;

  @override
  Future<Duration> position() async {
    await _gate.future;
    return super.position();
  }
}

WatchRoom partyRoom({bool playing = true}) => WatchRoom(
  botUserId: 'yt',
  provider: api.WatchProvider.youtube,
  itemId: 'dQw4w9WgXcQ',
  title: 'A Clip',
  playing: playing,
  position: const Duration(seconds: 30),
  sampledAtMs: partyT0.millisecondsSinceEpoch,
  epoch: 1,
  ttl: const Duration(seconds: 30),
  clockOffset: Duration.zero,
);

const partyBot = api.ChannelBotUi(
  botUserId: 'yt',
  botUsername: 'youtube',
  botDisplayName: 'YouTube',
  messageMenu: [],
  callControls: [
    api.BotUiEntry(id: 'pause', label: 'Play or pause', icon: 'pause'),
  ],
);

class PartyRig {
  final players = <FakeVideoPlayer>[];
  final rooms = StreamController<WatchRoom?>.broadcast();
  final opened = <Duration>[];
  final autoplays = <bool>[];
  final port = FakeDesktopWindowPort();
  final stageShown = ValueNotifier<bool>(true);
  DateTime now = partyT0;
  int released = 0;
  late ProviderContainer container;
}

Future<PartyRig> pumpParty(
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
  final rig = PartyRig();
  addTearDown(rig.rooms.close);
  WatchVideoHandle factory(
    ProviderContainer container, {
    required String videoId,
    required Duration start,
    required String title,
    required void Function(Widget, void Function()) onShowFullscreen,
    required void Function() onHideFullscreen,
    bool autoplay = true,
  }) {
    final player = positionGate == null
        ? FakeVideoPlayer()
        : GatedPlayer(positionGate);
    rig.players.add(player);
    rig.opened.add(start);
    rig.autoplays.add(autoplay);
    return WatchVideoHandle(
      player: player,
      view: ColoredBox(
        key: Key('fake-player-${rig.players.length}'),
        color: Colors.red,
      ),
      load: (id, at, _, {autoplay = true}) =>
          player.load(id, start: at, autoplay: autoplay),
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
        channelBotUiProvider('call-1').overrideWith((ref) async => [partyBot]),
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
  rig.rooms.add(partyRoom(playing: playing));
  await tester.pump();
  await tester.pump();
  return rig;
}

Future<void> settleParty(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final partyEnter = find.byTooltip('Full screen');
final partyExit = find.bySemanticsLabel(YoutubeWatchFullscreen.closeLabel);
