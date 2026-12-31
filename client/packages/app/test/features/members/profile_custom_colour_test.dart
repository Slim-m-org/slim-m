// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile colour row: what it shows, what each choice sends, and that a
/// refusal stays on screen.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/members/widgets/profile_colour_row.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';
import '../../support/async_wait.dart';
import '../../support/colour_picking.dart';
import '../../support/fake_api.dart';
import '../../support/toast_host.dart';

const _tokens = TokenPair(
  userId: 'self',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

class _Harness {
  final patches = <Map<String, dynamic>>[];
  int? customRgb;
  bool refuse = false;
}

Future<_Harness> _pump(
  WidgetTester tester, {
  int? customRgb,
  ValueNotifier<bool>? shown,
}) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final h = _Harness()..customRgb = customRgb;
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(SessionStore(tokens: _tokens)),
      mockApiOverride((request) async {
        const json = {'content-type': 'application/json'};
        if (request.url.path != '/me') return http.Response('', 404);
        if (request.method == 'PATCH') {
          if (h.refuse) {
            return http.Response(
              jsonEncode({'error': 'colour refused'}),
              400,
              headers: json,
            );
          }
          h.patches.add(jsonDecode(request.body) as Map<String, dynamic>);
        }
        return http.Response(
          jsonEncode({
            'id': 'self',
            'username': 'nc1107',
            'display_name': 'Nick',
            'created_at': 0,
            'permissions': 0,
            'profile_color': 0,
            'profile_color_rgb': h.customRgb,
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
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: shown ?? ValueNotifier(true),
            builder: (context, on, _) => on
                ? const SingleChildScrollView(child: ProfileColourRow())
                : const SizedBox(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return h;
}

Future<void> _saveHex(WidgetTester tester, String hex) =>
    pickHex(tester, 'Profile colour', hex);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a colour picked after the field left the screen does nothing', (
    tester,
  ) async {
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    final h = await _pump(tester, shown: shown);
    await openColourRow(tester, 'Profile colour');
    await pumpFrames(tester, frames: 20);

    shown.value = false;
    await tester.pump();
    await tester.enterText(hexField, '#3366CC');
    await tester.pump();
    await tester.tap(doneButton);
    await pumpFrames(tester, frames: 20);

    expect(tester.takeException(), isNull);
    expect(h.patches, isEmpty);
  });

  testWidgets('a custom colour sends the rgb and the nearest preset', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _saveHex(tester, '#3366CC');
    expect(h.patches.single, {
      'profile_color': nearestColourIndex(
        const Color(0xFF3366CC),
        AppCanvasColors.cursors,
      ),
      'profile_color_rgb': 0x3366CC,
    });
  });

  testWidgets('a preset shows in the row, and Done alone sends nothing', (
    tester,
  ) async {
    final h = await _pump(tester);
    final preset = hexOfColour(AppCanvasColors.cursors.first);
    expect(find.text(preset), findsOne);
    await openColourRow(tester, 'Profile colour');
    await tapAndPump(tester, doneButton);
    expect(h.patches, isEmpty);
  });

  testWidgets('Cancel in the picker sends nothing', (tester) async {
    final h = await _pump(tester);
    await openColourRow(tester, 'Profile colour');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(h.patches, isEmpty);
  });

  testWidgets('a refused custom colour stays visible as an error', (
    tester,
  ) async {
    final h = await _pump(tester);
    h.refuse = true;
    await _saveHex(tester, '#3366CC');
    expect(
      find.text('Could not save the profile colour. Colour refused.'),
      findsOneWidget,
    );
    expect(errorToasts(tester), isEmpty);
  });

  testWidgets('a custom colour is what the row shows', (tester) async {
    await _pump(tester, customRgb: 0x3366CC);
    expect(colourRow('Profile colour'), findsOne);
    expect(find.text('#3366CC'), findsOne);
  });
}
