// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings > Voice: the voice-commands switch waits for call
/// transcripts, and a phrase the server refuses says why under the field.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/settings/screens/admin/transcripts_card.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_toggle_row.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import '../../support/async_wait.dart';

const _tokens = api.TokenPair(
  userId: 'me',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 4102444800000,
);

Future<List<String>> _pump(
  WidgetTester tester, {
  required String mode,
  bool on = false,
}) async {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final patches = <String>[];
  var phrase = 'hey space';
  Map<String, Object?> settings() => {
    'name': 'slim-m',
    'join_policy': 'invite',
    'call_transcription': mode,
    'call_transcription_available': true,
    'voice_commands': on,
    'voice_command_phrase': phrase,
  };
  http.Response answer() => http.Response(
    jsonEncode(settings()),
    200,
    headers: {'content-type': 'application/json'},
  );
  final container = ProviderContainer(
    overrides: [
      apiProvider.overrideWith((ref) {
        final client = testApi((request) async {
          if (request.method == 'PATCH') {
            patches.add(request.body);
            final sent = jsonDecode(request.body) as Map<String, Object?>;
            if (sent['voice_command_phrase'] case final String typed) {
              phrase = typed;
              if (typed.contains(' ')) return answer();
              return http.Response(
                jsonEncode({'error': 'the wake phrase must be 2 to 4 words'}),
                400,
                headers: {'content-type': 'application/json'},
              );
            }
            on = true;
          }
          return answer();
        }, session: api.SessionStore(tokens: _tokens));
        ref.onDispose(client.close);
        return client;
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
          body: SingleChildScrollView(child: TranscriptsCard()),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return patches;
}

final _switch = find.byWidgetPredicate(
  (w) => w is SettingsToggleRow && w.label == 'Voice commands',
);

void main() {
  testWidgets(
    'the switch is off and says why while calls are not transcribed',
    (tester) async {
      final patches = await _pump(tester, mode: 'off');
      expect(find.text('Needs call transcripts turned on.'), findsOneWidget);
      expect(tester.widget<SettingsToggleRow>(_switch).onChanged, isNull);
      expect(patches, isEmpty);
    },
  );

  testWidgets('turning it on sends the switch, then a bad phrase says why', (
    tester,
  ) async {
    final patches = await _pump(tester, mode: 'always');
    expect(
      find.text(
        'After "hey space": mark, clip, note, pause, play, kick or timeout.',
      ),
      findsOneWidget,
    );
    tester.widget<SettingsToggleRow>(_switch).onChanged!(true);
    await tester.pump();
    await tester.pump();
    expect(patches.single, '{"voice_commands":true}');

    await tester.tap(find.bySemanticsLabel('Wake phrase, currently hey space'));
    await pumpFrames(tester, frames: 30);
    expect(find.text('2 to 4 words.'), findsOneWidget);
    await tester.enterText(
      find.byWidgetPredicate((w) => w is EditableText),
      'hey',
    );
    await tester.pump();
    await tester.tap(find.text('Save phrase'));
    await pumpFrames(tester);
    expect(patches.last, '{"voice_command_phrase":"hey"}');
    expect(
      find.textContaining('Could not save the wake phrase'),
      findsOneWidget,
      reason: 'the sheet stays open and says why',
    );
  });

  testWidgets('a new wake phrase closes the sheet and shows on the row', (
    tester,
  ) async {
    final patches = await _pump(tester, mode: 'always', on: true);
    await tester.tap(find.bySemanticsLabel('Wake phrase, currently hey space'));
    await pumpFrames(tester, frames: 30);
    await tester.enterText(
      find.byWidgetPredicate((w) => w is EditableText),
      'hey there hearth',
    );
    await tester.pump();
    await tester.tap(find.text('Save phrase'));
    await pumpFrames(tester, frames: 30);

    expect(patches.last, '{"voice_command_phrase":"hey there hearth"}');
    expect(find.text('Save phrase'), findsNothing);
    expect(find.text('hey there hearth'), findsOneWidget);
  });
}
