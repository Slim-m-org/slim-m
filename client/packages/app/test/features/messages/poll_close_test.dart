// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "Close poll" in the message's menu: who is offered it, and that it asks once before the request.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/message_action_handlers.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channel_history_harness.dart' show channelMessage;
import '../../support/fake_api.dart';
import 'message_row_harness.dart';

api.Message _withPoll({required bool closed}) {
  final base = channelMessage(1);
  return api.Message(
    id: 'm1',
    channelId: 'c1',
    authorId: 'author-1',
    authorDisplayName: base.authorDisplayName,
    seq: base.seq,
    content: '',
    createdAt: base.createdAt,
    editedAt: null,
    poll: api.Poll(
      question: 'Lunch?',
      options: const [api.PollOption(position: 0, label: 'Soup', votes: 0)],
      totalVotes: 0,
      votedOption: null,
      closeAt: null,
      closed: closed,
    ),
  );
}

const _tokens = api.TokenPair(
  userId: 'author-1',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 9999999999999,
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

Future<List<String>> _openMenu(
  WidgetTester tester, {
  required String me,
  int permissions = 0,
  bool closed = false,
}) async {
  final asked = <String>[];
  final container = ProviderContainer(
    overrides: [
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      mockApiOverride((request) async {
        if (request.url.path.endsWith('/polls/end')) {
          asked.add('${request.method} ${request.url.path}');
        }
        return http.Response('', 204);
      }),
    ],
  );
  addTearDown(container.dispose);
  container.read(messageExtrasProvider.notifier).applyMessages([
    _withPoll(closed: closed),
  ]);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Consumer(
            builder: (context, ref, _) => MessageContextMenuRegion(
              content: '',
              onPickReaction: (_) {},
              actions: messageActionsFor(
                ref,
                context,
                message(),
                channelId: 'c1',
                channelIsThread: false,
                hasExistingThread: false,
                myId: me,
                myPermissions: permissions,
                pinnedIds: const {},
                onReply: (_) {},
                onEdit: (_) {},
              ),
              child: const SizedBox(width: 300, height: 80),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.longPressAt(const Offset(20, 20));
  await _settle(tester);
  return asked;
}

void main() {
  testWidgets('the author closes their poll after one confirmation', (
    tester,
  ) async {
    final asked = await _openMenu(tester, me: 'author-1');

    await tester.tap(find.text('Close poll'));
    await _settle(tester);
    expect(find.text('Close poll?'), findsOneWidget);
    expect(asked, isEmpty);

    await tester.tap(find.text('Close poll'));
    await _settle(tester);
    expect(asked, ['POST /messages/m1/polls/end']);
  });

  testWidgets('cancelling asks the server nothing', (tester) async {
    final asked = await _openMenu(tester, me: 'author-1');

    await tester.tap(find.text('Close poll'));
    await _settle(tester);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);

    expect(asked, isEmpty);
  });

  testWidgets('a moderator is offered it on somebody else\'s poll', (
    tester,
  ) async {
    await _openMenu(tester, me: 'mod', permissions: Perm.manageMessages);
    expect(find.text('Close poll'), findsOneWidget);
  });

  testWidgets('another member is not', (tester) async {
    await _openMenu(tester, me: 'someone');
    expect(find.text('Close poll'), findsNothing);
  });

  testWidgets('a closed poll offers nothing to close', (tester) async {
    await _openMenu(tester, me: 'author-1', closed: true);
    expect(find.text('Close poll'), findsNothing);
  });
}
