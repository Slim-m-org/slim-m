// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The volume set on one video in a message is the volume of the next one and
/// of every other one on screen, and it outlives the app.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/attachment_video_player.dart';
import 'package:slimm_app/src/features/voice/widgets/video_playback_controls.dart';
import 'package:slimm_design_system/design_system.dart';

import 'attachment_video_fakes.dart';
import 'attachment_video_rig.dart';

final _a = videoOf('a', width: 1280, height: 720);
final _b = videoOf('b', width: 1280, height: 720);

Widget _app(VideoRig rig, ValueNotifier<List<api.Attachment>> videos) =>
    ProviderScope(
      key: ObjectKey(rig),
      overrides: rig.overrides,
      child: AppTouchTargets(
        enabled: false,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 400,
                child: ValueListenableBuilder(
                  valueListenable: videos,
                  builder: (context, shown, _) => Column(
                    children: [
                      for (final video in shown)
                        AttachmentVideoPlayer(
                          key: ValueKey(video.id),
                          attachment: video,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

Finder get _sliders => find.byWidgetPredicate(
  (w) => w is AppSlider && w.semanticLabel == 'Volume',
);

double _shown(WidgetTester tester, [int index = 0]) =>
    tester.widget<AppSlider>(_sliders.at(index)).value;

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// Brings the bar of video [index] up and takes hold of its volume slider,
/// [share] of the way along.
Future<TestGesture> _hold(
  WidgetTester tester,
  double share, [
  int index = 0,
]) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: Offset.zero);
  final track = tester.getRect(_sliders.at(index)).deflate(20);
  await mouse.moveTo(track.center);
  await _settle(tester);
  await mouse.down(Offset(track.left + track.width * share, track.center.dy));
  await tester.pump();
  return mouse;
}

Future<void> _letGo(WidgetTester tester, TestGesture mouse) async {
  await mouse.up();
  await _settle(tester);
  await mouse.removePointer();
  await _settle(tester);
}

Future<void> _tapButton(WidgetTester tester, String label) async {
  final button = find.byWidgetPredicate(
    (w) => w is AppIconButton && w.semanticLabel == label,
  );
  tester.widget<AppIconButton>(button.first).onPressed!();
  await _settle(tester);
}

void main() {
  setUpAll(MediaKit.ensureInitialized);

  testWidgets('the next video starts at the volume set on the one before', (
    tester,
  ) async {
    final rig = VideoRig(controls: true);
    final videos = ValueNotifier([_a]);
    addTearDown(videos.dispose);
    await tester.pumpWidget(_app(rig, videos));
    await _settle(tester);

    final mouse = await _hold(tester, 0.25);
    await _letGo(tester, mouse);
    final set = rig.players.single.state.volume;
    expect(set, inInclusiveRange(1, 60));

    videos.value = [_b];
    await _settle(tester);

    final next = rig.players.last;
    expect(rig.players, hasLength(2));
    expect(next.state.volume, set);
    expect(_shown(tester), set);
    expect(next.lifecycle, [
      'volume ${set.round()}',
      'open',
    ], reason: 'set before the file opens, so nothing is heard at full volume');
  });

  testWidgets('a volume set on one video is heard and shown on the others', (
    tester,
  ) async {
    final rig = VideoRig(controls: true);
    final videos = ValueNotifier([_a, _b]);
    addTearDown(videos.dispose);
    await tester.pumpWidget(_app(rig, videos));
    await _settle(tester);

    final mouse = await _hold(tester, 0.3);
    await _letGo(tester, mouse);

    final [first, second] = rig.players;
    expect(first.state.volume, lessThan(70));
    expect(second.state.volume, first.state.volume);
    expect(_shown(tester, 1), _shown(tester));
  });

  testWidgets('muting one mutes the others, and unmuting brings the level '
      'back even after a drag down to nothing', (tester) async {
    final rig = VideoRig(controls: true);
    final videos = ValueNotifier([_a, _b]);
    addTearDown(videos.dispose);
    await tester.pumpWidget(_app(rig, videos));
    await _settle(tester);
    var mouse = await _hold(tester, 0.6);
    await _letGo(tester, mouse);
    final level = rig.players.first.state.volume;

    await _tapButton(tester, 'Mute');
    expect([for (final p in rig.players) p.state.volume], [0, 0]);
    await _tapButton(tester, 'Unmute');
    expect([for (final p in rig.players) p.state.volume], [level, level]);

    mouse = await _hold(tester, 0.6);
    for (var i = 0; i < 12; i++) {
      await mouse.moveBy(const Offset(-6, 0));
      await tester.pump();
    }
    await _letGo(tester, mouse);
    expect(rig.players.first.state.volume, 0);

    await _tapButton(tester, 'Unmute');
    expect(rig.players.first.state.volume, closeTo(level, 4));
  });

  testWidgets('the level is stored when the slider is let go, not on the way, '
      'and a restart starts from it', (tester) async {
    final rig = VideoRig(controls: true);
    final videos = ValueNotifier([_a]);
    addTearDown(videos.dispose);
    await tester.pumpWidget(_app(rig, videos));
    await _settle(tester);
    final prefs = await SharedPreferences.getInstance();

    final mouse = await _hold(tester, 0.8);
    for (var i = 0; i < 5; i++) {
      await mouse.moveBy(const Offset(-3, 0));
      await tester.pump();
    }
    expect(rig.players.single.state.volume, lessThan(100));
    expect(prefs.getKeys(), isEmpty);
    await _letGo(tester, mouse);
    expect(prefs.getKeys(), isNotEmpty);
    final set = rig.players.single.state.volume;

    final after = VideoRig(controls: true);
    await tester.pumpWidget(_app(after, videos));
    await _settle(tester);
    expect(after.players.single.state.volume, set);
    expect(_shown(tester), set);
  });

  testWidgets('full screen keeps the shared volume and changes it too', (
    tester,
  ) async {
    final player = FakePlayer();
    Widget frame({required bool isFullscreen}) => SizedBox(
      width: 400,
      height: 225,
      child: VideoPlaybackControls(
        player: player,
        isFullscreen: isFullscreen,
        onToggleFullscreen: () {},
        child: const ColoredBox(color: Colors.black),
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        child: AppTouchTargets(
          enabled: false,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(
              body: Column(
                children: [
                  frame(isFullscreen: false),
                  frame(isFullscreen: true),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await _settle(tester);

    final mouse = await _hold(tester, 0.3, 1);
    await _letGo(tester, mouse);

    expect(player.state.volume, lessThan(70));
    expect(_shown(tester), _shown(tester, 1));
  });
}
