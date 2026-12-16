// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Hide camera: a per-person choice from the participant menu that stops
/// receiving their camera and is remembered; watching it again lasts for the call.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/voice/providers/share_watch.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/participant_call_menu.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import 'voice_controller_harness.dart';

const _ada = VoiceParticipant(
  identity: 'u-ada',
  name: 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
  isCameraOn: true,
);

Future<(VoiceHarness, FakeSession, VoiceController)> _call(
  WidgetTester tester,
) async {
  final harness = VoiceHarness();
  addTearDown(harness.dispose);
  final session = FakeSession();
  final controller = harness.controllerWith(
    session,
    voiceApi(),
    extraOverrides: [
      membersProvider.overrideWith((ref) async => const <api.UserProfile>[]),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: const SizedBox(),
    ),
  );
  await loadVoiceSettings(tester, harness.container);
  harness.container.listen(cameraWatchProvider, (_, _) {});
  await controller.join('channel-1');
  session.emitState(VoiceSessionState.connected);
  session.emitParticipants(const [_ada]);
  await tester.pump();
  return (harness, session, controller);
}

Future<List<String>> _menuLabels(
  WidgetTester tester,
  VoiceHarness harness, {
  bool withFullscreen = true,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => AppMenu(
              width: 240,
              children: participantCallMenuItems(
                context,
                ref,
                participant: harness.container
                    .read(voiceControllerProvider)
                    .participants
                    .first,
                close: () {},
                withFullscreen: withFullscreen,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return [
    for (final i in tester.widgetList<AppMenuItem>(find.byType(AppMenuItem)))
      i.label,
  ];
}

void main() {
  setUp(autoWatchPrefs);

  testWidgets('a canvas leaves out the route-opening full screen rows', (
    tester,
  ) async {
    final (harness, _, controller) = await _call(tester);
    expect(await _menuLabels(tester, harness), contains('Camera full screen'));
    expect(
      await _menuLabels(tester, harness, withFullscreen: false),
      isNot(contains('Camera full screen')),
    );
    await controller.leave();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'Hide camera blocks the track and remembers it, and Watch camera undoes it',
    (tester) async {
      final (harness, session, controller) = await _call(tester);
      expect(await _menuLabels(tester, harness), contains('Hide camera'));

      await tester.tap(find.text('Hide camera'));
      await tester.pump();
      // The roster keeps saying the camera is on; the viewer's tile shows the grey box.
      expect(controller.state.participants.single.isCameraOn, isTrue);
      expect(session.videoBlocked.last, {'camera:u-ada'});
      expect(await _menuLabels(tester, harness), contains('Watch camera'));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('slimm.voice.hidden_cameras'), ['u-ada']);

      // A roster update from the call must not bring the camera back.
      session.emitParticipants(const [_ada]);
      await tester.pump();
      expect(session.videoBlocked.last, {'camera:u-ada'});

      await tester.tap(find.text('Watch camera'));
      await tester.pump();
      expect(session.videoBlocked.last, isEmpty);
      expect(prefs.getStringList('slimm.voice.hidden_cameras'), isEmpty);
      await controller.leave();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('a saved hide is re-applied when the next call connects', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.hidden_cameras': ['u-ada'],
    });
    final (_, session, controller) = await _call(tester);
    expect(session.videoBlocked.last, {'camera:u-ada'});
    await controller.leave();
    await tester.pumpAndSettle();
    session.videoBlocked.clear();

    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants(const [_ada]);
    await tester.pump();
    expect(session.videoBlocked.last, {'camera:u-ada'});
    await controller.leave();
    await tester.pumpAndSettle();
  });

  testWidgets('a watch lasts for the call and the next call decides again', (
    tester,
  ) async {
    autoWatchPrefs(cameras: false);
    final (harness, session, controller) = await _call(tester);
    expect(session.videoBlocked.last, {'camera:u-ada'});

    harness.container.read(cameraWatchProvider.notifier).watch('u-ada');
    expect(session.videoBlocked.last, isEmpty);
    session.emitParticipants([_ada.copyWith(isCameraOn: false)]);
    await tester.pump();
    session.emitParticipants(const [_ada]);
    await tester.pump();
    expect(session.videoBlocked.last, isEmpty);

    await controller.leave();
    await tester.pump();
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    session.emitParticipants(const [_ada]);
    await tester.pump();
    expect(session.videoBlocked.last, {'camera:u-ada'});
    await controller.leave();
    await tester.pumpAndSettle();
  });

  testWidgets('hiding a camera keeps a hidden share blocked too', (
    tester,
  ) async {
    final (harness, session, controller) = await _call(tester);
    controller.blocking.setShareBlocked({'screen:u-bob'});
    harness.container.read(cameraWatchProvider.notifier).stop('u-ada');
    expect(session.videoBlocked.last, {'screen:u-bob', 'camera:u-ada'});
    await controller.leave();
    await tester.pump();
  });
}
