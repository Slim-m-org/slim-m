// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The page about old messages in each of its states, and the hint above the
/// shell, on a phone and a desktop window, light, dark and with larger text.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/first_run/widgets/old_messages_hint.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';

import '../features/first_run/first_run_harness.dart';
import '../support/old_places_server.dart';
import '../ui_snapshot_support.dart';

const _viewports = {'phone': Size(390, 844), 'desktop': Size(1280, 800)};

const _looks = {
  'light': (Brightness.light, 1.0),
  'dark': (Brightness.dark, 1.0),
  'large': (Brightness.light, 1.3),
};

OldPlace _discord({int? brings = 1204}) =>
    OldPlace('discord', 'Night Owls', brings: brings);
OldPlace _slack() => OldPlace('slack', 'Owls and Sons Incorporated', brings: 3);

final _scenes = <String, OldPlacesServer Function()>{
  'one': () => OldPlacesServer([_discord()]),
  'both': () => OldPlacesServer([_discord(), _slack()]),
  'claimed': () => OldPlacesServer([_discord()]),
  'in_vain': () => OldPlacesServer([_discord(brings: null)]),
  'one_of_two': () => OldPlacesServer([_discord(), _slack()]),
  'unlinkable': () => OldPlacesServer([_slack()], linking: const {}),
  'trial': () => OldPlacesServer([_discord()]),
  'hint': () => OldPlacesServer([_discord(), _slack()]),
};

const _linked = {'claimed', 'in_vain', 'one_of_two'};

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: viewport, value: size) in _viewports.entries) {
    for (final MapEntry(key: look, value: (brightness, textScale))
        in _looks.entries) {
      testWidgets('old messages, $viewport, $look', (tester) async {
        for (final MapEntry(key: scene, value: serve) in _scenes.entries) {
          final server = serve();
          final rig = await pumpFirstRun(
            tester,
            size: size,
            brightness: brightness,
            textScale: textScale,
            respond: server.answer,
            isTrial: () => scene == 'trial',
            accountAge: Duration(days: scene == 'hint' ? 40 : 0),
            shell: const OldMessagesHintHost(
              child: Scaffold(body: Center(child: Text('The conversation'))),
            ),
            overrides: [
              liveEventsProvider.overrideWithValue(const Stream.empty()),
              initialSyncCompleteProvider.overrideWith((ref) => true),
            ],
          );
          if (_linked.contains(scene)) {
            server.link('discord');
            refreshMyLinks(rig.container);
            await settle(tester);
          }
          await writeSnapshot(
            tester,
            'old_messages_${scene}_${viewport}_$look',
          );
          await tester.pumpWidget(const SizedBox());
        }
      });
    }
  }
}
