// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The noise suppression cost row: a press measures each level's CPU on this machine and restores the saved choice.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/noise_cost.dart';
import 'package:slimm_app/src/features/voice/providers/noise_suppression.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/noise_cost_row.dart';
import 'package:slimm_design_system/design_system.dart';

import 'voice_settings_screen_harness.dart';

const _window = (
  warmUp: Duration(milliseconds: 10),
  window: Duration(milliseconds: 1000),
);

/// A fake process clock that burns a different share of a core per level, read off the live session.
class _Cpu {
  _Cpu(this.session);

  final FakeSettingsSession session;
  var _used = Duration.zero;
  var _reads = 0;
  final readsAtLevel = <String>[];

  Duration? call() {
    _reads++;
    final level = !(session.lastStrongNoiseSuppression ?? false)
        ? 'standard'
        : (session.lastStrongestNoiseSuppression ?? false)
        ? 'strongest'
        : 'strong';
    if (_reads.isEven) {
      readsAtLevel.add(level);
      _used += switch (level) {
        'standard' => const Duration(milliseconds: 30),
        'strong' => const Duration(milliseconds: 80),
        _ => const Duration(milliseconds: 230),
      };
    }
    return _used;
  }
}

Future<({FakeSettingsSession session, _Cpu cpu})> _pump(
  WidgetTester tester, {
  bool ready = true,
}) async {
  final session = FakeSettingsSession(supportsInputGate: true);
  addTearDown(session.dispose);
  final cpu = _Cpu(session);
  await tester.pumpWidget(
    wrap(
      const NoiseCostRow(),
      overrides: [
        strongestSupportedProvider.overrideWithValue(true),
        noiseCostReadyProvider.overrideWithValue(ready),
        processCpuReaderProvider.overrideWithValue(cpu.call),
        noiseCostWindowProvider.overrideWithValue(_window),
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: session),
        ),
      ],
    ),
  );
  await tester.pump();
  return (session: session, cpu: cpu);
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      'slimm.voice.noise_suppression': 'strong',
    }),
  );

  test('the process CPU time is read from a stat line with a tricky name', () {
    const stat =
        '1234 (slim m) (x) S 1 1234 1234 0 -1 4194560 100 0 0 0 250 50 0 0 20 0 30 0 1 1 1';
    expect(parseProcStatCpu(stat), const Duration(seconds: 3));
    expect(parseProcStatCpu('1 (a) S 1'), isNull);
  });

  testWidgets('it stays out of the way until a measurement can run', (
    tester,
  ) async {
    await _pump(tester, ready: false);
    expect(find.text('Suppression cost'), findsNothing);
  });

  testWidgets('a press reads each level and shows what it adds over Standard', (
    tester,
  ) async {
    final rig = await _pump(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byWidgetPredicate((w) => w is NoiseCostRow)),
    );
    container.read(noiseSuppressionProvider);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(
      container.read(noiseSuppressionProvider),
      NoiseSuppressionChoice.strong,
    );
    expect(find.text('Measure'), findsOneWidget);
    expect(
      find.textContaining('of a core'),
      findsNothing,
      reason: 'nothing ran on its own',
    );
    expect(rig.cpu.readsAtLevel, isEmpty);

    await tester.tap(find.text('Measure'));
    await tester.pump();
    expect(find.text('Measuring...'), findsOneWidget);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(rig.cpu.readsAtLevel, ['standard', 'strong', 'strongest']);
    expect(find.text('Strong: about 5% of a core'), findsOneWidget);
    expect(find.text('Strongest: about 20% of a core'), findsOneWidget);
    expect(find.text('Measure again'), findsOneWidget);
    expect(
      rig.session.lastStrongNoiseSuppression,
      isTrue,
      reason: 'back on the saved Strong',
    );
    expect(rig.session.lastStrongestNoiseSuppression, isFalse);
  });

  testWidgets('a choice made during a measurement is kept, not undone', (
    tester,
  ) async {
    final rig = await _pump(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.text('Measure')),
    );
    container.read(noiseSuppressionProvider);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(
      container.read(noiseSuppressionProvider),
      NoiseSuppressionChoice.strong,
      reason: 'the saved choice differs from the one made below',
    );
    await tester.tap(find.text('Measure'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await container
        .read(noiseSuppressionProvider.notifier)
        .set(NoiseSuppressionChoice.standard);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(seconds: 1));
    }

    expect(rig.cpu.readsAtLevel, ['standard']);
    expect(rig.session.lastStrongNoiseSuppression, isFalse);
    expect(container.read(noiseCostProvider).measuring, isNull);
  });

  testWidgets('a host that cannot read CPU shows no row', (tester) async {
    final session = FakeSettingsSession(supportsInputGate: true);
    addTearDown(session.dispose);
    await tester.pumpWidget(
      wrap(
        const NoiseCostRow(),
        overrides: [
          processCpuReaderProvider.overrideWithValue(() => null),
          voiceControllerProvider.overrideWith(
            (ref) => VoiceController(ref, session: session),
          ),
        ],
      ),
    );
    await tester.pump();
    expect(find.byWidgetPredicate((w) => w is AppButton), findsNothing);
  });
}
