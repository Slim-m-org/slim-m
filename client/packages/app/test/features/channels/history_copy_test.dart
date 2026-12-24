// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A channel still being filled from Discord says so where its oldest message
/// is, brings in what came since, and says where it starts once all is here.
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/channels/providers/history_copy.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';

import '../../channel_history_harness.dart';

final _note = find.textContaining('History is still being copied');
final _start = find.textContaining('Welcome to #general');

class _Copy {
  _Copy({this.isServed = true});

  final bool isServed;
  bool isCopying = true;
  bool fails = false;
  bool pagesFail = false;
  int asked = 0;

  Future<http.Response?> answer(http.Request request) async {
    if (request.url.path == '/version') {
      return _json({
        'name': 'slimm',
        'version': '1',
        'protocol': 1,
        'capabilities': [if (isServed) 'history_copy'],
      });
    }
    if (pagesFail && request.url.queryParameters.containsKey('before')) {
      return http.Response('{"error":"no"}', 500);
    }
    if (request.url.path != '/channels/c1/history-copy') return null;
    asked++;
    if (fails) return http.Response('{"error":"no"}', 500);
    return _json({'is_copying': isCopying});
  }

  http.Response _json(Object body) => http.Response(
    jsonEncode(body),
    200,
    headers: {'content-type': 'application/json'},
  );
}

List<int> _range(int from, int to) => [
  for (var seq = from; seq <= to; seq++) seq,
];

Future<void> _later(WidgetTester tester) async {
  await tester.pump(historyCopyInterval);
  await flush(tester);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 5));
}

void main() {
  testWidgets('it says so, follows what comes, and ends at the real start', (
    tester,
  ) async {
    final copy = _Copy();
    final server = _range(100, 104);
    await mountChannel(
      tester,
      serverSeqs: server,
      seededSeqs: _range(100, 104),
      answerFirst: copy.answer,
    );
    await scrollToOldest(tester);
    expect(_note, findsOneWidget);
    expect(_start, findsNothing, reason: 'it does not start here');
    expect(copy.asked, 1);

    server.insertAll(0, _range(97, 99));
    await _later(tester);
    expect(find.text('message 97'), findsOneWidget);
    expect(_note, findsOneWidget);

    copy.fails = true;
    await _later(tester);
    expect(_note, findsOneWidget, reason: 'one failed question ends nothing');

    copy
      ..fails = false
      ..isCopying = false;
    server.insert(0, 96);
    await _later(tester);
    expect(find.text('message 96'), findsOneWidget);
    expect(_note, findsNothing);
    expect(_start, findsOneWidget);
    final asked = copy.asked;
    await _later(tester);
    expect(copy.asked, asked, reason: 'nothing left to ask');
    await _unmount(tester);
  });

  testWidgets('a channel opened before anything came fills by itself', (
    tester,
  ) async {
    final copy = _Copy();
    final server = <int>[];
    await mountChannel(
      tester,
      serverSeqs: server,
      seededSeqs: const [],
      answerFirst: copy.answer,
      syncStatus: SyncStatus.live,
    );
    expect(_note, findsOneWidget);

    server.addAll(_range(97, 99));
    await _later(tester);
    expect(find.text('message 99'), findsOneWidget);

    copy.isCopying = false;
    await _later(tester);
    expect(_start, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('one page that failed is asked for again, also the last', (
    tester,
  ) async {
    final copy = _Copy();
    final server = _range(100, 104);
    await mountChannel(
      tester,
      serverSeqs: server,
      seededSeqs: _range(100, 104),
      answerFirst: copy.answer,
    );
    await scrollToOldest(tester);
    server.insertAll(0, _range(97, 99));
    copy.pagesFail = true;
    await _later(tester);
    copy.isCopying = false;
    await _later(tester);
    expect(_start, findsNothing, reason: 'the last page never came');

    copy.pagesFail = false;
    await _later(tester);
    expect(find.text('message 97'), findsOneWidget);
    expect(_start, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('a first question that failed is asked again', (tester) async {
    final copy = _Copy()..fails = true;
    await mountChannel(
      tester,
      serverSeqs: _range(100, 104),
      seededSeqs: _range(100, 104),
      answerFirst: copy.answer,
    );
    await scrollToOldest(tester);
    expect(_start, findsNothing, reason: 'nobody said it starts here');

    copy.fails = false;
    await _later(tester);
    expect(_note, findsOneWidget);
    copy.isCopying = false;
    await _later(tester);
    expect(_start, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('a server that cannot say is not asked', (tester) async {
    final copy = _Copy(isServed: false);
    await mountChannel(
      tester,
      serverSeqs: _range(100, 104),
      seededSeqs: _range(100, 104),
      answerFirst: copy.answer,
    );
    await scrollToOldest(tester);
    expect(_start, findsOneWidget);
    expect(copy.asked, 0);
    await _unmount(tester);
  });
}
