// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The direct messages screen: every conversation newest first, searchable by name,
/// nickname, username or group name, with those who left.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/features/channels/widgets/conversation_row.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_data/data.dart';
import 'package:slimm_design_system/design_system.dart';

import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';
import 'package:slimm_test_support/slimm_test_support.dart';
import '../../ui_snapshot_support.dart';

Future<http.Response> _respond(http.Request request) async {
  if (request.url.path == '/members') {
    return jsonHttpResponse([
      {
        'id': 'u-nick',
        'username': 'quartz',
        'display_name': 'Mo',
        'created_at': 0,
        'roles': <String>[],
      },
    ]);
  }
  return fixtureResponse(request);
}

api.Channel _dm(String id, String name, int at, {String? peer}) => api.Channel(
  id: id,
  name: name,
  kind: 'dm',
  createdAt: at,
  dmParticipantId: peer,
  dmMemberIds: peer == null ? const ['user-nick', 'a', 'b'] : const [],
);

Future<({ProviderContainer container, SlimmDatabase db})> _pump(
  WidgetTester tester, {
  required List<api.Channel> dms,
  Size size = const Size(390, 844),
  List<Override> extra = const [],
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      ...extra,
      apiProvider.overrideWith((ref) {
        final client = api.SlimmApi(
          baseUrl: Uri.parse('http://localhost:8080'),
          session: ref.watch(sessionProvider),
          httpClient: MockClient(_respond),
        );
        ref.onDispose(client.close);
        return client;
      }),
    ],
  );
  final store = await fixture.container.read(storeProvider.future);
  for (final held in await store.allChannels()) {
    if (held.kind == 'dm') await store.removeChannel(held.id);
  }
  await store.upsertChannels(dms);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: fixture.container,
      child: MaterialApp.router(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        routerConfig: fixtureRouter('/channels'),
        builder: appChromeBuilder,
      ),
    ),
  );
  await _frames(tester);
  return fixture;
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 350));
  }
}

final _screen = find.byKey(const ValueKey('all-messages-screen'));
final _unreadOnly = find.byKey(const ValueKey('all-messages-unread'));
final _search = find.byKey(const ValueKey('all-messages-search'));

Future<void> _open(WidgetTester tester) async {
  GoRouter.of(
    tester.element(find.text('general').first),
  ).push('/messages').ignore();
  await _frames(tester);
}

/// The listed conversations, top to bottom.
List<String> _listed(WidgetTester tester) {
  final rows = find.descendant(
    of: _screen,
    matching: find.byWidgetPredicate(
      (w) => w is ConversationRow && w.key != null,
    ),
  );
  final found = [
    for (final e in rows.evaluate())
      (
        (e.widget as ConversationRow).channel.name,
        tester.getTopLeft(find.byWidget(e.widget)).dy,
      ),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
  return [for (final row in found) row.$1];
}

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(_search, text);
  await _frames(tester);
}

final _people = [
  _dm('dm-old', 'Ada', 1, peer: 'u-ada'),
  _dm('dm-nick', 'Mo', 2, peer: 'u-nick'),
  _dm('dm-group', 'Allotment crew', 3),
  _dm('dm-gone', 'Priya', 4, peer: 'u-left'),
  _dm('dm-self', 'Notes', 5, peer: 'user-nick'),
];

void main() {
  testWidgets('lists every conversation newest first and searches names, '
      'nicknames, usernames and groups, people who left included', (
    tester,
  ) async {
    final fixture = await _pump(tester, dms: _people);
    await withFixtureTeardown(tester, fixture, () async {
      await _open(tester);
      expect(_listed(tester).where((n) => n != 'Notes'), [
        'Priya',
        'Allotment crew',
        'Mo',
        'Ada',
      ]);

      await _type(tester, 'PRI');
      expect(_listed(tester), ['Priya']);
      await _type(tester, 'quar');
      expect(_listed(tester), ['Mo']);
      await _type(tester, 'allot');
      expect(_listed(tester), ['Allotment crew']);
      await _type(tester, 'zzz');
      expect(find.text('No conversation matches'), findsOneWidget);

      await tester.tap(find.text('Search messages'));
      await _frames(tester);
      expect(find.text('zzz'), findsWidgets);
      expect(find.byKey(const Key('command-palette-input')), findsOneWidget);
    });
  });

  testWidgets('the unread filter leaves only unread ones', (tester) async {
    final fixture = await _pump(tester, dms: _people);
    await withFixtureTeardown(tester, fixture, () async {
      await _open(tester);
      await tester.tap(_unreadOnly);
      await _frames(tester);
      expect(find.text('Nothing unread'), findsOneWidget);

      await tester.tap(find.text('Show all'));
      await _frames(tester);
      expect(_listed(tester), hasLength(_people.length));
      await tester.tap(_unreadOnly);

      final store = await fixture.container.read(storeProvider.future);
      await store.applyMessage(
        const api.Message(
          id: 'm1',
          channelId: 'dm-old',
          authorId: 'u-ada',
          authorDisplayName: 'Ada',
          seq: 1,
          content: 'hi',
          createdAt: 99,
          editedAt: null,
        ),
      );
      await _frames(tester);
      expect(_listed(tester), ['Ada']);
    });
  });

  testWidgets('with nothing to list it says so', (tester) async {
    final fixture = await _pump(tester, dms: const []);
    await withFixtureTeardown(tester, fixture, () async {
      await _open(tester);
      expect(find.text('No conversations yet'), findsOneWidget);
      expect(_search, findsNothing);
      await tester.tap(
        find.descendant(of: _screen, matching: find.text('New message')),
      );
      await _frames(tester);
      expect(find.text('Pick someone'), findsOneWidget);
    });
  });

  testWidgets('offline it lists what is stored and says so', (tester) async {
    final fixture = await _pump(tester, dms: _people);
    await withFixtureTeardown(tester, fixture, () async {
      fixture.container.read(hasFailedSinceLiveProvider.notifier).state = true;
      await _open(tester);
      expect(
        find.descendant(
          of: _screen,
          matching: find.text('Offline. Showing saved messages.'),
        ),
        findsOneWidget,
      );
      expect(_listed(tester), contains('Priya'));
    });
  });

  testWidgets('a failed read stays on screen with a retry', (tester) async {
    var fail = true;
    final fixture = await _pump(
      tester,
      dms: _people,
      extra: [
        dmChannelsProvider.overrideWith(
          (ref) => fail
              ? Stream.error(StateError('disk'))
              : Stream.value(const <Channel>[]),
        ),
      ],
    );
    await withFixtureTeardown(tester, fixture, () async {
      await _open(tester);
      expect(find.text('Could not load your direct messages.'), findsOneWidget);
      fail = false;
      await tester.tap(find.text('Retry'));
      await _frames(tester);
      expect(find.text('Could not load your direct messages.'), findsNothing);
    });
  });

  testWidgets('a turned phone keeps the filter beside the search', (
    tester,
  ) async {
    final fixture = await _pump(
      tester,
      dms: _people,
      size: const Size(844, 390),
    );
    await withFixtureTeardown(tester, fixture, () async {
      await _open(tester);
      final search = tester.getRect(_search);
      expect(
        tester.getCenter(_unreadOnly).dy,
        inInclusiveRange(search.top, search.bottom),
      );
    });
  });

  testWidgets('Escape and back return to where one was', (tester) async {
    final fixture = await _pump(
      tester,
      dms: _people,
      size: const Size(1280, 900),
    );
    await withFixtureTeardown(tester, fixture, () async {
      await _open(tester);
      expect(_screen, findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _frames(tester);
      expect(_screen, findsNothing);
      expect(find.text('general'), findsWidgets);
    });
  });
}
