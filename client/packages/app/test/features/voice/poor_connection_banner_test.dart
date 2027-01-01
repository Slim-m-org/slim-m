// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Our own bad connection is a notice over the call stage (desktop-vs-
/// mobile rule 6), set while the health model flags us and not otherwise.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_screen.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_health.dart';
import 'package:slimm_app/src/features/voice/widgets/poor_connection_banner.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

VoiceParticipant _who(String id, {bool local = false}) => VoiceParticipant(
  identity: id,
  name: id,
  isSpeaking: false,
  isMuted: false,
  isLocal: local,
  isScreenSharing: false,
);

Future<ValueNotifier<ConnectionCause?>> _pump(
  WidgetTester tester,
  ConnectionCause? cause,
) async {
  final notifier = ValueNotifier<ConnectionCause?>(cause);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        voiceParticipantsProvider.overrideWithValue([
          _who('me', local: true),
          _who('bob'),
        ]),
        connectionCauseProvider.overrideWith(
          (ref) => ListenableState(notifier),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Consumer(
            builder: (_, ref, _) =>
                poorConnectionNotice(ref, (_) => () {})?.child ??
                const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );
  return notifier;
}

void main() {
  const text = 'Your connection is unstable.';

  testWidgets('nothing shows while all is well', (tester) async {
    await _pump(tester, null);
    expect(find.byKey(poorConnectionBannerKey), findsNothing);
  });

  for (final (cause, words) in const [
    (ConnectionCause.connection, text),
    (ConnectionCause.device, 'This device is too busy for clear sound.'),
  ]) {
    testWidgets('$cause is said in words', (tester) async {
      await _pump(tester, cause);
      expect(
        find.descendant(
          of: find.byKey(poorConnectionBannerKey),
          matching: find.text(words),
        ),
        findsOneWidget,
      );
    });
  }

  for (final cause in const [ConnectionCause.person, ConnectionCause.unclear]) {
    testWidgets('$cause is said by the tile, not by our banner', (
      tester,
    ) async {
      await _pump(tester, cause);
      expect(find.byKey(poorConnectionBannerKey), findsNothing);
    });
  }

  testWidgets('the banner goes away when the connection recovers', (
    tester,
  ) async {
    final cause = await _pump(tester, ConnectionCause.connection);
    expect(find.text(text), findsOneWidget);
    cause.value = null;
    await tester.pump();
    expect(find.text(text), findsNothing);
  });

  testWidgets('the call stage carries it above the tiles', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final harness = VoiceHarness();
    final session = FakeSession();
    final controller = harness.controllerWith(
      session,
      voiceApi(),
      extraOverrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) =>
              const Stream<List<VoiceRosterParticipant>>.empty(),
        ),
        connectionCauseProvider.overrideWith(
          (ref) => ListenableState(ValueNotifier(ConnectionCause.connection)),
        ),
      ],
    );
    addTearDown(harness.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: VoiceScreen(channelId: 'channel-1')),
        ),
      ),
    );
    await controller.join('channel-1');
    session.emitState(VoiceSessionState.connected);
    await tester.pump();
    session.emitParticipants([_who('me', local: true), _who('bob')]);
    await tester.pump(const Duration(seconds: 1));

    final banner = tester.getRect(find.text(text));
    final tile = tester.getRect(find.text('bob'));
    expect(banner.bottom, lessThan(tile.top));
    await harness.container.read(voiceControllerProvider.notifier).leave();
  });
}
