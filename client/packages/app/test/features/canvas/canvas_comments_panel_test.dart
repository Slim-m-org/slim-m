// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The comment thread panel: reading, adding, editing, resolving, the `@` suggestions and who may do what.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/canvas/widgets/canvas_comments_panel.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart'
    show membersProvider;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';

const _json = {'content-type': 'application/json'};

api.UserProfile _person(String id, String name) =>
    api.UserProfile(id: id, username: id, displayName: name, createdAt: 0);

Map<String, dynamic> _comment(String id, String author, String body) => {
  'id': id,
  'channel_id': 'c1',
  'object_id': 'o1',
  'author_id': author,
  'body': body,
  'created_at': 1,
  'edited_at': null,
  'mentions': <String>[],
};

class _Server {
  _Server({this.failWrites = false});

  final bool failWrites;
  final requests = <String>[];
  final bodies = <Map<String, dynamic>>[];
  bool resolved = false;
  final blocked = <String>[];

  /// Holds back the answer to a write while set.
  Completer<void>? hold;
  List<Map<String, dynamic>> comments = [
    _comment('k1', 'me', 'mine'),
    _comment('k2', 'ben', 'theirs'),
  ];

  Future<http.Response> handle(http.Request request) async {
    if (request.url.path == '/blocks') {
      return http.Response(jsonEncode(blocked), 200, headers: _json);
    }
    requests.add('${request.method} ${request.url.path}');
    final write = request.method != 'GET';
    if (write && request.body.isNotEmpty) {
      bodies.add(jsonDecode(request.body) as Map<String, dynamic>);
    }
    if (write) await hold?.future;
    if (write && failWrites) {
      return http.Response(jsonEncode({'error': 'boom'}), 500, headers: _json);
    }
    if (request.url.path.endsWith('/comment-counts')) {
      return http.Response(
        jsonEncode({'objects': <Object>[], 'version': 1}),
        200,
        headers: _json,
      );
    }
    switch (request.method) {
      case 'POST':
        final sent = bodies.last;
        final made = _comment(
          sent['id'] as String,
          'me',
          sent['body'] as String,
        );
        comments = [...comments, made];
        return http.Response(jsonEncode(made), 201, headers: _json);
      case 'PATCH':
        final edited = _comment(
          request.url.pathSegments.last,
          'me',
          bodies.last['body'] as String,
        );
        comments = [
          for (final c in comments)
            if (c['id'] == edited['id']) edited else c,
        ];
        return http.Response(jsonEncode(edited), 200, headers: _json);
      case 'PUT':
        resolved = true;
        return http.Response('', 204);
      case 'DELETE':
        resolved = false;
        return http.Response('', 204);
      default:
        return http.Response(
          jsonEncode({
            'comments': comments,
            'resolved': resolved,
            'version': 1,
          }),
          200,
          headers: _json,
        );
    }
  }
}

Future<void> _open(
  WidgetTester tester,
  _Server server, {
  bool canWrite = true,
  bool canModerate = false,
}) async {
  tester.view.physicalSize = const Size(900, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'me',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 4102444800000,
          ),
        ),
      ),
      liveEventsProvider.overrideWithValue(const Stream.empty()),
      syncControllerProvider.overrideWith(
        (ref) => StubSyncController(ref, SyncStatus.offline),
      ),
      meProvider.overrideWith(
        (ref) async => const api.Me(
          id: 'me',
          username: 'me',
          displayName: 'Me',
          createdAt: 0,
          permissions: 0,
        ),
      ),
      userProfileProvider.overrideWith(
        (ref, id) async => _person(
          id,
          id == 'me'
              ? 'Me'
              : id == 'ben'
              ? 'Ben'
              : 'Someone',
        ),
      ),
      membersProvider.overrideWith(
        (ref) async => [_person('me', 'Me'), _person('ben', 'Ben')],
      ),
      myChannelPermissionsProvider('c1').overrideWithValue(0),
      mockApiOverride(server.handle),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: CanvasCommentsPanel(
              channelId: 'c1',
              objectId: 'o1',
              canWrite: canWrite,
              canModerate: canModerate,
            ),
          ),
        ),
      ),
    ),
  );
  await waitUntil(tester, () => server.requests.isNotEmpty);
}

Finder get _field => find.byKey(const ValueKey('canvas-comment-field'));

String _typed(WidgetTester tester) =>
    tester.widget<AppInput>(_field).controller!.text;

void main() {
  testWidgets('a blocked member\'s comment is not shown', (tester) async {
    final server = _Server()..blocked.add('ben');
    await _open(tester, server);
    await waitUntil(tester, () => find.text('mine').evaluate().isNotEmpty);

    expect(find.text('mine'), findsOneWidget);
    expect(find.text('theirs'), findsNothing);
  });

  testWidgets('a thread of only blocked comments says they are hidden', (
    tester,
  ) async {
    final server = _Server()
      ..blocked.add('ben')
      ..comments = [_comment('k2', 'ben', 'theirs')];
    await _open(tester, server);
    await waitUntil(
      tester,
      () => find.textContaining('you blocked').evaluate().isNotEmpty,
    );

    expect(find.text('No comments yet.'), findsNothing);
    expect(find.text('theirs'), findsNothing);
  });

  testWidgets('shows the thread, and lets you edit and delete only your own', (
    tester,
  ) async {
    await _open(tester, _Server());

    expect(find.text('mine'), findsOneWidget);
    expect(find.text('theirs'), findsOneWidget);
    final mineRow = find.byKey(const ValueKey('canvas-comment-k1'));
    final theirsRow = find.byKey(const ValueKey('canvas-comment-k2'));
    expect(
      find.descendant(of: mineRow, matching: find.byTooltip('Edit comment')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: mineRow, matching: find.byTooltip('Delete comment')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: theirsRow,
        matching: find.byTooltip('Delete comment'),
      ),
      findsNothing,
    );
    expect(
      find.descendant(of: theirsRow, matching: find.byTooltip('Edit comment')),
      findsNothing,
    );
  });

  testWidgets(
    'a moderator may delete a comment that is not theirs, never edit it',
    (tester) async {
      await _open(tester, _Server(), canModerate: true);

      final theirsRow = find.byKey(const ValueKey('canvas-comment-k2'));
      expect(
        find.descendant(
          of: theirsRow,
          matching: find.byTooltip('Delete comment'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: theirsRow,
          matching: find.byTooltip('Edit comment'),
        ),
        findsNothing,
      );
    },
  );

  for (final moderating in [false, true]) {
    final whose = moderating ? 'k2' : 'k1';
    testWidgets(
      'deleting ${moderating ? "somebody else's" : 'your own'} comment asks first',
      (tester) async {
        final server = _Server();
        await _open(tester, server, canModerate: moderating);
        final bin = find.descendant(
          of: find.byKey(ValueKey('canvas-comment-$whose')),
          matching: find.byTooltip('Delete comment'),
        );
        bool deleted() => server.requests.any((r) => r.startsWith('DELETE'));

        await tester.tap(bin);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Delete comment?'), findsOneWidget);
        expect(deleted(), isFalse);
        await tester.tap(find.text('Cancel'));
        await tester.pump(const Duration(seconds: 1));
        expect(deleted(), isFalse);

        await tester.tap(bin);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.text('Delete'));
        await waitUntil(tester, deleted);
        await tester.pump(const Duration(seconds: 1));
      },
    );
  }

  testWidgets('a spectator reads the thread and has no box to type in', (
    tester,
  ) async {
    await _open(tester, _Server(), canWrite: false);

    expect(find.text('theirs'), findsOneWidget);
    expect(_field, findsNothing);
    expect(find.text('Resolve'), findsNothing);
    expect(find.byTooltip('Edit comment'), findsNothing);
    expect(find.byTooltip('Delete comment'), findsNothing);
  });

  testWidgets(
    'posting sends a minted id and the text, lands the comment and empties the box',
    (tester) async {
      final server = _Server();
      await _open(tester, server);

      await tester.enterText(_field, 'looks good');
      await tester.tap(find.byTooltip('Post comment'));
      await waitUntil(tester, () => server.bodies.isNotEmpty);

      expect(server.bodies.single['body'], 'looks good');
      expect(server.bodies.single['id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(find.text('looks good'), findsOneWidget);
      expect(_typed(tester), isEmpty);
    },
  );

  testWidgets(
    'typing @ offers the members and picking one writes the mention',
    (tester) async {
      await _open(tester, _Server());

      await tester.tap(_field);
      await tester.enterText(_field, 'cc @be');
      await pumpFrames(tester, frames: 3);
      expect(
        find.byKey(const ValueKey('canvas-comment-suggestions')),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      expect(_typed(tester), 'cc @ben ');
    },
  );

  testWidgets('resolve marks the thread and offers Reopen', (tester) async {
    final server = _Server();
    await _open(tester, server);

    await tester.tap(find.text('Resolve'));
    await waitUntil(tester, () => server.resolved);

    expect(find.text('Reopen'), findsOneWidget);
    expect(find.text('Comments - resolved'), findsOneWidget);
  });

  testWidgets(
    'a refused write shows an inline error, keeps the draft and uses no snack bar',
    (tester) async {
      final server = _Server(failWrites: true);
      await _open(tester, server);

      await tester.enterText(_field, 'keep me');
      await tester.tap(find.byTooltip('Post comment'));
      await waitUntil(tester, () => server.bodies.isNotEmpty);

      expect(find.text('That did not go through. Try again.'), findsOneWidget);
      expect(_typed(tester), 'keep me');
    },
  );

  testWidgets('a refused edit keeps the field open with the typed text', (
    tester,
  ) async {
    final server = _Server(failWrites: true);
    await _open(tester, server);
    final mineRow = find.byKey(const ValueKey('canvas-comment-k1'));

    await tester.tap(
      find.descendant(of: mineRow, matching: find.byTooltip('Edit comment')),
    );
    await tester.pump();
    final field = find.descendant(of: mineRow, matching: _field);
    await tester.enterText(field, 'a better comment');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await waitUntil(tester, () => server.bodies.isNotEmpty);
    await pumpFrames(tester, frames: 3);

    expect(find.text('That did not go through. Try again.'), findsOneWidget);
    expect(find.text('a better comment'), findsOneWidget);
  });

  testWidgets('cancelling an edit closes the field and keeps the comment', (
    tester,
  ) async {
    final server = _Server();
    await _open(tester, server);
    final mineRow = find.byKey(const ValueKey('canvas-comment-k1'));

    await tester.tap(
      find.descendant(of: mineRow, matching: find.byTooltip('Edit comment')),
    );
    await tester.pump();
    await tester.enterText(
      find.descendant(of: mineRow, matching: _field),
      'never sent',
    );
    await tester.tap(find.byTooltip('Cancel edit'));
    await tester.pump();

    expect(find.text('mine'), findsOneWidget);
    expect(find.text('never sent'), findsNothing);
    expect(server.bodies, isEmpty);
  });

  testWidgets('a reply to a cancelled edit leaves the next edit open', (
    tester,
  ) async {
    final server = _Server()..hold = Completer<void>();
    await _open(tester, server);
    final mineRow = find.byKey(const ValueKey('canvas-comment-k1'));
    final edit = find.descendant(
      of: mineRow,
      matching: find.byTooltip('Edit comment'),
    );

    await tester.tap(edit);
    await tester.pump();
    await tester.enterText(
      find.descendant(of: mineRow, matching: _field),
      'first',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.tap(find.byTooltip('Cancel edit'));
    await tester.pump();
    await tester.tap(edit);
    await tester.pump();
    await tester.enterText(
      find.descendant(of: mineRow, matching: _field),
      'second',
    );

    server.hold!.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await pumpFrames(tester, frames: 10);

    expect(tester.takeException(), isNull);
    expect(find.text('second'), findsOneWidget);
  });
}
