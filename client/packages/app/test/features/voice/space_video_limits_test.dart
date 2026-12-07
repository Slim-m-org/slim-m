// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The space's video limits reach the session a sender publishes with, and the
/// share quality settings say when the bitrate cap holds a tier down.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show SessionStore, SlimmApi;
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/video_quality_labels.dart';
import 'package:slimm_app/src/providers/providers.dart'
    show apiProvider, sessionProvider;
import 'package:slimm_rtc/rtc.dart';

import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'voice_call_controls_harness.dart';
import 'voice_settings_screen_harness.dart' show tokens;

class _RecordingSession extends InertSession {
  SpaceCodecPreference? codec;
  int? maxBitrateKbps;

  @override
  void setSpaceVideoLimits({
    required SpaceCodecPreference codec,
    required int maxBitrateKbps,
  }) {
    this.codec = codec;
    this.maxBitrateKbps = maxBitrateKbps;
  }
}

SlimmApi _versionApi(Map<String, Object?> extra) => SlimmApi(
  baseUrl: Uri.parse('http://localhost:8080'),
  httpClient: MockClient(
    (_) async => http.Response(
      jsonEncode({
        'name': 'slim-m',
        'version': '0.0.0',
        'protocol': 1,
        ...extra,
      }),
      200,
      headers: {'content-type': 'application/json'},
    ),
  ),
);

Future<_RecordingSession> _refresh(
  WidgetTester tester,
  Map<String, Object?> versionFields,
) async {
  SharedPreferences.setMockInitialValues({});
  final session = _RecordingSession();
  final container = await pumpVoiceCallDock(
    tester,
    const VoiceFlags(state: VoiceSessionState.connected),
    width: 900,
    touch: false,
    session: session,
    extraOverrides: [
      sessionProvider.overrideWithValue(SessionStore(tokens: tokens)),
      apiProvider.overrideWith((ref) => _versionApi(versionFields)),
    ],
  );
  await container
      .read(voiceControllerProvider.notifier)
      .input
      .refreshSpaceVideoLimits();
  return session;
}

void main() {
  testWidgets('the served codec preference and cap reach the session', (
    tester,
  ) async {
    final session = await _refresh(tester, {
      'video_codec_preference': 'software',
      'video_max_bitrate_kbps': 2500,
    });

    expect(session.codec, SpaceCodecPreference.software);
    expect(session.maxBitrateKbps, 2500);
  });

  testWidgets('an older server leaves the limits automatic', (tester) async {
    final session = await _refresh(tester, {});

    expect(session.codec, SpaceCodecPreference.auto);
    expect(session.maxBitrateKbps, 0);
  });

  test('the note appears only when the cap holds the tier down', () {
    const tier = ScreenShareQuality.standard;
    expect(shareBitrateCapNote(tier, 0), isNull);
    expect(shareBitrateCapNote(tier, 20000), isNull);
    expect(
      shareBitrateCapNote(tier, 2500),
      'Your space limits video to 2.5 Mbps.',
    );
  });

  test('bitrates read as Automatic or megabits', () {
    expect(videoBitrateLabel(0), 'Automatic');
    expect(videoBitrateLabel(5000), '5 Mbps');
    expect(videoBitrateLabel(1500), '1.5 Mbps');
  });
}
