// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Our own share where its preview would mirror: the panel on the call stage,
/// in full screen, on the canvas and in a pop-out, at a phone and a desktop
/// width in both themes. PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/canvas/screens/canvas_pane.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/own_share_preview.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_rtc/rtc.dart';

import '../features/canvas/canvas_pane_harness.dart';
import '../features/voice/voice_snapshot_fixtures.dart';
import '../support/menu_gestures.dart';
import '../support/mid_flight_capture.dart';
import '../ui_snapshot_support.dart';

VoiceParticipant _me(ShareSurface surface) => VoiceParticipant(
  identity: 'user-nick',
  name: 'Nick',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: true,
  shareSurface: surface,
);

const _ada = VoiceParticipant(
  identity: 'user-ada',
  name: 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
);

List<Override> _share(
  OwnSharePreview preview, {
  String channelId = 'c-main',
  ShareSurface surface = ShareSurface.screen,
  SharePauseState pause = SharePauseState.none,
}) => [
  ownSharePreviewProvider.overrideWithValue(preview),
  voiceControllerProvider.overrideWith(
    (ref) => SnapshotVoiceController(
      ref,
      VoiceState(
        channelId: channelId,
        state: VoiceSessionState.connected,
        participants: [_me(surface), _ada],
        screenSharing: true,
        sharePause: pause,
        connectedAt: DateTime.now().subtract(const Duration(minutes: 12)),
      ),
    ),
  ),
];

const _sizes = {'1280': Size(1280, 800), '390': Size(390, 844)};

void _view(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _capture(
  WidgetTester tester,
  String name,
  List<Override> overrides, {
  required Size size,
  String? title,
  Widget? page,
  Future<void> Function()? then,
}) async {
  _view(tester, size);
  final fixture = await fixtureContainer(extraOverrides: overrides);
  await withFixtureTeardown(tester, fixture, () async {
    final router = fixtureRouter('/channels/c-main');
    Widget build(String theme) => UncontrolledProviderScope(
      container: fixture.container,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: page == null
            ? MaterialApp.router(
                debugShowCheckedModeBanner: false,
                theme: snapshotThemeData(theme),
                routerConfig: router,
                builder: appChromeBuilder,
              )
            : MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: snapshotThemeData(theme),
                home: page,
              ),
      ),
    );
    await tester.pumpWidget(build('dark'));
    await _settle(tester);
    await checkDarkThenLight(tester, build, (theme) async {
      if (title != null) expect(find.text(title), findsOneWidget);
      await then?.call();
      await expectSettled(tester, '$name-$theme', allowNoText: true);
      await writeSnapshot(tester, '$name-$theme');
      expect(tester.takeException(), isNull);
      if (then != null) {
        await tester.tapAt(const Offset(5, 5));
        await _settle(tester);
      }
    });
  });
}

const _here = "You're sharing this screen";
const _unsure = "You're sharing a screen";

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: label, value: size) in _sizes.entries) {
    testWidgets('the stage at $label', (tester) async {
      await _capture(
        tester,
        'own-share-stage-$label',
        _share(OwnSharePreview.mirrors),
        size: size,
        title: _here,
      );
    });

    testWidgets('the stage that cannot tell at $label', (tester) async {
      await _capture(
        tester,
        'own-share-stage-unsure-$label',
        _share(OwnSharePreview.mayMirror),
        size: size,
        title: _unsure,
      );
    });

    for (final (name, preview, title) in const [
      ('', OwnSharePreview.mirrors, _here),
      ('-unsure', OwnSharePreview.mayMirror, _unsure),
      ('-anyway', OwnSharePreview.anyway, 'Hide preview'),
    ]) {
      testWidgets('full screen$name at $label', (tester) async {
        await _capture(
          tester,
          'own-share-fullscreen$name-$label',
          _share(preview),
          size: size,
          title: title,
          page: const FullscreenVideoView(
            identity: 'user-nick',
            label: 'Your screen',
            kind: FullscreenVideoKind.screenShare,
          ),
        );
      });
    }

    testWidgets('the canvas at $label', (tester) async {
      await _canvas(tester, 'own-share-canvas-$label', size);
    });
  }

  testWidgets('a paused share', (tester) async {
    await _capture(
      tester,
      'own-share-stage-paused-1280',
      _share(OwnSharePreview.mirrors, pause: SharePauseState.paused),
      size: _sizes['1280']!,
      title: 'Share paused',
    );
  });

  testWidgets('a window that may be ours', (tester) async {
    await _capture(
      tester,
      'own-share-stage-window-1280',
      _share(OwnSharePreview.mayMirror, surface: ShareSurface.window),
      size: _sizes['1280']!,
      title: "You're sharing a window",
    );
  });

  testWidgets('the preview shown anyway, with its menu', (tester) async {
    await _capture(
      tester,
      'own-share-stage-anyway-1280',
      _share(OwnSharePreview.anyway),
      size: _sizes['1280']!,
      then: () async {
        await rightClickMenu(
          tester,
          find.byKey(const Key('share-stage-user-nick')),
        );
        expect(find.text('Hide preview'), findsOneWidget);
      },
    );
  });

  testWidgets('another monitor keeps its preview', (tester) async {
    await _capture(
      tester,
      'own-share-stage-elsewhere-1280',
      _share(OwnSharePreview.clear),
      size: _sizes['1280']!,
    );
  });

  testWidgets('a pop-out', (tester) async {
    await _capture(
      tester,
      'own-share-popout',
      _share(OwnSharePreview.clear),
      size: const Size(480, 270),
      title: _unsure,
      page: const PopOutWindowView(
        feed: (identity: 'user-nick', name: 'Nick', kind: FeedKind.screenShare),
      ),
    );
  });
}

Future<void> _canvas(WidgetTester tester, String name, Size size) async {
  SharedPreferences.setMockInitialValues({});
  _view(tester, size);
  final fixture = CanvasPaneFixture();
  final container = fixture.container(
    extraOverrides: [
      channelJoinMutedProvider.overrideWithValue((_) async => false),
      ..._share(OwnSharePreview.mayMirror, channelId: 'c1'),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  container.read(canvasOpenProvider.notifier).state = 'c1';
  Widget build(String theme) => UncontrolledProviderScope(
    container: container,
    child: RepaintBoundary(
      key: snapshotBoundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: snapshotThemeData(theme),
        home: const Scaffold(body: CanvasPane(channelId: 'c1')),
      ),
    ),
  );
  await tester.pumpWidget(build('dark'));
  await _settle(tester);
  await checkDarkThenLight(tester, build, (theme) async {
    expect(find.text(_unsure), findsOneWidget);
    await expectSettled(tester, '$name-$theme', allowNoText: true);
    await writeSnapshot(tester, '$name-$theme');
    expect(tester.takeException(), isNull);
  });
}
