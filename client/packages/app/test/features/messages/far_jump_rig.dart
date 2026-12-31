// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A real channel screen over a long history whose rows differ in height, for
/// asking where a jump leaves the row it went to.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/channels/screens/channel_screen.dart';
import 'package:slimm_app/src/features/messages/providers/message_jump.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channel_history_harness.dart';
import '../../support/declared_size_png.dart';

/// The newest message of the rig's channel; the oldest is 1.
const farNewest = 2000;

const _frame = Duration(milliseconds: 16);

/// What the transcript wraps around the row a jump went to, while it is lit.
final _jumpHighlight = find.byWidgetPredicate(
  (w) => switch (w.key) {
    ValueKey(value: final String key) => RegExp(r'^jump-\d+$').hasMatch(key),
    _ => false,
  },
);

/// What stands in the channel: how many lines message `seq` has, and whether it is a picture.
class FarChannel {
  const FarChannel({
    required this.linesOf,
    this.isPicture = _never,
    this.pictureDelay = Duration.zero,
    this.findDelay = Duration.zero,
  });

  final int Function(int seq) linesOf;
  final bool Function(int seq) isPicture;

  /// How long the server takes to answer a picture.
  final Duration pictureDelay;

  /// How long it takes to say which message an id is.
  final Duration findDelay;

  static bool _never(int _) => false;

  Map<String, Object?> _row(int seq) => {
    'id': 'm$seq',
    'channel_id': 'c1',
    'author_id': farAuthor(seq),
    'author_display_name': seq.isEven ? 'Ann' : 'Bo',
    'seq': seq,
    'content': isPicture(seq)
        ? ''
        : [
            'message $seq',
            for (var i = 1; i < linesOf(seq); i++) 'more',
          ].join('\n'),
    'created_at': seq * 60000,
    if (isPicture(seq))
      'attachments': [
        {
          'id': 'pic$seq',
          'filename': 'pic$seq.png',
          'content_type': 'image/png',
          'size': 5000,
        },
      ],
  };

  Future<http.Response?> answer(http.Request request) async {
    final path = request.url.path;
    if (path.startsWith('/attachments/')) {
      await Future<void>.delayed(pictureDelay);
      return http.Response.bytes(solidPng(300, 400), 200);
    }
    final single = RegExp(r'^/channels/c1/messages/m(\d+)$').firstMatch(path);
    if (single != null) {
      await Future<void>.delayed(findDelay);
      final seq = int.parse(single[1]!);
      return seq > farNewest ? http.Response('', 404) : _json(_row(seq));
    }
    if (request.method != 'GET' || path != '/channels/c1/messages') return null;
    final query = request.url.queryParameters;
    final limit = int.parse(query['limit'] ?? '50');
    final around = int.tryParse(query['around'] ?? '');
    final before = int.tryParse(query['before'] ?? '');
    final top = around == null
        ? (before ?? farNewest + 1) - 1
        : math.min(farNewest, around + limit ~/ 2);
    return _json([
      for (var seq = top; seq > math.max(0, top - limit); seq--) _row(seq),
    ]);
  }

  static http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
}

/// Opens the channel at its newest message, holding the newest 50 rows.
Future<HistoryHarness> openFarChannel(
  WidgetTester tester,
  FarChannel channel, {
  List<String> blockedUserIds = const [],
}) async {
  final harness = await mountChannel(
    tester,
    serverSeqs: [for (var seq = 1; seq <= farNewest; seq++) seq],
    seededSeqs: [for (var seq = farNewest - 49; seq <= farNewest; seq++) seq],
    syncStatus: SyncStatus.live,
    authorFor: farAuthor,
    blockedUserIds: blockedUserIds,
    answerFirst: channel.answer,
  );
  await runFrames(tester, const Duration(seconds: 1));
  return harness;
}

String farAuthor(int seq) => seq.isEven ? 'ann' : 'bo';

/// Puts the channel's page up again, over the same store and server.
Future<void> showFarChannel(WidgetTester tester, HistoryHarness harness) =>
    tester.pumpWidget(
      UncontrolledProviderScope(
        container: harness.container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: const Scaffold(body: ChannelScreen(channelId: 'c1')),
        ),
      ),
    );

/// Lets [time] pass frame by frame, with room for pictures to decode, which test time cannot do.
Future<void> runFrames(WidgetTester tester, Duration time) async {
  for (var spent = Duration.zero; spent < time; spent += _frame) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.pump(_frame);
  }
}

/// Starts a jump to message [seq] and leaves it looking.
void startJump(HistoryHarness harness, int seq) => unawaited(
  harness.container.read(messageJumpProvider.notifier).jumpTo('c1', 'm$seq'),
);

/// Jumps to message [seq] and waits until it was found; the list has not moved yet.
Future<void> jumpTo(
  WidgetTester tester,
  HistoryHarness harness,
  int seq,
) async {
  startJump(harness, seq);
  for (var i = 0; i < 600; i++) {
    if (harness.container.read(messageJumpProvider) is MessageJumpArrived) {
      return;
    }
    await runFrames(tester, _frame);
  }
  fail('the jump to $seq never arrived');
}

/// How far the middle of row [seq] is from the middle of the list, or null while it is not built.
double? fromMiddle(WidgetTester tester, int seq) {
  final row = find.byKey(ValueKey('m$seq'));
  if (row.evaluate().isEmpty) return null;
  final list = transcriptScroll(tester).position.context.storageContext;
  final box = list.findRenderObject()! as RenderBox;
  final middle = box.localToGlobal(box.size.center(Offset.zero));
  return tester.getRect(row).center.dy - middle.dy;
}

bool get isLit => _jumpHighlight.evaluate().isNotEmpty;

/// The oldest and newest message built right now, for a failure to say where the list stands instead.
String _shown(WidgetTester tester) {
  final rows = find.byWidgetPredicate(
    (w) => switch (w.key) {
      ValueKey(value: final String id) => RegExp(r'^m\d+$').hasMatch(id),
      _ => false,
    },
  );
  final seqs = [
    for (final row in tester.widgetList(rows))
      int.parse((row.key! as ValueKey<String>).value.substring(1)),
  ]..sort();
  return seqs.isEmpty ? 'nothing' : '${seqs.first} to ${seqs.last}';
}

/// The row is lit a second after the jump, and in the middle.
Future<void> expectLanded(WidgetTester tester, int seq) async {
  await runFrames(tester, const Duration(seconds: 1));
  expect(
    fromMiddle(tester, seq),
    isNotNull,
    reason: 'row $seq is not there, the list shows ${_shown(tester)}',
  );
  expect(
    fromMiddle(tester, seq)!.abs(),
    lessThan(40),
    reason: 'row $seq is not in the middle',
  );
  expect(isLit, isTrue, reason: 'row $seq is not lit');
}

/// A test that leaves the channel at its end, failed or not, so the last timers of the flash and of drift run out.
void farJumpTest(String name, Future<void> Function(WidgetTester) body) =>
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 8));
      }
    });
