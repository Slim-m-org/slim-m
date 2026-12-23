// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the owner can do once a copy is over: read what differs, give the
/// roles held back, hide names, and take the copy out again.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/move_server/providers/move_server_report.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_words.dart';

import 'move_server_harness.dart';

Map<String, dynamic> _done() => importJson('done', {
  'report': {
    'channels': 3,
    'messages': 4000,
    'people': 12,
    'seconds': 200,
    'differences': [
      _difference('kept_only', 'general', 'Activity invites', 4),
      _difference('no_access', 'staff-only', 'The bot may not read it.', 1),
      _difference('brand_new', 'welcome', 'Nobody knows this yet.', 1),
    ],
  },
});

Map<String, dynamic> _difference(
  String kind,
  String subject,
  String detail,
  int count,
) => {'kind': kind, 'subject': subject, 'detail': detail, 'count': count};

void main() {
  testWidgets('the report is grouped, what needs somebody first', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) => world.import = _done());
    expect(
      find.text(
        '4,000 messages, 3 channels and threads, 12 people, took about 3 minutes',
      ),
      findsOneWidget,
    );
    final unreadable = find.text('Your bot could not read');
    final kept = find.text('Kept, but not shown');
    final other = find.text('More differences');
    expect(
      tester.getTopLeft(unreadable).dy,
      lessThan(tester.getTopLeft(kept).dy),
    );
    await tester.tap(other);
    await settle(tester);
    expect(find.text('Nobody knows this yet.'), findsOneWidget);
    await tester.tap(unreadable);
    await settle(tester);
    expect(find.text('staff-only'), findsOneWidget);
    expect(find.text('Copy again'), findsOneWidget);
  });

  testWidgets('a failed copy says why and offers another', (tester) async {
    await pumpMoveServer(
      tester,
      (world) => world.import = importJson('failed', {
        'problem': 'The owner ended it.',
      }),
    );
    expect(find.text('The owner ended it.'), findsOneWidget);
    expect(find.text('Copy again'), findsOneWidget);
  });

  testWidgets('a role held back is given after a question', (tester) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..import = _done()
        ..heldBack = [
          {
            'user_id': 'u1',
            'role_ids': ['r1', 'gone'],
          },
        ];
    });
    expect(find.text('Helpers'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Give Helpers to Ana'));
    await settle(tester);
    expect(world.writes, isEmpty);
    world.onWrite = (_) => world.heldBack = [];
    await tester.tap(find.text('Give role').last);
    await settle(tester);
    expect(world.writes.single.$1, contains('r1'));
    expect(find.text('Roles held back'), findsNothing);
  });

  testWidgets('a refused change of names puts the switch back', (tester) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..import = _done()
        ..refusal = (500, 'no');
    });
    final names = find.bySemanticsLabel(
      'Show names of people who have not joined',
    );
    await tester.tap(names);
    await settle(tester);
    expectWrite(world, 'PUT /discord-import/names', {'shown': false});
    expect(find.text('Could not change the names.'), findsOneWidget);
    expect(tester.getSemantics(names), isSemantics(isToggled: true));
  });

  testWidgets('a copy goes only after its name is typed', (tester) async {
    final world = await pumpMoveServer(
      tester,
      (world) => world.import = _done(),
    );
    await tester.tap(find.text('Remove...'));
    await settle(tester);
    expect(find.text('This stays'), findsOneWidget);
    await tester.tap(find.text('Remove the copy').last);
    await settle(tester);
    expect(world.writes, isEmpty);

    world.onWrite = (_) => world.removal = removalJson();
    await tester.enterText(
      find.byKey(const Key('move-server-removal-name')),
      ' harbour',
    );
    await tester.pump();
    await tester.tap(find.text('Remove the copy').last);
    await settle(tester);
    expectWrite(world, 'POST /discord-import/removal', {
      'guild_name': 'Harbour',
    });
    expect(find.text('Removing Harbour'), findsOneWidget);
    expect(find.text('Copy again'), findsNothing);

    world
      ..import = null
      ..removal = removalJson(finishedAt: 2);
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('Removed Harbour'), findsOneWidget);
    expect(find.text('#general, @Helpers and others'), findsOneWidget);
    expect(find.text('Check the bot'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('every kind the server names has a group of its own', () {
    for (final kind in ['no_access', 'count', 'bans', 'rule_rights']) {
      expect(reportGroupOf(kind), isNot(ReportGroup.other));
    }
    expect(reportGroupOf('tomorrow'), ReportGroup.other);
  });

  test('the name to type leaves out what no keyboard has', () {
    expect(typeableName('Made-up Server \u{2728}'), 'Made-up Server');
    expect(typeableName("\u{1F3B2} Tom's  Café #2"), "Tom's Café #2");
    expect(typeableName('\u{65E5}\u{672C}'), '\u{65E5}\u{672C}');
    expect(typeableName(' \u{2728} '), '\u{2728}');
  });

  test('a difference reads as words, not as the server names things', () {
    ({String title, String? detail}) line(
      String kind,
      String subject,
      String detail,
    ) => reportLine(
      api.DiscordImportDifference.fromJson({
        'kind': kind,
        'subject': subject,
        'detail': detail,
        'count': 1,
      }),
    );
    expect(line('message_part', 'sticker_items', 'kept beside it'), (
      title: 'Sticker items',
      detail: null,
    ));
    expect(line('bans', 'bans', '2 banned people cannot claim'), (
      title: '2 banned people cannot claim.',
      detail: null,
    ));
    expect(line('role_rights', 'Helpers', 'read message history'), (
      title: 'Helpers',
      detail:
          'slim-m has no separate right for this. '
          'Everyone who sees a channel reads its history.',
    ));
    const many =
        'priority speaker, embed links, mute members, send polls, '
        'time out members, something new';
    expect(
      line('role_rights', 'Helpers', many).detail,
      'slim-m has no separate right for these. '
      'Embed links and send polls come with "Send messages". '
      'Mute members and time out members come with "Remove members". '
      'Nothing here answers to: priority speaker, something new.',
    );
    expect(line('channel_left_out', 'hub', 'slim-m has no such channel'), (
      title: 'hub',
      detail: 'slim-m has no such channel.',
    ));
    expect(line('tomorrow', '', 'something new'), (
      title: 'Something new.',
      detail: null,
    ));
  });

  test('the forecast follows the largest channel, and a bar ends at full', () {
    api.DiscordImportChannel channel(int? messages) => api.DiscordImportChannel(
      id: '$messages',
      name: 'c',
      kind: 'text',
      messages: messages,
    );
    expect(estimatedSeconds([channel(250), channel(9000)]), 90);
    expect(estimatedSeconds([channel(null)]), isNull);
    expect(roughTime(59), 'less than a minute');
    expect(roughTime(60), 'about 1 minute');
    expect(roughTime(7200), 'about 2 hours');
    expect(
      copiedShare(
        api.DiscordImportProgress.fromJson(const {
          'channels': 1,
          'channels_done': 1,
          'messages': 12,
          'messages_expected': 10,
          'files_waiting': 0,
          'files_failed': 0,
        }),
      ),
      1,
    );
  });
}
