// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A share's reported frame shape moves its stage tile to that aspect (decision 0114).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_stage_fit_view.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import 'voice_controller_harness.dart';

void main() {
  testWidgets('a share that reports 3.5:1 gets a 3.5:1 tile', (tester) async {
    final harness = VoiceHarness();
    addTearDown(harness.dispose);
    final controller = harness.controllerWith(FakeSession(), voiceApi());
    const sharer = VoiceParticipant(
      identity: 'u1',
      name: 'User 1',
      isLocal: false,
      isSpeaking: false,
      isMuted: false,
      isScreenSharing: true,
      isCameraOn: false,
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: SizedBox(
              width: 1688,
              height: 866,
              child: CallStageFitView(
                participants: const [sharer],
                shares: const [sharer],
                focused: null,
                directStage: null,
                controller: controller,
                onOpenProfile: (_, _) {},
                onStopWatching: (_) {},
                onFocus: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    final scope = tester.widget<VideoShapeScope>(
      find.byWidgetPredicate((w) => w is VideoShapeScope),
    );
    scope.onShape(3.5);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final tile = find.byKey(const ValueKey('share:u1'));
    final size = tester.getSize(tile);
    expect(size.width / size.height, closeTo(3.5, 0.05));
  });
}
