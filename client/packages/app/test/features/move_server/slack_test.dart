// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The way over from Slack: the question at the start, the file on its way,
/// what the export holds, and words that name the right place.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/move_server/providers/move_server_report.dart';
import 'package:slimm_app/src/features/move_server/providers/move_server_words.dart';
import 'package:slimm_app/src/features/move_server/providers/slack_upload.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'move_server_harness.dart';

Future<SlackFile?> _pick({int size = 100}) async => (
  name: 'Harbour Slack export.zip',
  size: size,
  source: api.UploadSource(
    open: () => Stream.value(Uint8List(size)),
    openAt: (from) => Stream.value(Uint8List(size - from)),
  ),
);

void _offers(MoveWorld world) => world
  ..capabilities = const ['slack_import']
  ..channels = slackChannelsJson;

Future<void> _tap(WidgetTester tester, Finder what) async {
  await tester.tap(what);
  await settle(tester);
}

final _fromSlack = find.bySemanticsLabel('Import from Slack');

void main() {
  testWidgets('a server that cannot take an export does not ask', (
    tester,
  ) async {
    await pumpMoveServer(tester, (world) => world.capabilities = const []);
    expect(find.text('Where are you moving from?'), findsNothing);
    expect(find.text('Your Discord bot'), findsOneWidget);
  });

  testWidgets('a server from before Slack says that it needs an update', (
    tester,
  ) async {
    for (final (version, says) in [('0.133.2', 1), ('0.134.0', 0)]) {
      await tester.pumpWidget(const SizedBox());
      await pumpMoveServer(tester, (world) {
        world
          ..capabilities = const []
          ..version = version;
      });
      expect(
        find.text('Update your server to move from Slack.'),
        findsNWidgets(says),
        reason: version,
      );
      expect(find.text('Your Discord bot'), findsOneWidget);
    }
  });

  test('lost files are counted in one line, then named', () {
    final total = reportLine(
      const api.DiscordImportDifference(
        kind: 'files_failed',
        subject: 'files',
        detail: 'could not be copied',
        count: 219,
      ),
    );
    expect(total.title, '219 files could not be copied');
    expect(total.detail, isNull);
  });

  testWidgets('the first question can be answered again', (tester) async {
    await pumpMoveServer(tester, _offers);
    expect(find.text('Your Discord bot'), findsNothing);
    await _tap(tester, _fromSlack);
    expect(find.text('Your Slack export'), findsOneWidget);
    expect(find.text('What cannot be copied'), findsOneWidget);
    await _tap(tester, find.text('Choose another place'));
    await _tap(tester, find.bySemanticsLabel('Import from Discord'));
    expect(find.text('Your Discord bot'), findsOneWidget);
  });

  testWidgets('a chosen file is announced and sent to its end', (tester) async {
    var received = 0;
    final world = await pumpMoveServer(tester, pickSlack: _pick, (world) {
      _offers(world);
      world.onWrite = (_) =>
          world.import = slackJson('waiting', export: exportJson());
      world.onPart = (part) {
        expect(part.url.queryParameters['offset'], '$received');
        received += part.bodyBytes.length;
        world.import = slackJson(
          'waiting',
          export: exportJson(
            received: received,
            read: received == 100 ? 0.25 : null,
          ),
        );
        return jsonHttpResponse(world.import);
      };
    });
    await _tap(tester, _fromSlack);
    await _tap(tester, find.text('Choose the export'));
    expectWrite(world, 'POST /slack-import', {
      'file_name': 'Harbour Slack export.zip',
      'size': 100,
    });
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(received, 100);
    expect(find.text('Reading the export'), findsOneWidget);
    expect(find.text('25%'), findsOneWidget);
  });

  testWidgets('choosing no file changes nothing', (tester) async {
    final world = await pumpMoveServer(
      tester,
      _offers,
      pickSlack: () async => null,
    );
    await _tap(tester, _fromSlack);
    await _tap(tester, find.text('Choose the export'));
    expect(world.writes, isEmpty);
    expect(find.text('Choose the export'), findsOneWidget);
  });

  testWidgets('a lost connection is said and the file goes on', (tester) async {
    var isLost = true;
    await pumpMoveServer(tester, pickSlack: _pick, (world) {
      _offers(world);
      world.import = slackJson('waiting', export: exportJson(received: 40));
      world.onPart = (part) {
        if (isLost) throw http.ClientException('connection lost');
        world.import = slackJson(
          'waiting',
          export: exportJson(received: 100, read: 0),
        );
        return jsonHttpResponse(world.import);
      };
    });
    expect(find.text('The export is not all here'), findsOneWidget);
    await _tap(tester, find.text('Choose the file again'));
    expect(find.textContaining('No connection right now'), findsOneWidget);
    isLost = false;
    // Closing the file ends in the real zone, which the fake clock never runs.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
    expect(find.text('Reading the export'), findsOneWidget);
  });

  testWidgets('after a restart another file is not taken for the same', (
    tester,
  ) async {
    await pumpMoveServer(tester, pickSlack: () => _pick(size: 7), (world) {
      _offers(world);
      world.import = slackJson('waiting', export: exportJson(received: 40));
    });
    await _tap(tester, find.text('Choose the file again'));
    expect(find.textContaining('That is another file'), findsOneWidget);
  });

  testWidgets('the owner reads who can see private channels', (tester) async {
    await pumpMoveServer(tester, (world) {
      _offers(world);
      world.import = slackJson(
        'ready',
        export: exportJson(
          received: 100,
          read: 1,
          preview: {...previewJson, 'private_channels': 2},
        ),
      );
    });
    expect(
      find.textContaining('2 private, for members and admins'),
      findsOneWidget,
    );
  });

  testWidgets('the owner sees what the export holds and lacks', (tester) async {
    final world = await pumpMoveServer(tester, (world) {
      _offers(world);
      world.import = slackJson(
        'ready',
        export: exportJson(
          received: 100,
          read: 1,
          preview: {...previewJson, 'direct': 2},
        ),
      );
    });
    expect(find.text('48,210 messages'), findsOneWidget);
    expect(find.textContaining('26 more files'), findsOneWidget);
    expect(find.textContaining('will not be copied'), findsOneWidget);
    expect(find.textContaining('No private channels'), findsOneWidget);
    expect(find.textContaining('older than a year'), findsNothing);
    expect(find.textContaining('Discord'), findsNothing);
    expect(find.text('Private threads'), findsNothing);
    await _tap(tester, find.textContaining('Start copying'));
    expect(world.writes.single.$1, 'POST /discord-import/start');
  });

  testWidgets('a young export says what the free plan leaves out', (
    tester,
  ) async {
    final lastMonth = DateTime.now().subtract(const Duration(days: 30));
    await pumpMoveServer(tester, (world) {
      _offers(world);
      world.import = slackJson(
        'ready',
        export: exportJson(
          received: 100,
          read: 1,
          preview: {
            ...previewJson,
            'oldest_ms': lastMonth.millisecondsSinceEpoch,
          },
        ),
      );
    });
    expect(find.textContaining('older than a year'), findsOneWidget);
  });

  for (final state in const ['running', 'paused', 'done', 'failed']) {
    testWidgets('a copy from Slack that is $state names Slack only', (
      tester,
    ) async {
      final report = {
        'channels': 3,
        'messages': 500,
        'people': 9,
        'seconds': 60,
        'differences': [
          for (final kind in const ['slack_direct', 'slack_files_gone'])
            {'kind': kind, 'subject': 's', 'detail': 'd', 'count': 2},
        ],
      };
      await pumpMoveServer(tester, (world) {
        _offers(world);
        world.links = true;
        world.import = slackJson(
          state,
          export: exportJson(received: 100, read: 1),
          more: {if (state == 'done') 'report': report},
        );
        world.copied = {...copiedJson(), 'origin': 'slack'};
      });
      for (final text in find.textContaining('Discord').evaluate()) {
        fail('${text.widget}');
      }
    });
  }

  test('nothing an export leaves out is grouped as a surprise', () {
    api.DiscordImportDifference of(String kind) =>
        api.DiscordImportDifference.fromJson({
          'kind': kind,
          'subject': 'messages',
          'detail': 'd',
          'count': 3,
        });
    expect(reportGroupOf('slack_direct'), ReportGroup.never);
    expect(reportGroupOf('slack_files_gone'), isNot(ReportGroup.never));
    expect(reportLine(of('slack_system')).title, contains('Slack'));
  });

  test('people are told from where they came', () {
    api.UserProfile named(String username) => api.UserProfile(
      id: 'u',
      username: username,
      displayName: 'Ada',
      createdAt: 1,
      isImported: true,
    );
    expect(originOf(named('ada@slack')), api.ImportOrigin.slack);
    expect(originOf(named('ada@discord')), api.ImportOrigin.discord);
    expect(usernameElsewhere(named('ada@slack')), 'ada');
  });
}
