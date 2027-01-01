// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The folded Video and connection row on the Calls page: it says what is
/// limited, and patches a changed codec or bitrate cap, keeping the other field.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/space_voice_screen.dart';
import 'package:slimm_app/src/features/settings/screens/admin/video_limits_rows.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/settings_select.dart';
import '../../support/space_screens.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

http.Response _json(Map<String, dynamic> body) => http.Response(
  jsonEncode(body),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  testWidgets('shows the served limits and patches each change whole', (
    tester,
  ) async {
    Map<String, dynamic> limits = {'codec': 'auto', 'max_bitrate_kbps': 0};
    final patches = <Map<String, dynamic>>[];
    var served = false;
    final client = MockClient((request) async {
      if (request.url.path == '/space/video-limits') {
        if (request.method == 'PATCH') {
          limits = Map<String, dynamic>.from(jsonDecode(request.body) as Map);
          patches.add(limits);
        }
        served = true;
        return _json(limits);
      }
      return _json({'enabled': false, 'max_height': 2160});
    });
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        apiProvider.overrideWith((ref) {
          final built = api.SlimmApi(
            baseUrl: Uri.parse('http://localhost:8080'),
            session: ref.watch(sessionProvider),
            httpClient: client,
          );
          ref.onDispose(built.close);
          return built;
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(body: SpaceVoiceScreen()),
        ),
      ),
    );
    await waitUntil(tester, () => served);
    await waitUntil(tester, () => true);

    expect(find.text('Codec'), findsNothing);
    await _openFold(tester);
    await tester.ensureVisible(find.text('Software'));
    await tester.pump();
    await tester.tap(find.text('Software'));
    await waitUntil(tester, () => patches.isNotEmpty);
    await choose(tester, 'Maximum bitrate', '2.5 Mbps');
    await waitUntil(tester, () => patches.length == 2);

    expect(patches, [
      {'codec': 'software', 'max_bitrate_kbps': 0},
      {'codec': 'software', 'max_bitrate_kbps': 2500},
    ]);
    expect(find.text('Software, 2.5 Mbps'), findsOneWidget);
  });

  test('the folded row says what is limited', () {
    expect(videoLimitsSummary(null), '');
    expect(
      videoLimitsSummary(
        const api.SpaceVideoLimits(codec: 'auto', maxBitrateKbps: 0),
      ),
      'Automatic',
    );
    expect(
      videoLimitsSummary(
        const api.SpaceVideoLimits(codec: 'h264', maxBitrateKbps: 0),
      ),
      'H.264',
    );
  });
}

Future<void> _openFold(WidgetTester tester) async {
  final fold = find.byKey(videoConnectionFoldKey);
  await tester.ensureVisible(fold);
  await tester.pump();
  await tester.tap(fold);
  await pumpFrames(tester, frames: 30);
}
