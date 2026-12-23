// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The invite card before and after Show invite, in both themes at desktop and
/// phone width. PNGs are written only under SLIMM_UI_SNAPSHOTS=1; otherwise
/// this asserts no overflow.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/widgets/invite_embed.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import 'support/mid_flight_capture.dart';
import 'ui_snapshot_support.dart';

const _community = {
  'usable': true,
  'community': {
    'name': 'Ridgeline',
    'description': 'Hikers and climbers planning the next weekend out',
    'member_count': 12,
    'online_count': 4,
  },
};

void main() {
  setUpAll(loadRealFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final (width, size) in [
    ('desktop', const Size(520, 330)),
    ('phone', const Size(360, 380)),
  ]) {
    for (final brightness in Brightness.values) {
      testWidgets('invite cards $width ${brightness.name}', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final client = MockClient(
          (request) async => http.Response(jsonEncode(_community), 200),
        );
        final dark = brightness == Brightness.dark;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              serverUrlProvider.overrideWithValue(
                Uri.parse('https://home.example'),
              ),
              probeApiProvider.overrideWithValue(
                (baseUrl) => api.SlimmApi(
                  baseUrl: baseUrl,
                  httpClient: client,
                  unvouched: true,
                ),
              ),
            ],
            child: RepaintBoundary(
              key: snapshotBoundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildTheme(
                  brightness,
                  dark ? AppTokens.dark : AppTokens.light,
                ),
                home: const Scaffold(
                  body: Padding(
                    padding: EdgeInsets.all(AppSpacing.s16),
                    child: InviteEmbedList(
                      urls: [
                        'https://friends.example.org/invite/abc123',
                        'https://a-rather-long-community-host-name.homelab.example.net:8443/invite/x',
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final name = 'invite-card-$width-${brightness.name}';
        await tester.pump();
        await expectSettled(tester, '$name-held');
        await writeSnapshot(tester, '$name-held');

        await tester.tap(find.text('Show invite').first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        await expectSettled(tester, '$name-shown');
        await writeSnapshot(tester, '$name-shown');
        expect(find.text('Ridgeline'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
