// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A whole screen we share, with the app standing on it, is never drawn back
/// into the app: each round would show the last one inside itself.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/call_mini_player.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/fullscreen_video_overlay.dart';
import 'package:slimm_app/src/features/voice/widgets/popout_window_view.dart';
import 'package:slimm_app/src/features/voice/widgets/share_stage_grid.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import 'voice_controller_harness.dart';

VoiceParticipant _sharer({
  required bool local,
  ShareSurface surface = ShareSurface.screen,
}) => VoiceParticipant(
  identity: 'u-1',
  name: 'Ana',
  isSpeaking: false,
  isMuted: false,
  isLocal: local,
  isScreenSharing: true,
  shareSurface: surface,
);

Future<void> _pump(
  WidgetTester tester,
  VoiceParticipant sharer,
  Widget Function(BuildContext context, VoiceController controller) build,
) async {
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(
    overrides: [
      voiceControllerProvider.overrideWith(
        (ref) => FakeVoiceController(
          ref,
          session: FakeSession(),
          initial: VoiceState(
            channelId: 'c1',
            state: VoiceSessionState.connected,
            screenSharing: sharer.isLocal,
            participants: [sharer],
          ),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  final controller = container.read(voiceControllerProvider.notifier);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 450,
            child: Builder(builder: (context) => build(context, controller)),
          ),
        ),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  final picture = find.byKey(const Key('fake-share-view-u-1'));
  const feed = (identity: 'u-1', name: 'Ana', kind: FeedKind.screenShare);

  final places =
      <
        String,
        Widget Function(VoiceParticipant, BuildContext, VoiceController)
      >{
        'the stage': (p, context, c) => shareStageTile(context, p, c),
        'full screen': (_, _, _) => const FullscreenVideoView(
          identity: 'u-1',
          label: 'Your screen',
          kind: FullscreenVideoKind.screenShare,
        ),
        'a pop-out': (_, _, _) => const PopOutWindowView(feed: feed),
        'the canvas': (_, _, c) =>
            c.screenShareViewFor('u-1', declaresInterest: false),
      };

  for (final MapEntry(key: place, value: build) in places.entries) {
    testWidgets('$place does not draw the screen it stands on', (tester) async {
      final me = _sharer(local: true);
      await _pump(tester, me, (context, c) => build(me, context, c));
      expect(picture, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$place still draws somebody else\'s screen', (tester) async {
      final other = _sharer(local: false);
      await _pump(tester, other, (context, c) => build(other, context, c));
      expect(picture, findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
