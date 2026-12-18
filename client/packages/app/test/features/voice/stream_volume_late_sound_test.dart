// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share's picture is published before its sound, so the call stage must
/// offer the stream volume once the sound arrives, not only if it was there first.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/auto_watch_prefs.dart';
import '../../support/menu_gestures.dart';
import 'voice_controller_harness.dart';

class _LateSoundSession extends FakeSession {
  bool sound = false;

  @override
  bool hasScreenAudio(String identity) => sound;
}

const _ada = VoiceParticipant(
  identity: 'a',
  name: 'Ada',
  isLocal: false,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: true,
);
const _me = VoiceParticipant(
  identity: 'me',
  name: 'Me',
  isLocal: true,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: false,
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

void main() {
  testWidgets('sound that arrives after the picture brings the stream volume', (
    tester,
  ) async {
    autoWatchPrefs();
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final session = _LateSoundSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) =>
              const Stream<List<VoiceRosterParticipant>>.empty(),
        ),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: VoiceScreen(channelId: 'channel-1')),
        ),
      ),
    );
    await loadVoiceSettings(tester, harness.container);
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pump();

    session.emitParticipants(const [_ada, _me]);
    await _settle(tester);
    final share = find.byKey(const Key('fake-share-view-a'));
    await rightClickMenu(tester, share);
    expect(find.text('Stream volume'), findsNothing);
    expect(find.text('Stream sound'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await _settle(tester);

    session.sound = true;
    session.emitParticipants([_ada.copyWith(hasShareAudio: true), _me]);
    await _settle(tester);
    await rightClickMenu(tester, share);
    expect(find.text('Stream volume'), findsOneWidget);
    expect(find.text('Stream sound'), findsNothing);

    await controller.leave();
  });
}
