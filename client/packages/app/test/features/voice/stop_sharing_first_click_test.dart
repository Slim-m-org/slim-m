// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The click that brings the window back also presses the button under it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/video_pause.dart';
import 'package:slimm_app/src/features/voice/widgets/local_preview_gate.dart';
import 'package:slimm_app/src/features/voice/widgets/screen_share_stage.dart';
import 'package:slimm_design_system/design_system.dart';

final _paused = NotifierProvider<_Paused, bool>(_Paused.new);

class _Paused extends Notifier<bool> {
  @override
  bool build() => true;

  void wake() => state = false;
}

void main() {
  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    testWidgets('a ${kind.name} press that wakes the preview stops the share', (
      tester,
    ) async {
      var stopped = 0;
      final container = ProviderContainer(
        overrides: [
          localPreviewPausedProvider.overrideWith((ref) => ref.watch(_paused)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 528,
                  height: 204,
                  child: ScreenShareStage(
                    sharerName: 'Ann',
                    isLocal: true,
                    onStopSharing: () => stopped++,
                    child: const LocalPreviewGate(
                      identity: 'ann',
                      name: 'Ann',
                      screenShare: true,
                      child: ColoredBox(color: Color(0xFF224466)),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Preview paused in the background'), findsOneWidget);

      final press = await tester.startGesture(
        tester.getCenter(find.text('Stop sharing')),
        kind: kind,
      );
      container.read(_paused.notifier).wake();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('Preview paused in the background'), findsNothing);
      await press.up();
      await tester.pump(const Duration(seconds: 1));
      expect(stopped, 1);
    });
  }
}
