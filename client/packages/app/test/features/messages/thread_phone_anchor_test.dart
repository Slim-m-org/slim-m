// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// At phone width a short thread sits on the composer, as a channel does; the
/// space it used to leave under its last reply read as a stuck keyboard. Beside
/// the chat it still reads from the top.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/providers/live_events.dart';

import '../../channel_history_harness.dart';

const _last = 'bro really said friction';

api.Message _reply(int seq, String text) => api.Message(
  id: 'm$seq',
  channelId: 'c1',
  authorId: 'alice',
  authorDisplayName: 'alice',
  seq: seq,
  content: text,
  createdAt: seq * 1000,
  editedAt: null,
);

Future<(HistoryHarness, StreamController<api.ServerEvent>)> _mountThread(
  WidgetTester tester,
  Size size,
) async {
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final h = await mountChannel(
    tester,
    serverSeqs: [1],
    seededSeqs: [1],
    overrides: [liveEventsProvider.overrideWithValue(events.stream)],
  );
  tester.view.physicalSize = size;
  await h.store.upsertChannels([
    const api.Channel(
      id: 'c1',
      name: '',
      kind: 'text',
      createdAt: 0,
      parentMessageId: 'parent-1',
    ),
  ]);
  for (var seq = 2; seq < 5; seq++) {
    await h.store.applyMessages([_reply(seq, 'reply $seq')]);
  }
  await h.store.applyMessages([_reply(5, _last)]);
  await flush(tester);
  return (h, events);
}

/// Unmounted inside the test, or drift's stream teardown is a pending timer.
Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

double _under(WidgetTester tester, Finder below) =>
    tester.getTopLeft(below).dy - tester.getBottomLeft(find.text(_last)).dy;

void main() {
  testWidgets('a short phone thread sits on the composer', (tester) async {
    final (_, events) = await _mountThread(tester, const Size(390, 844));

    void sits() {
      expect(_under(tester, find.text('Message')), inInclusiveRange(0, 48));
      expect(tester.getTopLeft(find.text('message 1')).dy, greaterThan(200));
    }

    sits();
    tester.view.viewInsets = const FakeViewPadding(bottom: 336);
    await flush(tester);
    expect(_under(tester, find.text('Message')), inInclusiveRange(0, 48));
    tester.view.resetViewInsets();
    await flush(tester);
    sits();

    events.add(const api.TypingStarted(channelId: 'c1', userId: 'alice'));
    await flush(tester);
    expect(
      _under(tester, find.textContaining('is typing')),
      inInclusiveRange(0, 24),
    );
    events.add(const api.TypingStopped(channelId: 'c1', userId: 'alice'));
    await flush(tester);
    sits();
    await _unmount(tester);
  });

  testWidgets('a wide thread still reads from the top, and resizing moves it', (
    tester,
  ) async {
    await _mountThread(tester, const Size(900, 844));
    expect(tester.getTopLeft(find.text('message 1')).dy, lessThan(100));
    expect(_under(tester, find.text('Message')), greaterThan(200));

    tester.view.physicalSize = const Size(390, 844);
    await flush(tester);
    expect(_under(tester, find.text('Message')), inInclusiveRange(0, 48));

    tester.view.physicalSize = const Size(900, 844);
    await flush(tester);
    expect(tester.getTopLeft(find.text('message 1')).dy, lessThan(100));
    await _unmount(tester);
  });
}
