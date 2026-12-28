// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A bot that speaks for several agents: in a thread each has its own name
/// beside the Bot badge, and the profile behind it is the bot's.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/threads.dart'
    show dockedThreadsProvider;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_identity.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../ui_snapshot_support.dart';

const _claude = api.UserProfile(
  id: 'user-claude',
  username: 'claude',
  displayName: 'Claude',
  createdAt: 0,
  isBot: true,
);

api.Message _post(int seq, String content, {String? agent}) => api.Message(
  id: 'agent-$seq',
  channelId: 'c-thread',
  authorId: _claude.id,
  authorDisplayName: _claude.displayName,
  seq: seq,
  content: content,
  createdAt: 1753600000000 + 103 * 60000 + seq * 20000,
  editedAt: null,
  webhookUsername: agent,
);

final _posts = [
  _post(3, 'On it, two agents are looking.'),
  _post(4, 'The stroke is dropped in the replay.', agent: 'reviewer'),
  _post(5, 'A test that shows it is ready.', agent: 'reviewer'),
  _post(6, 'Fixed, the replay keeps the last stroke.', agent: 'code writer'),
];

/// What the live events of [_posts] would have done.
Future<void> _receive(WidgetTester tester) async {
  final container = ProviderScope.containerOf(
    tester.element(find.byKey(snapshotBoundary)),
  );
  final profiles = container.read(batchProfilesControllerProvider.notifier);
  profiles.state = {...profiles.state, _claude.id: _claude};
  final store = await container.read(storeProvider.future);
  await store.applyMessages(_posts);
  container.read(messageExtrasProvider.notifier).applyMessages(_posts);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

/// The row header that shows [name].
Finder _header(String name) => find.ancestor(
  of: find.text(name),
  matching: find.byKey(MessageRowHeader.headerKey),
);

void main() {
  setUpAll(() async {
    if (writingSnapshots) await loadRealFonts();
  });

  for (final (viewport, route) in [
    ('phone-portrait', '/thread/c-thread'),
    ('desktop', '/channels/c-general'),
  ]) {
    testWidgets(
      'two agents in a thread on $viewport, and the bot behind them',
      (tester) async {
        await renderSurface(
          tester,
          route,
          viewport,
          'dark',
          'agent-names-$viewport-dark',
          overrides: [
            dockedThreadsProvider.overrideWith(
              (ref) => {'c-general': 'c-thread'},
            ),
          ],
          afterSettle: (tester) async {
            await _receive(tester);
            for (final name in ['Claude', 'reviewer', 'code writer']) {
              expect(_header(name), findsOneWidget, reason: name);
              expect(
                find.descendant(of: _header(name), matching: find.text('BOT')),
                findsOneWidget,
                reason: 'the badge of $name',
              );
            }
          },
        );
      },
    );
  }

  testWidgets('a tap on an agent opens the bot under its own name', (
    tester,
  ) async {
    await renderSurface(
      tester,
      '/channels/c-general',
      'desktop',
      'dark',
      'agent-names-profile-dark',
      overrides: [
        dockedThreadsProvider.overrideWith((ref) => {'c-general': 'c-thread'}),
      ],
      afterSettle: (tester) async {
        await _receive(tester);
        final shown = find.text('Claude').evaluate().length;
        await tester.tap(find.text('reviewer'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(find.text('Claude').evaluate().length, shown + 1);
      },
    );
  });
}
