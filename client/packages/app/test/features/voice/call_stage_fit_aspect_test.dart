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

VoiceParticipant _sharer({required bool isLocal}) => VoiceParticipant(
  identity: 'u1',
  name: 'User 1',
  isLocal: isLocal,
  isSpeaking: false,
  isMuted: false,
  isScreenSharing: true,
  isCameraOn: false,
);

Future<void> _pumpStage(WidgetTester tester, {required bool isLocal}) async {
  final harness = VoiceHarness();
  addTearDown(harness.dispose);
  final controller = harness.controllerWith(FakeSession(), voiceApi());
  final sharer = _sharer(isLocal: isLocal);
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
              participants: [sharer],
              shares: [sharer],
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
}

Rect _tile(WidgetTester tester) =>
    tester.getRect(find.byKey(const ValueKey('share:u1')));

void main() {
  testWidgets('a share that reports 3.5:1 gets a 3.5:1 tile', (tester) async {
    await _pumpStage(tester, isLocal: false);
    final scope = tester.widget<VideoShapeScope>(
      find.byWidgetPredicate((w) => w is VideoShapeScope),
    );
    scope.onShape(3.5);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final size = _tile(tester).size;
    expect(size.width / size.height, closeTo(3.5, 0.05));
  });

  testWidgets('our own share has its shape before the preview draws', (
    tester,
  ) async {
    localShareCapturedSize.value = (width: 1200, height: 480);
    addTearDown(() => localShareCapturedSize.value = null);
    await _pumpStage(tester, isLocal: true);
    final paused = _tile(tester);
    expect(paused.width / paused.height, closeTo(2.5, 0.05));

    final scope = tester.widget<VideoShapeScope>(
      find.byWidgetPredicate((w) => w is VideoShapeScope),
    );
    scope.onShape(2.5);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(_tile(tester), paused);
  });

  testWidgets('our own share follows a size that is measured later', (
    tester,
  ) async {
    addTearDown(() => localShareCapturedSize.value = null);
    await _pumpStage(tester, isLocal: true);
    localShareCapturedSize.value = (width: 1200, height: 480);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final size = _tile(tester).size;
    expect(size.width / size.height, closeTo(2.5, 0.05));
  });
}
