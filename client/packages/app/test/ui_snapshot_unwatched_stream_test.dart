// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share nobody is watching yet: the sharer's watch button on the call stage, the grey box on the canvas, at desktop width.
/// PNGs are written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_pane.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_watch_marks.dart';
import 'package:slimm_rtc/rtc.dart';

import 'features/canvas/canvas_pane_harness.dart';
import 'features/settings/home_shell_harness.dart' show teardown;
import 'features/voice/voice_controller_harness.dart';
import 'support/call_screen_phone_harness.dart';
import 'support/mid_flight_capture.dart';
import 'ui_snapshot_support.dart';

const _desktop = Size(1280, 800);

const _call = VoiceState(
  channelId: 'c1',
  state: VoiceSessionState.connected,
  participants: [
    VoiceParticipant(
      identity: 'me',
      name: 'Nick',
      isSpeaking: false,
      isMuted: false,
      isLocal: true,
      isScreenSharing: false,
    ),
    VoiceParticipant(
      identity: 'user-ada',
      name: 'Ada',
      isSpeaking: false,
      isMuted: false,
      isLocal: false,
      isScreenSharing: true,
    ),
  ],
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the stage shows an unwatched share as a button on its sharer', (
    tester,
  ) async {
    final s = await pumpCallScreen(tester, _desktop, bots: false);
    s.container.read(shareWatchProvider.notifier).stop('jelly');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      find.byKey(StreamWatchMark.keyFor('jelly', screenShare: true)),
      findsOneWidget,
    );
    await expectSettled(tester, 'unwatched-stream-stage');
    await writeSnapshot(tester, 'unwatched-stream-stage');
    expect(tester.takeException(), isNull);
    await teardown(tester, s.container, s.db);
  });

  testWidgets('the canvas shows an unwatched share as a grey box', (
    tester,
  ) async {
    tester.view.physicalSize = _desktop;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final fixture = CanvasPaneFixture();
    final container = fixture.container(
      extraOverrides: [
        channelJoinMutedProvider.overrideWithValue((_) async => false),
        voiceControllerProvider.overrideWith(
          (ref) => FixedVoiceController(ref, _call),
        ),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    container.read(canvasOpenProvider.notifier).state = 'c1';
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: RepaintBoundary(
          key: snapshotBoundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: snapshotThemeData('dark'),
            home: const Scaffold(body: CanvasPane(channelId: 'c1')),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('Watch stream'), findsOneWidget);
    await expectSettled(tester, 'unwatched-stream-canvas');
    await writeSnapshot(tester, 'unwatched-stream-canvas');
    expect(tester.takeException(), isNull);
  });
}
