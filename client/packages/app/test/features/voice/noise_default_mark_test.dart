// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The "Default" mark on noise suppression: the Space's own default carries it,
/// picking it keeps following the Space, and it moves when the Space changes.
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/noise_suppression.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/screens/voice_settings_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/async_wait.dart' show pumpFrames;
import 'voice_call_controls_harness.dart';
import 'voice_settings_screen_harness.dart';

/// The Space's setting, changeable while a test runs.
class _Space {
  _Space(this.strong);

  bool strong;

  /// Whether the server answers at all.
  bool reachable = true;

  SlimmApi api(Ref ref) => SlimmApi(
    baseUrl: Uri.parse('http://localhost:8080'),
    session: ref.watch(sessionProvider),
    httpClient: MockClient(
      (_) async => reachable
          ? http.Response(
              jsonEncode({
                'name': 'slim-m',
                'version': '0.0.0',
                'protocol': 1,
                'strong_noise_suppression': strong,
              }),
              200,
              headers: {'content-type': 'application/json'},
            )
          : http.Response('', 503),
    ),
  );

  List<Override> get overrides => [
    sessionProvider.overrideWithValue(SessionStore(tokens: tokens)),
    apiProvider.overrideWith(api),
    strongestSupportedProvider.overrideWithValue(true),
  ];
}

Future<String?> _saved() async =>
    (await SharedPreferences.getInstance()).getString(noiseSuppressionKey);

Future<void> _pumpSettings(WidgetTester tester, _Space space) async {
  final session = FakeSettingsSession(supportsInputGate: true);
  addTearDown(session.dispose);
  await tester.pumpWidget(
    wrap(
      const VoiceSettingsBody(),
      overrides: [
        ...space.overrides,
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: session),
        ),
      ],
    ),
  );
  await pumpFrames(tester);
}

Future<void> _pick(WidgetTester tester, String semanticsLabel) async {
  await tester.ensureVisible(find.text('Noise suppression'));
  await tester.tap(find.text('Noise suppression'));
  await pumpFrames(tester, frames: 20);
  await tester.tap(find.bySemanticsLabel(semanticsLabel).last);
  await pumpFrames(tester, frames: 20);
}

Finder _rowSays(String value) =>
    find.bySemanticsLabel(RegExp('Noise suppression, currently $value\$'));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('somebody who never chose follows the Space', (tester) async {
    await _pumpSettings(tester, _Space(true));
    expect(_rowSays('Strong, default'), findsOneWidget);
    expect(find.textContaining('Space default'), findsNothing);
    expect(await _saved(), isNull);
  });

  testWidgets('a saved choice equal to the default is shown, not rewritten', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({noiseSuppressionKey: 'strong'});
    await _pumpSettings(tester, _Space(true));
    expect(_rowSays('Strong, default'), findsOneWidget);
    expect(await _saved(), 'strong');
  });

  testWidgets('picking the marked one clears the own choice, another saves', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({noiseSuppressionKey: 'strong'});
    await _pumpSettings(tester, _Space(true));

    await _pick(tester, 'Strong, default');
    expect(await _saved(), 'space');

    await _pick(tester, 'Standard');
    expect(await _saved(), 'standard');
    expect(_rowSays('Standard'), findsOneWidget);

    await _pick(tester, 'Strong, default');
    expect(await _saved(), 'space');
    expect(_rowSays('Strong, default'), findsOneWidget);
  });

  testWidgets('with the server away nothing is marked and Standard is kept', (
    tester,
  ) async {
    await _pumpSettings(tester, _Space(true)..reachable = false);
    expect(_rowSays('Standard'), findsOneWidget);

    await _pick(tester, 'Standard');
    expect(await _saved(), 'standard');
  });

  testWidgets('the mic menu keeps Standard when the default is not known', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpVoiceCallDock(
      tester,
      const VoiceFlags(state: VoiceSessionState.connected),
      width: 900,
      session: InertSession(supportsInputGate: true),
      extraOverrides: (_Space(true)..reachable = false).overrides,
    );
    await tester.tap(find.byTooltip('Microphone options'));
    await pumpFrames(tester, frames: 20);
    expect(find.bySemanticsLabel(RegExp(', default')), findsNothing);

    await tester.tap(find.bySemanticsLabel('Standard'));
    await pumpFrames(tester);
    expect(await _saved(), 'standard');
  });

  for (final (width, touch) in [(900.0, false), (390.0, true)]) {
    testWidgets('the mic menu mark follows the Space while open at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final space = _Space(false);
      final container = await pumpVoiceCallDock(
        tester,
        const VoiceFlags(state: VoiceSessionState.connected),
        width: width,
        touch: touch,
        session: InertSession(supportsInputGate: true),
        extraOverrides: space.overrides,
      );
      final input = container.read(voiceControllerProvider.notifier).input;
      await input.refreshSpaceNoiseSuppression();
      await pumpFrames(tester);
      if (touch) {
        await tester.longPress(find.byTooltip(RegExp('^Mute')));
      } else {
        await tester.tap(find.byTooltip('Microphone options'));
      }
      await pumpFrames(tester, frames: 20);
      expect(find.bySemanticsLabel('Standard, default'), findsOneWidget);
      expect(find.bySemanticsLabel('Strong'), findsOneWidget);

      space.strong = true;
      await input.refreshSpaceNoiseSuppression();
      await pumpFrames(tester);
      expect(find.bySemanticsLabel('Strong, default'), findsOneWidget);
      expect(find.bySemanticsLabel('Standard'), findsOneWidget);

      await tester.tap(find.bySemanticsLabel('Standard'));
      await pumpFrames(tester);
      expect(await _saved(), 'standard');
      await tester.tap(find.bySemanticsLabel('Strong, default'));
      await pumpFrames(tester);
      expect(await _saved(), 'space');
    });
  }
}
