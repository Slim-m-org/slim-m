// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// On every settings pane, personal and Space, and every page inside one, a
/// screen reader finds each control by itself; see
/// `support/swallowed_controls.dart` for what goes wrong otherwise.
///
/// The panes are read from the screen itself, so a new one is covered.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../support/swallowed_controls.dart';
import '../ui_snapshot_support.dart';

const _at = 1753600000000;

Map<String, Object?> _audit(int id, String action) => {
  'id': id,
  'actor_id': 'user-nick',
  'action': action,
  'target_id': 'c$id',
  'detail': {'name': 'room-$id'},
  'created_at': _at - id * 60000,
};

/// Lists the snapshots leave empty, so a pane's rows are there to look at.
final _lists = <String, Object>{
  // A run of the same change folds into one row that opens.
  '/space/audit-log': [
    for (var id = 9; id > 3; id--) _audit(id, 'channel.delete'),
    _audit(3, 'channel.create'),
  ],
  '/debug-logs': [
    for (final id in [1, 2])
      {
        'id': id,
        'user_id': 'user-ada',
        'username': 'ada',
        'display_name': 'Ada Lovelace',
        'note': 'The call dropped.',
        'app_version': '0.1.0+1',
        'platform': 'linux',
        'size_bytes': 2048,
        'created_at': _at,
      },
  ],
  '/bots': [
    {
      'user_id': 'bot-1',
      'username': 'jukebox',
      'display_name': 'Jukebox',
      'created_at': 0,
      'token_name': 'Jukebox',
      'role_id': 'role-jukebox',
      'permissions': 0,
      'online': false,
    },
  ],
  '/webhooks': [
    {
      'id': 'wh-1',
      'channel_id': 'c-general',
      'label': 'sonarr',
      'created_at': 0,
      'last_delivery_at': null,
      'created_by_display_name': 'Nick',
    },
  ],
  '/devices': [
    for (final id in ['one', 'two'])
      {
        'id': id,
        'name': 'Laptop $id',
        'created_at': 0,
        'last_seen_at': _at,
        'is_current': id == 'one',
      },
  ],
  '/soundboard': [
    {'id': 'clip-1', 'name': 'Air horn', 'duration_ms': 1500, 'created_at': 1},
  ],
};

Future<http.Response> _answer(http.Request request) async {
  final body = _lists[request.url.path];
  return body == null || request.method != 'GET'
      ? fixtureResponse(request)
      : http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
        );
}

/// Every list, one screenful after the other.
Future<Set<String>> _look(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
  final found = {...swallowedControls(tester)};
  final lists = tester
      .stateList<ScrollableState>(
        find.byWidgetPredicate(
          (w) => w is Scrollable && w.axis == Axis.vertical,
        ),
      )
      .toList();
  for (final list in lists) {
    while (list.mounted &&
        list.position.hasContentDimensions &&
        list.position.extentAfter > 0) {
      final at = list.position;
      at.jumpTo(
        (at.pixels + at.viewportDimension).clamp(0, at.maxScrollExtent),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      found.addAll(swallowedControls(tester));
    }
  }
  return found;
}

void main() {
  setUpAll(loadRealFonts);

  // A pane and something in it, so an empty or failed one cannot pass for it.
  const screens = {
    '/settings': {
      'appearance': 'More display options',
      'voice': 'Input sensitivity',
      'account-devices': 'Laptop two',
      'notifications': 'Notifications',
    },
    '/settings/space': {
      'audit-log': 'deleted 6 channels',
      'server-health&page=logs': 'The call dropped.',
      'dock': 'Code Blocks',
      'bots': 'Jukebox',
      'webhooks': 'sonarr',
      'soundboard': 'Air horn',
      'roles': '@everyone',
    },
  };
  for (final MapEntry(key: screen, value: some) in screens.entries) {
    for (final viewport in ['phone-portrait', 'desktop']) {
      testWidgets('$screen at $viewport', (tester) async {
        tester.view.physicalSize = viewports[viewport]!;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final handle = tester.ensureSemantics();
        final fixture = await fixtureContainer(
          extraOverrides: [
            apiProvider.overrideWith((ref) {
              final client = api.SlimmApi(
                baseUrl: Uri.parse('http://localhost:8080'),
                session: ref.watch(sessionProvider),
                httpClient: MockClient(_answer),
              );
              ref.onDispose(client.close);
              return client;
            }),
          ],
        );
        await withFixtureTeardown(tester, fixture, () async {
          final router = fixtureRouter(screen);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: fixture.container,
              child: MaterialApp.router(
                theme: buildTheme(Brightness.dark, AppTokens.dark),
                routerConfig: router,
                builder: appChromeBuilder,
              ),
            ),
          );
          await tester.pump();
          unawaited(router.push(screen));
          final problems = <String, Set<String>>{
            'the list': await _look(tester),
          };
          final panes = [
            for (final group
                in tester.allWidgets
                    .whereType<SettingsPanesScaffold>()
                    .single
                    .groups)
              for (final page in group.panes)
                if (page.tabs.isEmpty) page else ...page.tabs,
          ];
          final looked = <String>{};
          for (final pane in panes) {
            for (final page in [null, ...pane.subPages.keys]) {
              final query = page == null ? '' : '&page=$page';
              router.go('/channels/c-general');
              await tester.pump(const Duration(milliseconds: 400));
              unawaited(router.push('$screen?pane=${pane.id}$query'));
              problems['${pane.id}$query'] = await _look(tester);
              looked.add('${pane.id}$query');
              final text = some['${pane.id}$query'];
              if (text == null) continue;
              expect(
                find.textContaining(text, findRichText: true),
                findsWidgets,
                reason: '${pane.id}$query',
              );
            }
          }
          expect(looked, containsAll(some.keys));
          problems.removeWhere((_, found) => found.isEmpty);
          expect(problems, isEmpty);
          expect(tester.takeException(), isNull);
        });
        handle.dispose();
      });
    }
  }
}
