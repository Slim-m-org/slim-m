// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A hardware encoder that sent no video is remembered per app version, cleared
/// by an explicit Hardware acceleration choice, and explained on its row.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/voice/providers/encoder_verdict.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/providers/voice_settings_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/hardware_acceleration_row.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_rtc/rtc.dart' show HardwareAcceleration;

import '../../support/mid_flight_capture.dart';
import 'voice_settings_screen_harness.dart';

const _amd = 'MediaFoundation (AMDh264Encoder)';
const _noVideo =
    'Not used on this device: $_amd sent no video. '
    'Turn it off and on to try again.';

class _RecordingSession extends FakeSettingsSession {
  String? distrusted = 'unset';
  void Function(String)? heard;

  @override
  set distrustedEncoder(String? name) => distrusted = name;

  @override
  set onEncoderDistrusted(void Function(String encoder)? f) => heard = f;
}

PackageInfo _info(String version) => PackageInfo(
  appName: 'slim-m',
  packageName: 'app',
  version: version,
  buildNumber: '1',
);

Future<(ProviderContainer, _RecordingSession)> _boot(
  Map<String, Object> initial, {
  String version = '1.0.0',
}) async {
  SharedPreferences.setMockInitialValues(initial);
  final session = _RecordingSession();
  final container = ProviderContainer(
    overrides: [
      appInfoProvider.overrideWith((ref) async => _info(version)),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: session),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(preferencesProvider.future);
  return (container, session);
}

Future<void> _restore(ProviderContainer c) =>
    c.read(voiceControllerProvider.notifier).input.restoreVideoQuality();

const _stored = {
  'slimm.voice.distrusted_encoder': _amd,
  'slimm.voice.distrusted_encoder_app_version': '1.0.0',
};

void main() {
  test(
    'a reported verdict round-trips through preferences into the session',
    () async {
      final (c, session) = await _boot({});
      await _restore(c);
      expect(session.distrusted, isNull);

      session.heard!(_amd);
      await Future<void>.delayed(Duration.zero);
      expect(c.read(distrustedEncoderProvider), _amd);

      final prefs = await c.read(preferencesProvider.future);
      final saved = {
        for (final k in prefs.getKeys().where((k) => k.contains('distrusted')))
          k: prefs.getString(k)!,
      };
      expect(saved, _stored);
      final (again, next) = await _boot(saved);
      await _restore(again);
      expect(next.distrusted, _amd);
      expect(again.read(distrustedEncoderProvider), _amd);
    },
  );

  test('a different app version clears the verdict', () async {
    final (c, session) = await _boot(_stored, version: '1.1.0');
    await _restore(c);
    expect(session.distrusted, isNull);
    expect(c.read(distrustedEncoderProvider), isNull);
    final prefs = await c.read(preferencesProvider.future);
    expect(prefs.getString('slimm.voice.distrusted_encoder'), isNull);
    expect(
      prefs.getString('slimm.voice.distrusted_encoder_app_version'),
      isNull,
    );
  });

  test(
    'changing the hardware acceleration setting clears the verdict',
    () async {
      final (c, session) = await _boot(_stored);
      await _restore(c);
      expect(session.distrusted, _amd);

      await c
          .read(voiceSettingsControllerProvider.notifier)
          .setHardwareAcceleration(HardwareAcceleration.off);
      expect(session.distrusted, isNull);
      expect(c.read(distrustedEncoderProvider), isNull);
      final prefs = await c.read(preferencesProvider.future);
      expect(prefs.getString('slimm.voice.distrusted_encoder'), isNull);
    },
  );

  group('the Hardware acceleration row', () {
    Future<void> pumpRow(
      WidgetTester tester, {
      String? verdict,
      HardwareAcceleration setting = HardwareAcceleration.auto,
    }) async {
      SharedPreferences.setMockInitialValues({
        'slimm.voice.hardware_acceleration': setting.name,
      });
      await tester.pumpWidget(
        wrap(
          const HardwareAccelerationRow(),
          overrides: [
            ...ungatedSession(),
            distrustedEncoderProvider.overrideWith((ref) => verdict),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      await expectSettled(tester, 'hardware acceleration row');
    }

    testWidgets('says the encoder is unused when auto has a verdict', (
      tester,
    ) async {
      await pumpRow(tester, verdict: _amd);
      expect(find.text(_noVideo), findsOneWidget);
      expect(
        find.text('Use the GPU to encode your video when it can.'),
        findsNothing,
      );
    });

    testWidgets('keeps the usual line with no verdict', (tester) async {
      await pumpRow(tester);
      expect(find.text(_noVideo), findsNothing);
      expect(
        find.text('Use the GPU to encode your video when it can.'),
        findsOneWidget,
      );
    });

    testWidgets('keeps the usual line when the setting is off', (tester) async {
      await pumpRow(tester, verdict: _amd, setting: HardwareAcceleration.off);
      expect(find.text(_noVideo), findsNothing);
    });
  });
}
