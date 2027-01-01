// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The volume rows in a call participant's menu in the real shell, on a desktop
/// window and a phone, at text scale 1 and 2. PNGs are written only under
/// SLIMM_UI_SNAPSHOTS=1; otherwise this asserts the menu opens without overflow.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/participant_audio_controls.dart';
import 'package:slimm_app/src/features/voice/widgets/stream_volume_pill.dart';
import 'package:slimm_app/src/providers/sync_controller.dart'
    show SyncStatus, initialSyncCompleteProvider, syncControllerProvider;
import 'package:slimm_rtc/rtc.dart';

import '../features/voice/voice_controller_harness.dart'
    show VoiceHarness, voiceApi;
import '../support/dead_voice_session.dart';
import '../support/fake_sync.dart';
import '../support/fake_voice.dart';
import '../ui_snapshot_support.dart';

class _VolumeSession extends DeadVoiceSession {
  _VolumeSession(this.voice, this.screen);

  final double voice;
  final double screen;

  @override
  bool get supportsParticipantVolume => true;

  @override
  double volumeFor(String identity) => voice;

  @override
  double screenVolumeFor(String identity) => screen;

  @override
  bool hasScreenAudio(String identity) => true;

  @override
  Widget screenShareViewFor(String identity) =>
      const ColoredBox(color: Color(0xFF2D5F7C));
}

VoiceParticipant _person(
  String id,
  String name, {
  bool local = false,
  bool sharing = false,
}) => VoiceParticipant(
  identity: id,
  name: name,
  isLocal: local,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: sharing,
);

void main() {
  setUpAll(loadRealFonts);

  const values = {'76-100': (0.76, 1.0), '0-200': (0.0, 2.0)};
  for (final phone in [false, true]) {
    for (final scale in [1.0, 2.0]) {
      for (final value in values.entries) {
        final size = phone ? 'phone' : 'desktop';
        final name = 'volume-menu-$size-x${scale.toInt()}-${value.key}';
        testWidgets(name, (tester) async {
          await renderSurface(
            tester,
            '/channels/c-main',
            phone ? 'phone-portrait' : 'laptop-1280',
            darkAndLight,
            '$name-$darkAndLight',
            textScaler: TextScaler.linear(scale),
            overrides: [
              syncControllerProvider.overrideWith(
                (ref) => StubSyncController(ref, SyncStatus.live),
              ),
              initialSyncCompleteProvider.overrideWith((ref) => true),
              voiceControllerProvider.overrideWith(
                (ref) => FakeVoiceController(
                  ref,
                  session: _VolumeSession(value.value.$1, value.value.$2),
                  initial: VoiceState(
                    channelId: 'c-main',
                    state: VoiceSessionState.connected,
                    connectedAt: DateTime.now(),
                    microphoneEnabled: true,
                    participants: [
                      _person('user-nick', 'Nick', local: true),
                      // A phone has no rail row to press, so a person who shares has no tile of their own.
                      _person('user-ada', 'Ada', sharing: !phone),
                    ],
                  ),
                ),
              ),
            ],
            afterSettle: (tester) async {
              final tile = find.text('Ada').last;
              if (phone) {
                await tester.longPress(tile);
              } else {
                await tester.tap(
                  tile,
                  buttons: kSecondaryButton,
                  kind: PointerDeviceKind.mouse,
                );
              }
              for (var i = 0; i < 4; i++) {
                await tester.pump(const Duration(milliseconds: 150));
              }
              expect(find.text('Voice volume'), findsOneWidget);
              if (phone) return;
              final voice = tester.getRect(find.text('Voice volume'));
              final stream = tester.getRect(find.text('Stream volume'));
              final mute = tester.getRect(find.text('Mute for me'));
              expect(stream.top, greaterThan(voice.bottom));
              expect(mute.top, greaterThan(stream.bottom));
              expect(stream.left, voice.left);
            },
          );
        });
      }
    }
  }

  // The same control on the member card and over a shared screen, which the shell scenes above never open.
  for (final scale in [1.0, 2.0]) {
    testWidgets('volume-elsewhere-x${scale.toInt()}', (tester) async {
      tester.view.physicalSize = const Size(390, 440);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final harness = VoiceHarness();
      addTearDown(harness.dispose);
      final controller = harness.controllerWith(
        _VolumeSession(0.76, 1.0),
        voiceApi(),
      );
      Widget build(String theme) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: snapshotThemeData(theme),
        home: RepaintBoundary(
          key: snapshotBoundary,
          child: Scaffold(
            body: Column(
              spacing: AppSpacing.s16,
              children: [
                SizedBox(
                  width: 340,
                  child: MemberLocalAudioSection(
                    identity: 'user-ada',
                    controller: controller,
                    showVolume: true,
                  ),
                ),
                StreamVolumePill(identity: 'user-ada', controller: controller),
                SizedBox(
                  width: kStreamVolumeMaxWidth,
                  child: StreamVolumePill.bare(
                    identity: 'user-ada',
                    controller: controller,
                    showValue: true,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpWidget(build('dark'));
      await checkDarkThenLight(tester, build, (theme) async {
        expect(tester.takeException(), isNull);
        await writeSnapshot(
          tester,
          'volume-elsewhere-x${scale.toInt()}-$theme',
        );
      });
    });
  }
}
