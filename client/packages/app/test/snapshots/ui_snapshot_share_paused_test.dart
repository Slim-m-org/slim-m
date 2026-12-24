// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A paused screen share as its sharer sees it: the notice on the call, and the
/// rail's call row or the phone's call strip from another channel. PNGs are
/// written only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/share_paused_notice.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_rtc/rtc.dart';

import '../features/voice/voice_controller_harness.dart';
import '../support/mid_flight_capture.dart';
import '../ui_snapshot_support.dart';

const _people = [
  VoiceParticipant(
    identity: 'user-me',
    name: 'Nick',
    isSpeaking: false,
    isMuted: false,
    isLocal: true,
    isScreenSharing: true,
  ),
  VoiceParticipant(
    identity: 'user-ada',
    name: 'Ada',
    isSpeaking: false,
    isMuted: false,
    isLocal: false,
    isScreenSharing: false,
  ),
];

Future<void> _capture(
  WidgetTester tester, {
  required String route,
  required Size size,
  required String name,
  required Finder shows,
  SharePauseState pause = SharePauseState.paused,
  double textScale = 1,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      voiceControllerProvider.overrideWith(
        (ref) => FixedVoiceController(
          ref,
          VoiceState(
            channelId: 'c-main',
            state: VoiceSessionState.connected,
            participants: _people,
            screenSharing: true,
            sharePause: pause,
            connectedAt: DateTime.now().subtract(const Duration(minutes: 12)),
          ),
        ),
      ),
    ],
  );
  await withFixtureTeardown(tester, fixture, () async {
    final router = fixtureRouter(route);
    Widget build(String theme) => UncontrolledProviderScope(
      container: fixture.container,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          theme: snapshotThemeData(theme),
          routerConfig: router,
          builder: appChromeBuilder,
        ),
      ),
    );
    await tester.pumpWidget(build('dark'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump(const Duration(milliseconds: 350));
    await checkDarkThenLight(tester, build, (theme) async {
      expect(shows, findsOneWidget);
      await expectSettled(tester, '$name-$theme');
      await writeSnapshot(tester, '$name-$theme');
      expect(tester.takeException(), isNull);
    });
  });
}

void main() {
  setUpAll(loadRealFonts);

  for (final (label, size) in const [
    ('1280', Size(1280, 800)),
    ('390', Size(390, 844)),
  ]) {
    testWidgets('the notice on the call at $label', (tester) async {
      await _capture(
        tester,
        route: '/channels/c-main',
        size: size,
        name: 'share-paused-notice-$label',
        shows: find.text(sharePausedMessage),
      );
    });

    testWidgets('the notice for a share with no picture yet at $label', (
      tester,
    ) async {
      await _capture(
        tester,
        route: '/channels/c-main',
        size: size,
        name: 'share-nothing-notice-$label',
        shows: find.text(nothingSharedMessage),
        pause: SharePauseState.nothingChosen,
      );
    });

    testWidgets('nothing shared on the call panel at $label, twice the text', (
      tester,
    ) async {
      await _capture(
        tester,
        route: '/channels/c-general',
        size: size,
        name: 'share-nothing-panel-large-text-$label',
        shows: find.textContaining(nothingSharedLabel),
        pause: SharePauseState.nothingChosen,
        textScale: 2,
      );
    });

    testWidgets('the call panel from another channel at $label', (
      tester,
    ) async {
      await _capture(
        tester,
        route: '/channels/c-general',
        size: size,
        name: 'share-paused-panel-$label',
        shows: find.textContaining(
          RegExp(sharePausedLabel, caseSensitive: false),
        ),
      );
    });
  }
}
