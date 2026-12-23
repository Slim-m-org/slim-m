// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A menu opened on somebody's tile or stream closes once they leave the call.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/features/voice/widgets/participant_call_menu.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import '../../support/member_card_rig.dart' show settleFrames;
import '../../support/menu_gestures.dart';
import 'voice_controller_harness.dart';

const _ada = VoiceParticipant(
  identity: 'u-ada',
  name: 'Ada',
  isSpeaking: false,
  isMuted: false,
  isLocal: false,
  isScreenSharing: false,
);

typedef _Items = List<Widget> Function(VoidCallback close);

Future<(FakeSession, VoiceController)> _pump(
  WidgetTester tester,
  Size size,
  Widget Function(_Items items) surface,
) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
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
  await controller.join('channel-1');
  session.emitState(VoiceSessionState.connected);
  session.emitParticipants(const [_ada]);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: harness.container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => Center(
              child: surface(
                (close) => participantCallMenuItems(
                  context,
                  ref,
                  participant: _ada,
                  close: close,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return (session, controller);
}

void main() {
  setUp(autoWatchPrefs);

  final surfaces = <String, Widget Function(_Items)>{
    'tile': (items) => CallParticipantTile(
      participant: _ada,
      contextMenuItemsBuilder: (_, close) => items(close),
    ),
    'stream': (items) => SizedBox(
      width: 360,
      height: 240,
      child: ScreenShareStage(
        sharerName: 'Ada',
        popOutIdentity: 'u-ada',
        personItems: items,
        child: const SizedBox(),
      ),
    ),
  };

  for (final MapEntry(key: name, value: surface) in surfaces.entries) {
    for (final (how, size, open) in [
      ('menu', const Size(900, 700), rightClickMenu),
      ('phone sheet', const Size(390, 844), longPressMenu),
    ]) {
      testWidgets('the $name $how closes when its person leaves', (
        tester,
      ) async {
        final (session, controller) = await _pump(
          tester,
          size,
          (items) => KeyedSubtree(
            key: const ValueKey('target'),
            child: surface(items),
          ),
        );
        await open(tester, find.byKey(const ValueKey('target')));
        expect(find.text('Mute for me'), findsOneWidget);

        session.emitParticipants(const []);
        await settleFrames(tester);
        expect(find.text('Mute for me'), findsNothing);
        await controller.leave();
        await settleFrames(tester);
      });
    }
  }
}
