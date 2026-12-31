// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Studio in Voice settings: offered where the desktop chain runs, laid over the
/// person's own switches without writing to them.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/input_level_meter.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/voice_join_muted.dart';
import 'package:slimm_app/src/features/voice/providers/noise_suppression.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/screens/voice_settings_screen.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';

import 'package:slimm_app/src/features/settings/widgets/settings_toggle_row.dart';

import 'voice_settings_screen_harness.dart';

http.Client _client({required bool spaceStrong}) => MockClient((request) async {
  if (request.url.path == '/version') {
    return http.Response(
      jsonEncode({
        'name': 'slim-m',
        'version': '0.89.0',
        'protocol': 1,
        'strong_noise_suppression': spaceStrong,
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
  return http.Response(
    jsonEncode({
      'url': 'wss://sfu.example.com',
      'room': 'channel-1',
      'token': 'jwt',
      'expires_at': 0,
      'can_publish': true,
    }),
    200,
    headers: {'content-type': 'application/json'},
  );
});

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<FakeSettingsSession> _pump(
  WidgetTester tester, {
  bool spaceStrong = false,
  bool strongestSupported = true,
  bool studioSupported = true,
}) async {
  final session = FakeSettingsSession(supportsInputGate: true);
  addTearDown(session.dispose);
  await tester.pumpWidget(
    wrap(
      const VoiceSettingsBody(),
      overrides: [
        strongestSupportedProvider.overrideWithValue(strongestSupported),
        studioSupportedProvider.overrideWithValue(studioSupported),
        sessionProvider.overrideWithValue(SessionStore(tokens: tokens)),
        apiProvider.overrideWith((ref) {
          final api = SlimmApi(
            baseUrl: Uri.parse('http://localhost:8080'),
            session: ref.watch(sessionProvider),
            httpClient: _client(spaceStrong: spaceStrong),
          );
          ref.onDispose(api.close);
          return api;
        }),
        channelJoinMutedProvider.overrideWithValue((_) async => false),
        voiceControllerProvider.overrideWith(
          (ref) => VoiceController(ref, session: session),
        ),
      ],
    ),
  );
  await _settle(tester);
  return session;
}

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(_picker()));

Finder _picker() => find.byWidgetPredicate(
  (w) =>
      w is SettingsSelectRow<NoiseSuppressionChoice> &&
      w.label == 'Noise suppression',
);

NoiseSuppressionChoice _shown(WidgetTester tester) =>
    tester.widget<SettingsSelectRow<NoiseSuppressionChoice>>(_picker()).value!;

Future<void> _choose(WidgetTester tester, String label) async {
  await tester.tap(_picker());
  await _settle(tester);
  await tester.tap(find.text(label).last);
  await _settle(tester);
}

const _why = 'Off while Studio is on.';

SettingsToggleRow _row(WidgetTester tester, String label) => tester.widget(
  find.byWidgetPredicate((w) => w is SettingsToggleRow && w.label == label),
);

Future<void> _openAdvanced(WidgetTester tester) async {
  await tester.ensureVisible(find.text('Advanced'));
  await tester.tap(find.text('Advanced'));
  await _settle(tester);
}

const _covered = [
  'Automatic sensitivity',
  'Even out loud sounds',
  'Echo cancellation',
  'Automatic gain',
  'Built-in noise suppression',
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('picking Studio covers the switches and keeps their values', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.noise_suppression': 'strong',
      'slimm.voice.auto_gain': false,
    });
    final session = await _pump(tester);
    await _choose(tester, 'Studio');
    await _openAdvanced(tester);

    expect(session.lastStudioMicrophone, isTrue);
    expect(
      find.text('Sends your microphone unprocessed, so use headphones.'),
      findsOneWidget,
    );
    for (final label in _covered) {
      expect(_row(tester, label).value, isFalse, reason: label);
      expect(_row(tester, label).onChanged, isNull, reason: label);
    }
    expect(find.text(_why), findsNWidgets(_covered.length));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('slimm.voice.studio'), isTrue);
    expect(prefs.getString('slimm.voice.noise_suppression'), 'strong');
    expect(prefs.getBool('slimm.voice.auto_gain'), isFalse);
  });

  testWidgets('leaving Studio gives the switches back', (tester) async {
    SharedPreferences.setMockInitialValues({
      'slimm.voice.studio': true,
      'slimm.voice.auto_gain': false,
    });
    final session = await _pump(tester);
    expect(_shown(tester), NoiseSuppressionChoice.studio);

    await _choose(tester, 'Strong');
    await _openAdvanced(tester);

    expect(session.lastStudioMicrophone, isFalse);
    expect(session.lastStrongNoiseSuppression, isTrue);
    expect(_row(tester, 'Echo cancellation').value, isTrue);
    expect(_row(tester, 'Automatic gain').value, isFalse);
    expect(_row(tester, 'Even out loud sounds').onChanged, isNotNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('slimm.voice.studio'), isNull);
  });

  testWidgets('the sensitivity bar shows a level and no line under Studio', (
    tester,
  ) async {
    Widget meter(bool gated) => MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: InputLevelMeter(
          levelDb: -30,
          thresholdDb: -20,
          status: InputLevelStatus.sending,
          gated: gated,
          onChanged: gated ? (_) {} : null,
        ),
      ),
    );
    const line = ValueKey('input-threshold-line');
    await tester.pumpWidget(meter(true));
    expect(find.byKey(line), findsOneWidget);
    await tester.pumpWidget(meter(false));
    expect(find.byKey(line), findsNothing);
  });

  testWidgets('a saved Studio reaches the microphone at launch', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'slimm.voice.studio': true});
    final session = await _pump(tester);
    await _container(
      tester,
    ).read(voiceControllerProvider.notifier).input.restoreNoiseSuppression();

    expect(session.lastStudioMicrophone, isTrue);
  });

  testWidgets('a host without it does not offer or apply it', (tester) async {
    SharedPreferences.setMockInitialValues({'slimm.voice.studio': true});
    final session = await _pump(tester, studioSupported: false);
    await _container(
      tester,
    ).read(voiceControllerProvider.notifier).input.restoreNoiseSuppression();

    expect(session.lastStudioMicrophone, isFalse);
    expect(_shown(tester), NoiseSuppressionChoice.standard);
    await tester.tap(_picker());
    await _settle(tester);
    expect(find.text('Studio'), findsNothing);
  });
}
