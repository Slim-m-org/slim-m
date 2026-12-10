// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Video limits section on the Space voice screen: it shows the served
/// limits and patches a changed codec or bitrate cap, keeping the other field.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/space_voice_screen.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';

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

    await tester.ensureVisible(find.text('Software'));
    await tester.tap(find.text('Software'));
    await waitUntil(tester, () => patches.isNotEmpty);
    await tester.ensureVisible(find.text('2.5 Mbps'));
    await tester.tap(find.text('2.5 Mbps'));
    await waitUntil(tester, () => patches.length == 2);

    expect(patches, [
      {'codec': 'software', 'max_bitrate_kbps': 0},
      {'codec': 'software', 'max_bitrate_kbps': 2500},
    ]);
  });

  for (final width in [360.0, 440.0]) {
    testWidgets('no bitrate label is cut off at $width', (tester) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final client = MockClient((request) async {
        if (request.url.path == '/space/video-limits') {
          return _json({'codec': 'auto', 'max_bitrate_kbps': 0});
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
      await pumpFrames(tester, frames: 30);
      await tester.ensureVisible(find.text('2.5 Mbps'));
      await tester.pump();

      for (final label in ['Automatic', '1 Mbps', '2.5 Mbps', '10 Mbps']) {
        final box = tester.renderObject<RenderParagraph>(find.text(label));
        final natural = (TextPainter(
          text: box.text,
          textDirection: TextDirection.ltr,
        )..layout()).width;
        expect(
          box.size.width,
          greaterThanOrEqualTo(natural - 0.5),
          reason: label,
        );
      }
    });
  }
}
