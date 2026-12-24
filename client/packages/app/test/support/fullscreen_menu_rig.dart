// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The full screen view over a bot's film, a mouse that walks into its menus,
/// and the finders the menu tests share.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/members/providers/bot_ui_uses.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/watch_room.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/youtube_watch_fullscreen.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/widgets/name_label.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../features/voice/voice_controller_harness.dart';
import 'fake_voice.dart';
import 'watch_player_rig.dart' show playerBot, playerSession;

/// A film has sound, which puts the volume pill in the view beside the dock.
class _Session extends FakeSession {
  bool sound = true;

  @override
  bool hasScreenAudio(String identity) => sound;
}

class MenuRig {
  final events = StreamController<api.ServerEvent>.broadcast();
  final session = _Session();
  final uses = <String?>[];
  Map<String, Object?> watch = playerSession();
}

const menuSharer = VoiceParticipant(
  identity: 'jelly',
  name: 'Jellyfin',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: true,
);

Future<MenuRig> openMenuView(
  WidgetTester tester, {
  Size window = const Size(1920, 1080),
  bool bot = true,
  bool youtube = false,
  bool pinned = true,
  bool sound = true,
  TextScaler? textScaler,
}) async {
  // The soundboard sits in More until pinned; pinned it has a dock button of its own.
  SharedPreferences.setMockInitialValues({
    'slimm.voice.dock_pinned': [if (pinned) 'soundboard'],
  });
  tester.view.physicalSize = window;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final rig = MenuRig()..session.sound = sound;
  addTearDown(rig.events.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        liveEventsProvider.overrideWithValue(rig.events.stream),
        watchClockProvider.overrideWithValue(
          () => DateTime.fromMillisecondsSinceEpoch(12000),
        ),
        myChannelPermissionsProvider(
          'call-1',
        ).overrideWithValue(Perm.speak | Perm.useSoundboard),
        apiProvider.overrideWith((ref) {
          final client = testApi((http.Request request) async {
            if (request.method == 'POST') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              if (body['entry_id'] != null) {
                rig.uses.add(body['option_id'] as String?);
              }
              return http.Response(
                jsonEncode({'id': body['id'], 'created_at': 1}),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            if (request.url.path == '/soundboard') {
              return http.Response('[]', 200);
            }
            return http.Response(
              jsonEncode(rig.watch),
              200,
              headers: {'content-type': 'application/json'},
            );
          });
          ref.onDispose(client.close);
          return client;
        }),
        voiceControllerProvider.overrideWith(
          (ref) => FakeVoiceController(
            ref,
            recording: true,
            session: rig.session,
            initial: const VoiceState(
              channelId: 'call-1',
              state: VoiceSessionState.connected,
              participants: [menuSharer],
            ),
          ),
        ),
        channelBotUiProvider(
          'call-1',
        ).overrideWith((ref) async => bot ? [playerBot] : const []),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        builder: textScaler == null
            ? null
            : (context, child) => MediaQuery(
                data: MediaQueryData.fromView(
                  View.of(context),
                ).copyWith(textScaler: textScaler),
                child: child!,
              ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => youtube
                ? Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => YoutubeWatchFullscreen(
                        view: const SizedBox.expand(),
                        botUserId: 'jelly',
                        title: menuViewTitle,
                        localAt: ValueNotifier(null),
                        onRejoin: () {},
                        pinned: false,
                      ),
                    ),
                  )
                : showFullscreenVideo(
                    context,
                    identity: 'jelly',
                    label: menuViewTitle,
                    kind: FullscreenVideoKind.screenShare,
                  ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await settleMenu(tester);
  return rig;
}

const menuViewTitle = "Jellyfin's screen";

Future<void> settleMenu(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Long past the idle delay and the dock's own hide delay.
Future<void> lingerMenu(WidgetTester tester) async {
  for (var i = 0; i < 14; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

class MenuMouse {
  MenuMouse(this.tester, this.gesture);

  static Future<MenuMouse> over(WidgetTester tester) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: const Offset(400, 300));
    await gesture.moveTo(const Offset(410, 300));
    final mouse = MenuMouse(tester, gesture)..at = const Offset(410, 300);
    await settleMenu(tester);
    return mouse;
  }

  final WidgetTester tester;
  final TestGesture gesture;
  Offset at = Offset.zero;

  /// Moves in steps small enough to cross every region on the way, as a hand does.
  Future<void> walk(Offset to) async {
    final from = at;
    final steps = ((to - from).distance / 6).ceil();
    for (var i = 1; i <= steps; i++) {
      await gesture.moveTo(Offset.lerp(from, to, i / steps)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    at = to;
  }

  Future<void> click(Finder on) async {
    await walk(tester.getCenter(on));
    await gesture.down(at);
    await gesture.up();
    await settleMenu(tester);
  }
}

final anyMenu = find.bySubtype<AppMenu>();
final captionsChip = find.byTooltip('Captions');
// A share's header is a [NameLabel], which cuts into two texts of its own; the YouTube header is one plain text.
final menuViewHeader = find.byWidgetPredicate(
  (w) =>
      (w is NameLabel && w.label == menuViewTitle) ||
      (w is Text &&
          w.data == menuViewTitle &&
          w.textWidthBasis != TextWidthBasis.longestLine),
);
final menuDock = find.byKey(FullscreenVideoDock.dockKey);

bool cursorHidden() =>
    RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) ==
    SystemMouseCursors.none;

/// Opens [chip]'s menu, walks into it, waits, and expects everything still up.
Future<MenuMouse> reachIntoMenu(WidgetTester tester, Finder chip) async {
  final mouse = await MenuMouse.over(tester);
  await mouse.click(chip);
  expect(anyMenu, findsOneWidget);
  final menu = tester.getRect(anyMenu);
  await mouse.walk(menu.center);
  await lingerMenu(tester);
  // At least one: walking over a submenu row opens its panel too.
  expect(anyMenu.hitTestable(), findsWidgets);
  expect(menuDock.hitTestable(), findsOneWidget, reason: 'the dock stays');
  expect(menuViewHeader, findsOneWidget, reason: 'the view keeps its controls');
  return mouse;
}

api.WatchTick watchTick({required int revision}) => api.WatchTick(
  channelId: 'call-1',
  botUserId: 'jelly',
  ended: false,
  itemId: 'item-1',
  playing: false,
  positionMs: 5025000,
  sampledAtMs: 13000,
  epoch: 1,
  revision: revision,
);
