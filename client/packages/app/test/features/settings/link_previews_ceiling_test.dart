// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The operator's setting is a ceiling: with it off the server answers 200
/// with `enabled: false` whatever was asked. The switch must then say why it
/// is off instead of "Saved" and jumping back.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/link_previews_section.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_save_feedback.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_toggle_row.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

const _tokens = api.TokenPair(
  userId: 'admin',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

void main() {
  /// Turns previews on; answers whether the switch is on and a save was shown.
  Future<({bool on, bool saved})> turnOn(
    WidgetTester tester, {
    required bool operatorAllows,
    bool? saysAllowed,
    void Function(StreamController<api.ServerEvent>, void Function())? then,
  }) async {
    var stored = false;
    final events = StreamController<api.ServerEvent>.broadcast();
    addTearDown(events.close);
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        liveEventsProvider.overrideWithValue(events.stream),
        mockApiOverride((request) async {
          if (request.url.path == '/space/settings') {
            return http.Response(
              jsonEncode({
                'join_policy': 'invite',
                'link_previews_allowed': ?saysAllowed,
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (request.method == 'PATCH') {
            stored = (jsonDecode(request.body) as Map)['enabled'] as bool;
          }
          return http.Response(
            jsonEncode({'enabled': stored && operatorAllows}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(
            body: SingleChildScrollView(child: LinkPreviewsSection()),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final toggle = find.byWidgetPredicate(
      (w) => w is SettingsToggleRow && w.label == 'Preview links',
    );
    tester.widget<SettingsToggleRow>(toggle).onChanged?.call(true);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final on = tester.widget<SettingsToggleRow>(toggle).value;
    if (then != null) {
      then(events, () => stored = false);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      return (on: tester.widget<SettingsToggleRow>(toggle).value, saved: false);
    }
    final feedback = find.byWidgetPredicate(
      (w) => w is SettingsSaveFeedback && w.tick > 0,
    );
    return (on: on, saved: feedback.evaluate().isNotEmpty);
  }

  testWidgets('control: where the operator allows it, on stays on', (
    tester,
  ) async {
    final after = await turnOn(tester, operatorAllows: true);
    expect(after, (on: true, saved: true));
  });

  testWidgets('a choice the server did not take is not shown as saved', (
    tester,
  ) async {
    final after = await turnOn(tester, operatorAllows: false);
    expect(after.on, isFalse);
    expect(after.saved, isFalse);
  });

  testWidgets('a server that says they are not allowed offers no switch', (
    tester,
  ) async {
    final after = await turnOn(
      tester,
      operatorAllows: false,
      saysAllowed: false,
    );
    expect(after, (on: false, saved: false));
    expect(
      find.text('Whoever runs this server has to allow this first.'),
      findsOneWidget,
    );
  });

  testWidgets("another admin's change arrives", (tester) async {
    final after = await turnOn(
      tester,
      operatorAllows: true,
      then: (events, turnedOffElsewhere) {
        turnedOffElsewhere();
        events.add(const api.SpaceSettingsChanged());
      },
    );
    expect(after.on, isFalse);
  });
}
