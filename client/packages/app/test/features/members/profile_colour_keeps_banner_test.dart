// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile colour (ring, card accent, cursor) and the banner image are two
/// settings: picking a colour over an image banner changes the colour and
/// leaves the image, and only Remove drops the image.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/avatar_settings_section.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/async_wait.dart';
import '../../support/colour_picking.dart';
import '../../support/fake_api.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

class _Server {
  final requests = <String>[];
  bool refuseColour = false;
  bool bannerSet = true;
  int colour = 0;

  int get meReads => requests.where((r) => r == 'GET /me').length;
}

Future<_Server> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final server = _Server();
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride((request) async {
        const json = {'content-type': 'application/json'};
        server.requests.add('${request.method} ${request.url.path}');
        if (request.url.path == '/me/banner') {
          server.bannerSet = false;
          return http.Response('', 204);
        }
        if (request.method == 'PATCH' && server.refuseColour) {
          return http.Response(
            jsonEncode({'error': 'colour refused'}),
            400,
            headers: json,
          );
        }
        if (request.method == 'PATCH') {
          server.colour =
              (jsonDecode(request.body) as Map)['profile_color'] as int;
        }
        return http.Response(
          jsonEncode({
            'id': 'self',
            'username': 'nc1107',
            'display_name': 'Nick',
            'created_at': 0,
            'permissions': 0,
            'profile_color': server.colour,
            'banner_updated_at': server.bannerSet ? 7 : null,
          }),
          200,
          headers: json,
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SingleChildScrollView(child: AvatarSettingsSection()),
        ),
      ),
    ),
  );
  await waitUntil(tester, () => server.meReads > 0);
  return server;
}

final _green = hexOfColour(AppCanvasColors.cursors[4]);

Future<void> _tapGreen(WidgetTester tester, _Server server) async {
  await pickHex(tester, 'Profile colour', _green);
  await waitUntil(tester, () => server.colour == 4);
}

bool _shows(WidgetTester tester, int preset) => find
    .text(hexOfColour(AppCanvasColors.cursors[preset]))
    .evaluate()
    .isNotEmpty;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('picking a colour over an image banner keeps the banner', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final server = await _pump(tester);
    expect(_shows(tester, 0), isTrue);
    server.requests.clear();

    await _tapGreen(tester, server);

    expect(server.requests, contains('PATCH /me'));
    expect(server.requests, isNot(contains('DELETE /me/banner')));
    expect(server.bannerSet, isTrue);
    expect(find.text('Image'), findsOneWidget);
    expect(_shows(tester, 4), isTrue);
    expect(_shows(tester, 0), isFalse);
    semantics.dispose();
  });

  testWidgets('the colour sits on its own row below the banner', (
    tester,
  ) async {
    await _pump(tester);
    final banner = tester.getRect(
      find.bySemanticsLabel('Change profile banner image'),
    );
    final colour = tester.getRect(colourRow('Profile colour'));
    expect(colour.top, greaterThanOrEqualTo(banner.bottom));
  });

  testWidgets('Remove drops the banner image and does not touch the colour', (
    tester,
  ) async {
    final server = await _pump(tester);
    server.requests.clear();

    await tester.tap(find.bySemanticsLabel('Remove profile banner'));
    await waitUntil(tester, () => !server.bannerSet);

    expect(server.requests.first, 'DELETE /me/banner');
    expect(server.requests, isNot(contains('PATCH /me')));
    expect(find.text('Image'), findsNothing);
    expect(colourRow('Profile colour'), findsOne);
  });

  testWidgets('a refused colour leaves the banner image alone', (tester) async {
    final server = await _pump(tester);
    server.refuseColour = true;

    await pickHex(tester, 'Profile colour', _green);
    await waitUntil(tester, () => server.requests.contains('PATCH /me'));

    expect(server.requests, isNot(contains('DELETE /me/banner')));
    expect(server.bannerSet, isTrue);
    expect(
      find.text('Could not save the profile colour. Colour refused.'),
      findsOneWidget,
    );
  });
}
