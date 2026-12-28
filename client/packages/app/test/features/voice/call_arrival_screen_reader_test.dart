// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call that fades in with its microphone hint already up keeps every control in the platform's tree.
///
/// On Windows the first join of an account lost Leave call, the camera and the
/// share button to screen readers until the page was left and opened again.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/call_dock_hint.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_hint.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/platform_tree_faults.dart';
import 'voice_call_controls_harness.dart';

class _Dock extends StatelessWidget {
  const _Dock();

  @override
  Widget build(BuildContext context) => const Align(
    alignment: Alignment.bottomCenter,
    child: FloatingDockCard(
      rows: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            DockHintAnchor(target: DockHintTarget.mic, child: _Control('Mute')),
            _Control('Leave call'),
          ],
        ),
      ],
    ),
  );
}

class _Control extends StatelessWidget {
  const _Control(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    label: label,
    child: const SizedBox.square(dimension: 48),
  );
}

void main() {
  testWidgets('no frame of the arrival leaves a node without a parent', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final semantics = tester.ensureSemantics();
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(
            ref,
            session: InertSession(supportsAudioInputSelection: true),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    Widget page(Widget body) => UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: body),
      ),
    );
    await tester.pumpWidget(page(const Text('Connecting')));
    await tester.pumpWidget(page(const AppFadeIn(child: _Dock())));

    // Frames without time passing hold the page at opacity zero while the hint opens.
    for (var frame = 0; frame < 6; frame++) {
      await tester.pump();
      expect(platformTreeFaults(tester), isEmpty, reason: 'frame $frame');
    }
    expect(find.byKey(DockHintAnchor.bubbleKey), findsOneWidget);
    await tester.pump(AppMotion.slow);
    expect(platformTreeFaults(tester), isEmpty);
    expect(find.bySemanticsLabel('Leave call'), findsOneWidget);
    semantics.dispose();
  });
}
