// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A thread on a poll names the poll's question, not "(no text)".
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';

import 'thread_panel_rig.dart';

const _parent = api.ThreadParent(
  parentChannelId: 'general',
  parentChannelName: 'general',
  parentMessageId: 'poll-1',
  parentContent: '',
  parentAuthorId: 'taka',
  parentAuthorDisplayName: 'Taka',
  parentCreatedAt: rigBase - 60000,
);

const _poll = api.Poll(
  question: 'Which potato?',
  options: [
    api.PollOption(position: 0, label: 'Russet', votes: 0),
    api.PollOption(position: 1, label: 'Yukon', votes: 0),
  ],
  totalVotes: 0,
  votedOption: null,
  closeAt: null,
  closed: false,
);

void main() {
  testWidgets('the thread root quotes the poll question', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpRig(
      tester,
      [rigMessage('r1', 1, 'nick')],
      parent: _parent,
      extras: {'poll-1': const MessageExtras(poll: _poll)},
    );

    expect(find.text('Which potato?'), findsOneWidget);
    expect(find.text('(no text)'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(r'^Thread on Taka: Which potato\?')),
      findsOneWidget,
    );

    await settleRig(tester);
    handle.dispose();
  });
}
