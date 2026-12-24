// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The draw tools in the call dock over a full screen share, folded and open,
/// with the longest tool set, and the dock without them, on a desktop window and a phone at text scale 1
/// and 2. PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/providers/screen_annotate_tool.dart';
import 'package:slimm_app/src/features/screen_overlay/providers/screen_annotation_feed.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/providers/server_info.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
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
const _ada = VoiceParticipant(
  identity: 'u-ada',
  name: 'Ada',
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

ProviderContainer _container({required bool allowed}) => ProviderContainer(
  overrides: [
    screenAnnotationFeedProvider.overrideWithValue(_feed(allowed: allowed)),
    voiceParticipantsProvider.overrideWithValue(const [_me, _ada]),
    voiceFlagsProvider.overrideWithValue(const VoiceFlags(channelId: 'call')),
    syncControllerProvider.overrideWith(NoopSyncController.new),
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

void main() {
  setUpAll(loadRealFonts);

  for (final (size, extent) in [
    ('desktop', const Size(1280, 800)),
    ('phone', const Size(390, 844)),
  ]) {
    for (final scale in [1.0, 2.0]) {
      for (final state in ['folded', 'open', 'no-tools']) {
        final tools = state != 'no-tools';
        final name = 'dock-draw-tools-$size-x${scale.toInt()}-$state';
        testWidgets(name, (tester) async {
          tester.view.physicalSize = extent;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final container = _container(allowed: tools);
          addTearDown(container.dispose);
          Widget build(String theme) => UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: snapshotThemeData(theme),
              builder: (_, child) =>
                  RepaintBoundary(key: snapshotBoundary, child: child),
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showFullscreenVideo(
                    context,
                    identity: 'u-ada',
                    label: "Ada's screen",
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
          await tester.tap(find.text('open'));
          await settle();
          // Stamping with stamps allowed is the longest set: five buttons.
          if (tools) {
            container.read(screenAnnotateToolProvider.notifier).state =
                ScreenAnnotateTool.stamp;
            await settle();
          }
          if (state != 'folded') {
            await tester.tap(find.bySemanticsLabel('Show controls'));
            await settle();
          }
          expect(
            find.bySemanticsLabel('Choose a stamp'),
            tools ? findsOneWidget : findsNothing,
          );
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
