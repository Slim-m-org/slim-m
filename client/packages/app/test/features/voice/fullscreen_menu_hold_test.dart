// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A menu opened from a full screen view or its dock stays while the pointer goes
/// to it, holds the view and the dock, and lets both go once it closes.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart';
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
import 'package:slimm_app/src/widgets/context_menu_region.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/fake_voice.dart';
import '../../support/watch_player_rig.dart' show playerBot, playerSession;
import 'voice_controller_harness.dart';

/// A film has sound, which puts the volume pill in the view beside the dock.
class _Session extends FakeSession {
  bool sound = true;

  @override
  bool hasScreenAudio(String identity) => sound;
}

class _Rig {
  final events = StreamController<api.ServerEvent>.broadcast();
  final session = _Session();
  final uses = <String?>[];
  Map<String, Object?> watch = playerSession();
}

const _jelly = VoiceParticipant(
  identity: 'jelly',
  name: 'Jellyfin',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: true,
);

Future<_Rig> _open(
  WidgetTester tester, {
  Size window = const Size(1920, 1080),
  bool bot = true,
  bool youtube = false,
  bool pinned = true,
  bool sound = true,
}) async {
  // The soundboard sits in More until pinned; pinned it has a dock button of its own.
  SharedPreferences.setMockInitialValues({
    'slimm.voice.dock_pinned': [if (pinned) 'soundboard'],
  });
  tester.view.physicalSize = window;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final rig = _Rig()..session.sound = sound;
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
              participants: [_jelly],
            ),
          ),
        ),
        channelBotUiProvider(
          'call-1',
        ).overrideWith((ref) async => bot ? [playerBot] : const []),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => youtube
                ? Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => YoutubeWatchFullscreen(
                        view: const SizedBox.expand(),
                        botUserId: 'jelly',
                        title: _title,
                        localAt: ValueNotifier(null),
                        onRejoin: () {},
                        pinned: false,
                      ),
                    ),
                  )
                : showFullscreenVideo(
                    context,
                    identity: 'jelly',
                    label: _title,
                    kind: FullscreenVideoKind.screenShare,
                  ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await _settle(tester);
  return rig;
}

const _title = "Jellyfin's screen";

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Long past the idle delay and the dock's own hide delay.
Future<void> _linger(WidgetTester tester) async {
  for (var i = 0; i < 14; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

class _Mouse {
  _Mouse(this.tester, this.gesture);

  static Future<_Mouse> over(WidgetTester tester) async {
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    await gesture.addPointer(location: const Offset(400, 300));
    await gesture.moveTo(const Offset(410, 300));
    final mouse = _Mouse(tester, gesture)..at = const Offset(410, 300);
    await _settle(tester);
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
    await _settle(tester);
  }
}

final _menu = find.bySubtype<AppMenu>();
final _captions = find.byTooltip('Captions');
final _header = find.text(_title);
final _dock = find.byKey(FullscreenVideoDock.dockKey);

bool _cursorHidden() =>
    RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) ==
    SystemMouseCursors.none;

/// Opens [chip]'s menu, walks into it, waits, and expects everything still up.
Future<_Mouse> _reachInto(WidgetTester tester, Finder chip) async {
  final mouse = await _Mouse.over(tester);
  await mouse.click(chip);
  expect(_menu, findsOneWidget);
  final menu = tester.getRect(_menu);
  await mouse.walk(menu.center);
  await _linger(tester);
  // At least one: walking over a submenu row opens its panel too.
  expect(_menu.hitTestable(), findsWidgets);
  expect(_dock.hitTestable(), findsOneWidget, reason: 'the dock stays');
  expect(_header, findsOneWidget, reason: 'the view keeps its controls');
  return mouse;
}

void main() {
  for (final window in const [Size(1920, 1080), Size(965, 700)]) {
    testWidgets('the captions menu can be reached and clicked at $window', (
      tester,
    ) async {
      final rig = await _open(tester, window: window);
      final mouse = await _reachInto(tester, _captions);
      await mouse.click(find.text('Off'));
      expect(rig.uses, ['off']);
      expect(_menu, findsNothing);
      await tester.pump(botUiUseTimeout);
      await _linger(tester);
      expect(_header, findsNothing, reason: 'let go once closed');
      expect(_captions.hitTestable(), findsNothing);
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
      await _open(tester);
      final chip = finder();
      if (chip.evaluate().isEmpty) {
        fail('no $name control in the full screen dock');
      }
      await _reachInto(tester, chip);
      // The first closes a submenu the pointer passed over, if it opened one.
      for (var i = 0; i < 2 && _menu.evaluate().isNotEmpty; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _settle(tester);
      }
      expect(_menu, findsNothing);
      expect(_dock, findsOneWidget, reason: 'Escape closed the menu alone');
      semantics.dispose();
    });
  }

  testWidgets('Escape with the pointer off the window lingers, then hides', (
    tester,
  ) async {
    await _open(tester);
    final mouse = await _reachInto(tester, _captions);
    await mouse.gesture.removePointer();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(_menu, findsNothing);
    expect(_header, findsOneWidget, reason: 'the usual delay first');
    await _linger(tester);
    expect(_header, findsNothing);
    expect(_captions.hitTestable(), findsNothing);
  });

  testWidgets('a click outside closes the menu and lets the view idle again', (
    tester,
  ) async {
    await _open(tester);
    final mouse = await _reachInto(tester, _captions);
    await mouse.walk(const Offset(300, 200));
    await mouse.gesture.down(mouse.at);
    await mouse.gesture.up();
    await _settle(tester);
    expect(_menu, findsNothing);
    await _linger(tester);
    expect(_header, findsNothing);
  });

  testWidgets('the cursor stays while a menu is open and hides after', (
    tester,
  ) async {
    await _open(tester);
    final mouse = await _reachInto(tester, _captions);
    await mouse.walk(const Offset(300, 200));
    await _linger(tester);
    expect(_cursorHidden(), isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _linger(tester);
    expect(_cursorHidden(), isTrue);
  });

  testWidgets('sound starting on the stream leaves an open menu alone', (
    tester,
  ) async {
    final rig = await _open(tester, sound: false);
    final mouse = await _reachInto(tester, _captions);
    expect(find.byIcon(AppIcons.speaker), findsNothing);
    rig.session.sound = true;
    // The view learns of the new track from the roster.
    final container = ProviderScope.containerOf(tester.element(_dock));
    (container.read(voiceControllerProvider.notifier) as FakeVoiceController)
        .update(
          (voice) =>
              voice.copyWith(participants: [_jelly.copyWith(isMuted: true)]),
        );
    await _settle(tester);
    expect(find.byIcon(AppIcons.speaker), findsOneWidget, reason: 'the pill');
    await mouse.walk(mouse.at + const Offset(2, 2));
    expect(_menu, findsOneWidget);
  });

  testWidgets('a folded dock stays folded when the controls come back', (
    tester,
  ) async {
    await _open(tester);
    final mouse = await _Mouse.over(tester);
    await mouse.click(find.byTooltip('Hide controls'));
    await mouse.walk(const Offset(400, 300));
    await _linger(tester);
    await mouse.walk(const Offset(500, 300));
    await _settle(tester);
    expect(_header, findsOneWidget);
    expect(_captions.hitTestable(), findsNothing);
  });

  testWidgets('an open menu follows the bot and survives hidden controls', (
    tester,
  ) async {
    final rig = await _open(tester);
    await _reachInto(tester, _captions);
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
    rig.events.add(_tick(revision: 2));
    await _settle(tester);
    expect(find.text('Deutsch'), findsOneWidget);
    expect(find.text('Francais'), findsNothing);
    expect(_header, findsOneWidget);
  });

  testWidgets('a control the bot withdraws takes its menu and lets go', (
    tester,
  ) async {
    final rig = await _open(tester);
    final mouse = await _reachInto(tester, _captions);
    final next = playerSession(revision: 2);
    (next['player']! as Map)['hidden_control_ids'] = ['jf-captions'];
    rig.watch = next;
    rig.events.add(_tick(revision: 2));
    await _settle(tester);
    expect(_menu, findsNothing);
    await mouse.gesture.removePointer();
    await _linger(tester);
    expect(_header, findsNothing);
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
    await _settle(tester);
    region.currentState!.close();
    await _settle(tester);
    expect(seen, ['shown true', 'pin true', 'shown false', 'pin false']);

    // A long press pins nothing, so its close must not let go of someone else's hold.
    seen.clear();
    await tester.longPress(find.text('target'));
    await _settle(tester);
    region.currentState!.close();
    await _settle(tester);
    expect(seen, ['shown true', 'shown false']);
  });

  testWidgets('a plain dock over a share with no bot is held too', (
    tester,
  ) async {
    await _open(tester, bot: false);
    final mouse = await _Mouse.over(tester);
    await mouse.click(find.byTooltip('Show controls'));
    await mouse.click(find.byTooltip('More'));
    await mouse.walk(tester.getRect(_menu).center);
    await _linger(tester);
    expect(_menu.hitTestable(), findsWidgets);
    expect(_dock.hitTestable(), findsOneWidget);
    expect(_header, findsOneWidget);
  });

  testWidgets('More keeps the view through its soundboard submenu', (
    tester,
  ) async {
    await _open(tester, pinned: false);
    final mouse = await _reachInto(tester, find.byTooltip('More'));
    await mouse.click(find.text('Soundboard'));
    await _linger(tester);
    expect(_menu.hitTestable(), findsWidgets);
    expect(_header, findsOneWidget);
  });

  testWidgets('the YouTube full screen holds for a menu as well', (
    tester,
  ) async {
    await _open(tester, youtube: true);
    final mouse = await _reachInto(tester, _captions);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await mouse.gesture.removePointer();
    await _linger(tester);
    expect(_header, findsNothing);
  });

  testWidgets('leaving full screen with a menu open leaves nothing held', (
    tester,
  ) async {
    await _open(tester);
    await _reachInto(tester, _captions);
    Navigator.of(tester.element(_dock), rootNavigator: true).pop();
    await _linger(tester);
    expect(_menu, findsNothing);
    expect(tester.takeException(), isNull);
  });
}

api.WatchTick _tick({required int revision}) => api.WatchTick(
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
