// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the owner can do once a copy is over: read what differs, give the
/// roles held back, hide names, and take the copy out again.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/move_server/providers/move_server.dart';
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
    final kept = find.text('Not taken over');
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
    expect(find.text(botAfterwards), findsOneWidget);
  });

  testWidgets('copying again names the bot instead of asking for a new one', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) => world.import = _done());
    expect(find.text('Open Mover at Discord'), findsOneWidget);
    expect(find.text('Create a bot'), findsNothing);
  });

  testWidgets('one of two copies removed is confirmed until the next copy', (
    tester,
  ) async {
    Future<MoveWorld> pump(int finishedAt) => pumpMoveServer(
      tester,
      (world) => world
        ..import = {..._done(), 'created_at': 5}
        ..copied = copiedJson()
        ..removal = removalJson(finishedAt: finishedAt),
    );
    await pump(9);
    expect(find.text('Removed Harbour'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await pump(3);
    expect(find.text('Removed Harbour'), findsNothing);
  });

  testWidgets('the owner reads how people get their messages, and finds one', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) {
      world
        ..import = _done()
        ..copied = copiedJson()
        ..links = true
        ..capabilities = [api.discordClaimCodes]
        ..people = [
          for (final name in ['Priya', 'Omar'])
            {
              'id': name,
              'username': name.toLowerCase(),
              'display_name': name,
              'created_at': 1,
              'is_imported': true,
            },
        ];
    });
    expect(find.text('They link Discord'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Find a person for a claim code'));
    await settle(tester);
    expect(find.text('Omar'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('member-picker-input')), 'Pri');
    await settle(tester);
    expect(find.text('Omar'), findsNothing);
    await tester.tap(find.byKey(const Key('member-picker-row-Priya')));
    await settle(tester);
    expect(find.text('Claim code for Priya'), findsOneWidget);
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
    expect(find.text(botAfterwards), findsOneWidget);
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
        ..copied = copiedJson()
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
      (world) => world
        ..import = _done()
        ..copied = copiedJson(),
    );
    await tester.tap(find.text('Remove...'));
    await settle(tester);
    expect(find.text('This stays'), findsOneWidget);
    await tester.tap(find.text('Remove the copy').last);
    await settle(tester);
    expect(world.writes, isEmpty);
    await tester.enterText(
      find.byKey(const Key('move-server-removal-name')),
      'Harbou',
    );
    await tester.pump();
    await tester.tap(find.text('Remove the copy').last);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(world.writes, isEmpty, reason: 'that is not its name');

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
      ..copied = null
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
    expect(reportGroupOf('no_room'), ReportGroup.missing);
    expect(reportGroupOf('lost'), ReportGroup.missing);
    expect(reportGroupOf('channel_gone'), ReportGroup.gone);
    expect(reportGroupOf('nearly_all_gone'), ReportGroup.gone);
    expect(reportGroupOf('thread_hidden'), ReportGroup.unseen);
    expect(ReportGroup.repaired.hint, 'Nothing to do.');
    expect(reportGroupOf('tomorrow'), ReportGroup.other);
  });

  test('the report leaves out what nobody misses', () {
    api.DiscordImportDifference entry(String kind, String detail) =>
        api.DiscordImportDifference(
          kind: kind,
          subject: 'general',
          detail: detail,
          count: 3,
        );
    expect(
      groupedReport([
        entry('message_part', 'kept beside the message, shown nowhere'),
        entry('channel_left_out', 'not chosen'),
        entry('repaired', 'after a second reading: 0 added, 2 removed'),
      ]),
      isEmpty,
    );
    final shown = groupedReport([
      entry('channel_left_out', 'slim-m has no such channel'),
      entry('repaired', '3 added that the first reading missed'),
      entry('emptied', 'removed'),
      for (final kind in [
        'file_descriptions',
        'bot_buttons',
        'poll_emoji',
        'reaction_emoji',
        'moving_stickers',
        'card_parts',
        'command_use',
        'activity_invites',
        'unknown_parts',
      ])
        entry(kind, 'only for logs'),
    ]);
    expect(
      {for (final MapEntry(:key, :value) in shown.entries) key: value.length},
      {
        ReportGroup.missing: 1,
        ReportGroup.messages: 9,
        ReportGroup.emptied: 1,
        ReportGroup.repaired: 1,
      },
    );
    for (final part in shown[ReportGroup.messages]!) {
      expect(reportLine(part).title, isNot(contains('general')));
      expect(reportLine(part).detail, isNot('Only for logs.'));
    }
  });

  test('what everyone may not do here is said the right way round', () {
    const held = api.DiscordImportDifference(
      kind: 'everyone_held_back',
      count: 1,
      subject: '@everyone',
      detail: 'kick members, manage messages',
    );
    expect(
      reportLine(held).title,
      'Allowed on Discord, not here: kick members, manage messages.',
    );
    expect(reportLine(held).detail, isNull);
  });

  testWidgets('what is here can be removed whatever the newest copy was', (
    tester,
  ) async {
    final world = await pumpMoveServer(tester, (world) {
      world
        ..import = importJson('cancelled', {'guild_name': 'Other'})
        ..copied = copiedJson();
    });
    expect(find.text('Show their names'), findsOneWidget);
    await tester.tap(find.text('Remove...'));
    await settle(tester);
    expect(find.text('Type Harbour to confirm'), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('move-server-removal-name')),
      'harbour',
    );
    await tester.pump();
    await tester.tap(find.text('Remove the copy').last);
    await settle(tester);
    expectWrite(world, 'POST /discord-import/removal', {
      'guild_name': 'Harbour',
    });
  });

  for (final state in ['waiting', 'ready', 'running', 'paused']) {
    testWidgets('no copy is removed while another is $state', (tester) async {
      await pumpMoveServer(
        tester,
        (world) => world
          ..import = importJson(state)
          ..copied = copiedJson(),
      );
      expect(find.text('Show their names'), findsOneWidget);
      expect(find.text('Remove...'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('with nobody left to hide, the names are not asked about', (
    tester,
  ) async {
    await pumpMoveServer(
      tester,
      (world) => world
        ..import = _done()
        ..copied = copiedJson(people: false),
    );
    expect(find.text('Show their names'), findsNothing);
    expect(find.text('Remove...'), findsOneWidget);
  });

  testWidgets('what is gone on Discord is kept, or deleted after a question', (
    tester,
  ) async {
    Map<String, dynamic> gone(String id, String name, {bool going = false}) => {
      'channel_id': id,
      'question': id == 'c1' ? 11 : 12,
      'name': name,
      'is_deleted': id == 'c1',
      'messages': 1204,
      'is_deleting': going,
    };
    final world = await pumpMoveServer(
      tester,
      (world) => world
        ..import = _done()
        ..gone = [gone('c1', 'old'), gone('c2', 'quiet')],
    );
    expect(find.text('Deleted on Discord, 1,204 messages here.'), findsOne);
    expect(find.text('Empty on Discord, 1,204 messages here.'), findsOne);

    world.onWrite = (_) => world.gone = [gone('c1', 'old')];
    await tester.tap(find.bySemanticsLabel('Keep the copy of quiet'));
    await settle(tester);
    expectWrite(world, 'POST /discord-import/gone/c2', {
      'question': 12,
      'delete': false,
    });
    expect(find.text('quiet'), findsNothing);

    final delete = find.bySemanticsLabel('Delete the copy of old');
    await tester.tap(delete);
    await settle(tester);
    expect(find.textContaining('What members wrote here stays'), findsOne);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(world.writes, hasLength(1), reason: 'only asked');

    world.onWrite = (_) => world.gone = [gone('c1', 'old', going: true)];
    await tester.tap(delete);
    await settle(tester);
    await tester.tap(find.text('Delete the copy'));
    await settle(tester);
    expectWrite(world, 'POST /discord-import/gone/c1', {
      'question': 11,
      'delete': true,
    }, of: 2);
    expect(find.text('Being deleted here.'), findsOneWidget);
    expect(delete, findsNothing);

    world.gone = [];
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('old'), findsNothing, reason: 'it was asked again');
  });

  testWidgets('an answer is only for the question that was on screen', (
    tester,
  ) async {
    Map<String, dynamic> asked(int question, int messages) => {
      'channel_id': 'c1',
      'question': question,
      'name': 'old',
      'is_deleted': false,
      'messages': messages,
      'is_deleting': false,
    };
    final world = await pumpMoveServer(
      tester,
      (world) => world
        ..import = _done()
        ..gone = [asked(1, 10)],
    );
    await tester.tap(find.bySemanticsLabel('Delete the copy of old'));
    await settle(tester);
    world.gone = [asked(2, 500)];
    ProviderScope.containerOf(
      tester.element(find.text('Gone on Discord')),
    ).invalidate(discordImportProvider);
    await settle(tester);
    world.refusal = (409, 'this question is not open any more');
    await tester.tap(find.text('Delete the copy'));
    await settle(tester);

    expectWrite(world, 'POST /discord-import/gone/c1', {
      'question': 1,
      'delete': true,
    });
    expect(find.text('Empty on Discord, 500 messages here.'), findsOne);
    expect(world.writes, hasLength(1), reason: 'nothing is sent by itself');
  });

  test('any name can be confirmed with an ordinary keyboard', () {
    for (final (name, shown, typed) in [
      ('\u2694\uFE0F Harbour', 'Harbour', 'harbour'),
      ('I \u2764\uFE0F Tea', 'I Tea', 'i tea'),
      ('Top 1\uFE0F\u20E3', 'Top 1', 'Top 1'),
      ('Bob\u2019s Den', "Bob's Den", 'Bob\u2019s Den'),
      ('Bob\u2019s Den', "Bob's Den", "bob's den"),
      ('\u3010Nova\u3011', 'Nova', 'Nova'),
      ('Caf\u00E9 #2', 'Caf\u00E9 #2', 'caf\u00E9 2'),
      ('Cafe\u0301', removalWord, 'remove'),
      ('\u65E5\u672C', '\u65E5\u672C', '\u65E5\u672C'),
      ('\u{1D4D7}\u{1D4EA}\u{1D4FB}', removalWord, 'Remove'),
      ('\u029C\u1D00\u0280', removalWord, 'remove'),
      (' \u2728 ', removalWord, 'remove'),
      ('...', removalWord, 'remove'),
    ]) {
      expect(removalPhrase(name), shown);
      expect(confirmsRemoval(typed, removalPhrase(name)), isTrue, reason: name);
      expect(confirmsRemoval('', removalPhrase(name)), isFalse);
      expect(confirmsRemoval('${typed}x', removalPhrase(name)), isFalse);
    }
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
    expect(line('emoji_renamed', 'smile', 'smile_2'), (
      title: 'Emoji :smile:',
      detail: 'Called :smile_2: here.',
    ));
    expect(
      line('emoji_renamed', 'smile', 'is :smile_2: here').detail,
      'Called :smile_2: here.',
    );
    expect(line('kept_only', 'scheduled-events', '3 kept beside the Space'), (
      title: 'Events',
      detail: '3 on Discord.',
    ));
    expect(
      line('role_rights', 'Helpers', 'create private threads').detail,
      endsWith('Whoever manages channels and roles starts private threads.'),
    );
    expect(line('bans', 'bans', '2 banned people cannot claim'), (
      title: '2 banned people cannot claim.',
      detail: null,
    ));
    expect(
      line('not_read', 'auto-moderation/rules', 'refused').title,
      'AutoMod rules',
    );
    expect(line('not_read', 'members', 'pins'), (
      title: 'members',
      detail: 'Its messages are here, its pins are not.',
    ));
    expect(
      line('time_moved', 'messages', 'were said before').title,
      'Messages with a later time',
    );
    expect(line('role_rights', 'Helpers', 'read message history'), (
      title: 'Role Helpers',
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
      '"Embed links" and "Send polls" come with "Send messages". '
      '"Mute members" and "Time out members" come with "Remove members". '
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
