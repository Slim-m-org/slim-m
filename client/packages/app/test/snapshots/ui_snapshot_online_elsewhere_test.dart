// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every presence state side by side in the member list, with somebody online
/// in another Space among them, that person's profile card, and one's own
/// status, at desktop and phone. PNGs only under SLIMM_UI_SNAPSHOTS=1.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/providers.dart'
    show apiProvider, sessionProvider;
import 'package:slimm_test_support/slimm_test_support.dart';

import '../ui_snapshot_support.dart';

typedef _Person = ({String id, String name, Map<String, Object> presence});

const _people = <_Person>[
  (id: 'user-nick', name: 'Nick', presence: {'status': 'online'}),
  (id: 'user-ada', name: 'Ada Lovelace', presence: {'status': 'online'}),
  (
    id: 'user-grace',
    name: 'Grace Hopper',
    presence: {'status': 'online', 'elsewhere': true},
  ),
  (
    id: 'user-ren',
    name: 'Ren, on a phone',
    presence: {
      'status': 'online',
      'devices': ['mobile'],
    },
  ),
  (id: 'user-linus', name: 'Linus', presence: {'status': 'away'}),
  (id: 'user-sam', name: 'Sam', presence: {'status': 'dnd'}),
  (id: 'user-otto', name: 'Otto', presence: {'status': 'offline'}),
];

Map<String, Object?> _profile(_Person person) => {
  'id': person.id,
  'username': person.id.split('-').last,
  'display_name': person.name,
  'created_at': 1790000000000,
  'is_bot': false,
};

api.SlimmApi _space(Ref ref) => testApi((request) async {
  final path = request.url.path;
  final Object? body = path.endsWith('/members')
      ? _people.map(_profile).toList()
      : path == '/presence' && request.method == 'GET'
      ? [
          for (final p in _people) {'user_id': p.id, ...p.presence},
        ]
      : null;
  if (body == null) return fixtureResponse(request);
  return http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
}, session: ref.watch(sessionProvider));

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in const ['laptop-1280', 'phone-portrait']) {
    for (final surface in const ['list', 'card', 'own']) {
      final name = 'online-elsewhere-$surface-$viewport';
      testWidgets(name, (tester) async {
        Future<void> press(Finder what) async {
          await tester.tap(what);
          for (var i = 0; i < 5; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
        }

        await renderSurfaceThemes(
          tester,
          surface == 'own' ? '/channels' : '/channels/c-general',
          viewport,
          const ['dark', 'light'],
          (theme) => '$name-$theme',
          overrides: [apiProvider.overrideWith(_space)],
          afterSettle: (tester) async {
            if (surface == 'own') {
              await press(find.bySemanticsLabel('Change your status'));
            } else if (viewport.startsWith('phone')) {
              await press(find.bySemanticsLabel('Show members'));
            }
            if (surface == 'card') await press(find.text('Grace Hopper'));
            expect(
              find.text('Online in another Space'),
              surface == 'card' ? findsOneWidget : findsNothing,
            );
          },
        );
      });
    }
  }
}
