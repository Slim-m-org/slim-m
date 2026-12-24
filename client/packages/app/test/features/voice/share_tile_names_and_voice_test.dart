// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A sharer has no tile of their own, so their share says what it captures and
/// lights up while they talk.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../ui_snapshot_support.dart';
import 'voice_snapshot_fixtures.dart';

VoiceState _call({required bool speaking, required ShareSurface surface}) =>
    VoiceState(
      channelId: 'c-main',
      state: VoiceSessionState.connected,
      participants: [
        const VoiceParticipant(
          identity: 'user-nick',
          name: 'Nick',
          isLocal: true,
          isSpeaking: false,
          isMuted: false,
          isScreenSharing: false,
        ),
        VoiceParticipant(
          identity: 'user-ada',
          name: 'Ada',
          isLocal: false,
          isSpeaking: speaking,
          isMuted: false,
          isScreenSharing: true,
          shareSurface: surface,
        ),
      ],
    );

Future<void> _withStage(
  WidgetTester tester,
  VoiceState voice,
  Future<void> Function() body,
) async {
  tester.view.physicalSize = const Size(1440, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      channelJoinMutedProvider.overrideWithValue((_) async => false),
      voiceControllerProvider.overrideWith(
        (ref) => SnapshotVoiceController(ref, voice),
      ),
    ],
  );
  await withFixtureTeardown(tester, fixture, () async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: fixtureRouter('/channels/c-main'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await body();
  });
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('a shared window is not called a screen', (tester) async {
    await _withStage(
      tester,
      _call(speaking: false, surface: ShareSurface.window),
      () async {
        expect(find.text("Ada's window"), findsOneWidget);
        expect(find.text("Ada's screen"), findsNothing);
      },
    );
  });

  for (final speaking in [true, false]) {
    testWidgets('the share is marked only while talking: $speaking', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _withStage(
        tester,
        _call(speaking: speaking, surface: ShareSurface.screen),
        () async {
          expect(
            find.bySemanticsLabel(RegExp('Ada is speaking')),
            speaking ? findsOneWidget : findsNothing,
          );
        },
      );
      semantics.dispose();
    });
  }
}
