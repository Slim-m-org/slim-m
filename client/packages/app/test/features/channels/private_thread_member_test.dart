// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Somebody in a private thread who manages no channels: leaves it, sees who
/// is in it, and brings in others where the server says that they may.
library;

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/channels/widgets/channel_rail_sections.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/routing/routes.dart';

import 'channel_management_harness.dart';

class _Server {
  final changes = <String>[];
  final people = <String>['user-1', 'user-2'];
  bool mayInvite = false;
  bool refuses = false;

  http.Response answer(http.Request request) {
    final path = request.url.path;
    if (request.method != 'GET') {
      changes.add('${request.method} $path');
      if (refuses) return _json({'error': 'not allowed'}, 403);
      final id = path.split('/').last;
      request.method == 'PUT' ? people.add(id) : people.remove(id);
      return http.Response('', 204);
    }
    if (path.endsWith('/thread-lock')) {
      return _json({
        'locked': false,
        'invitable': false,
        'may_invite': mayInvite,
      });
    }
    if (path.endsWith('/thread-members')) {
      return _json([
        for (final id in people) {'user_id': id, 'joined_at': 0},
      ]);
    }
    if (path == '/members') {
      return _json([
        for (final (id, name) in [
          ('user-1', 'Ada'),
          ('user-2', 'Ben'),
          ('user-3', 'Cleo'),
        ])
          {
            'id': id,
            'username': name.toLowerCase(),
            'display_name': name,
            'created_at': 0,
          },
      ]);
    }
    return _json(<Object>[]);
  }

  http.Response _json(Object body, [int status = 200]) => http.Response(
    jsonEncode(body),
    status,
    headers: const {'content-type': 'application/json'},
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  await _settle(tester);
}

/// The rail with the thread's menu open, and the thread open behind it.
Future<_Server> _open(WidgetTester tester, {bool canManage = false}) async {
  final server = _Server();
  await tester.pumpWidget(
    harness(
      ChannelCategorySections(
        channels: [
          channel('c1', 'help'),
          channel('t1', 'ticket-7', privateUnder: 'c1'),
        ],
        categories: const [],
        selectedId: 't1',
        canManage: canManage,
        onReorder: (_) {},
      ),
      permissions: canManage ? Perm.manageChannels : 0,
      initialLocation: Routes.channel('t1'),
      handler: server.answer,
      overrides: [liveEventsProvider.overrideWithValue(const Stream.empty())],
    ),
  );
  await _settle(tester);
  await tester.tap(find.text('ticket-7'), buttons: kSecondaryButton);
  await _settle(tester);
  return server;
}

void main() {
  testWidgets('leaving asks first, then opens the channel it belongs to', (
    tester,
  ) async {
    final server = await _open(tester);
    expect(find.text('Delete thread...'), findsNothing);
    await _tap(tester, 'Leave thread...');
    await _tap(tester, 'Stay');
    expect(server.changes, isEmpty);
    expect(find.text('channel:t1'), findsOneWidget);

    await tester.tap(find.text('ticket-7'), buttons: kSecondaryButton);
    await _settle(tester);
    await _tap(tester, 'Leave thread...');
    await _tap(tester, 'Leave thread');
    expect(server.changes, ['DELETE /channels/t1/thread-members/user-1']);
    expect(find.text('channel:c1'), findsOneWidget);
  });

  testWidgets('its settings hold the people and the way out', (tester) async {
    final server = await _open(tester);
    await _tap(tester, 'Thread settings');
    expect(find.text('Ada'), findsOneWidget);
    expect(find.text('Ben'), findsOneWidget);
    for (final absent in ['Locked', 'Danger zone', 'Add someone...']) {
      expect(find.text(absent), findsNothing, reason: absent);
    }
    expect(find.bySemanticsLabel(RegExp('^Remove ')), findsNothing);

    server.refuses = true;
    await _tap(tester, 'Leave thread...');
    await _tap(tester, 'Leave thread');
    expect(find.textContaining('leave the thread'), findsOneWidget);
    expect(find.text('Ada'), findsOneWidget, reason: 'the page stays');

    server.refuses = false;
    await _tap(tester, 'Leave thread...');
    await _tap(tester, 'Leave thread');
    expect(server.people, ['user-2']);
    expect(find.text('Thread settings'), findsNothing);
    expect(find.text('channel:c1'), findsOneWidget);
  });

  testWidgets('who may bring in others does so there', (tester) async {
    final server = await _open(tester);
    server.mayInvite = true;
    await _tap(tester, 'Thread settings');
    await _tap(tester, 'Add someone...');
    await _tap(tester, 'Cleo');
    expect(server.changes, ['PUT /channels/t1/thread-members/user-3']);
    expect(find.text('Cleo'), findsOneWidget);
  });

  testWidgets('a manager deletes it, and may not be in it at all', (
    tester,
  ) async {
    await _open(tester, canManage: true);
    expect(find.text('Delete thread...'), findsOneWidget);
    expect(find.text('Leave thread...'), findsNothing);
  });
}
