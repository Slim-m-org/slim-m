// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share by somebody with a very long name, on its stage and full screen, on a phone
/// upright and turned and on a desktop window, at text scale 1 and 2. PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_feed.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_control_pill.dart';
import 'package:slimm_app/src/providers/phone_landscape.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_rtc/rtc.dart';

import '../support/fake_sync.dart';
import '../support/fake_voice.dart';
import '../ui_snapshot_support.dart';
import '../features/voice/fake_voice_session.dart';

const _me = VoiceParticipant(
  identity: 'me',
  name: 'Me',
  isSpeaking: false,
  isMuted: false,
  isLocal: true,
  isScreenSharing: false,
);
const _long = 'MIKELLEKLELKEKLELKEKLEKLEKLEKKELEKMREKLRLKERLEKRLEKLRELELKLEK';

const _ada = VoiceParticipant(
  identity: 'u-ada',
  name: _long,
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: true,
);

ScreenAnnotationFeed _feed({required bool allowed}) =>
    ScreenAnnotationFeed(
      selfId: () => 'me',
      callChannelId: () => 'call',
      callMembers: () => const ['me', 'u-ada'],
    )..handle(
      api.CanvasScreenAnnotation(
        channelId: 'call',
        userId: 'u-ada',
        targetUserId: 'u-ada',
        kind: 'consent',
        points: [],
        ended: false,
        allowed: allowed,
        stamps: true,
        aspect: 16 / 9,
      ),
    );

class _Orientation extends OrientationChannel {
  _Orientation() : super(channel: const MethodChannel('test/orientation'));

  @override
  Future<bool> allowLandscape(bool allowed) async => true;
}

ProviderContainer _container({required bool allowed}) => ProviderContainer(
  overrides: [
    screenAnnotationFeedProvider.overrideWithValue(_feed(allowed: allowed)),
    voiceParticipantsProvider.overrideWithValue(const [_me, _ada]),
    voiceFlagsProvider.overrideWithValue(const VoiceFlags(channelId: 'call')),
    syncControllerProvider.overrideWith(NoopSyncController.new),
    orientationChannelProvider.overrideWithValue(_Orientation()),
    serverInfoProvider.overrideWith(
      (ref) async => api.Version.fromJson({
        'name': 'slim-m',
        'version': '0.161.0',
        'protocol': 1,
        'capabilities': ['screen_stamps'],
      }),
    ),
    voiceControllerProvider.overrideWith(
      (ref) => FakeVoiceController(
        ref,
        session: FakeSession(),
        initial: const VoiceState(
          channelId: 'call',
          state: VoiceSessionState.connected,
          participants: [_me, _ada],
        ),
      ),
    ),
  ],
);

/// The tile the app gives a share on a screen this size.
Size _tile(String size) => switch (size) {
  'phone' => const Size(358, 201),
  'turned' => const Size(231, 130),
  'narrow' => const Size(480, 270),
  _ => const Size(1000, 620),
};

Widget _control(String label) => StreamControlPill(
  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
  child: Text(label),
);

void main() {
  setUpAll(loadRealFonts);

  for (final (size, extent, inset) in [
    ('narrow', const Size(768, 1024), FakeViewPadding.zero),
    ('desktop', const Size(1280, 800), FakeViewPadding.zero),
    ('phone', const Size(390, 844), const FakeViewPadding(top: 47, bottom: 34)),
    (
      'turned',
      const Size(844, 390),
      const FakeViewPadding(left: 47, right: 47, bottom: 21),
    ),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final view in ['stage', 'drawing', 'full']) {
        final name = 'long-name-$view-$size-x${scale.toInt()}';
        testWidgets(name, (tester) async {
          tester.view.physicalSize = extent;
          tester.view.devicePixelRatio = 1;
          tester.view.padding = inset;
          addTearDown(tester.view.reset);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final container = _container(allowed: true);
          addTearDown(container.dispose);
          Widget build(String theme) => UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: snapshotThemeData(theme),
              builder: (_, child) =>
                  RepaintBoundary(key: snapshotBoundary, child: child),
              home: view != 'full'
                  ? Scaffold(
                      body: Center(
                        child: SizedBox.fromSize(
                          size: _tile(size),
                          child: ScreenShareStage(
                            sharerName: _long,
                            annotateSharerId: 'u-ada',
                            onExpand: () {},
                            stripVolume: _tile(size).width < 400
                                ? null
                                : (_) => _control('100%'),
                            stripQuality: (_) => _control('720p 27'),
                            child: const ColoredBox(color: Color(0xFFF2F2F2)),
                          ),
                        ),
                      ),
                    )
                  : Builder(
                      builder: (context) => TextButton(
                        onPressed: () => showFullscreenVideo(
                          context,
                          identity: 'u-ada',
                          label: "$_long's screen",
                          kind: FullscreenVideoKind.screenShare,
                        ),
                        child: const Text('open'),
                      ),
                    ),
            ),
          );
          Future<void> settle() async {
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 600));
          }

          await tester.pumpWidget(build('dark'));
          await settle();
          if (view == 'drawing') {
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await mouse.addPointer(location: Offset.zero);
            addTearDown(mouse.removePointer);
            await mouse.moveTo(tester.getCenter(find.byIcon(AppIcons.pen)));
            await mouse.down(tester.getCenter(find.byIcon(AppIcons.pen)));
            await mouse.up();
            await settle();
          }
          if (view == 'full') {
            await tester.tap(find.text('open'));
            await settle();
          }
          await checkDarkThenLight(tester, build, (theme) async {
            expect(tester.takeException(), isNull);
            await writeSnapshot(tester, '$name-$theme');
          });
          await tester.pump(const Duration(seconds: 6));
        });
      }
    }
  }
}
