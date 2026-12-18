// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A reply to a poll quotes the poll's question, not "(no text)".
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_quote.dart';

import 'message_row_harness.dart';

class _Extras extends MessageExtrasController {
  _Extras(super.ref, Map<String, MessageExtras> seed) {
    state = seed;
  }
}

const _poll = api.Poll(
  question: 'Which potato?',
  options: [api.PollOption(position: 0, label: 'Russet', votes: 0)],
  totalVotes: 0,
  votedOption: null,
  closeAt: null,
  closed: false,
);

void main() {
  testWidgets('a quoted poll shows its question', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      harness(
        ReplyQuote(
          resolved: message(id: 'poll-1', content: ''),
          onTap: () {},
        ),
        overrides: [
          messageExtrasProvider.overrideWith(
            (ref) => _Extras(ref, {'poll-1': const MessageExtras(poll: _poll)}),
          ),
        ],
      ),
    );

    expect(find.textContaining('Which potato?'), findsOneWidget);
    expect(find.textContaining('(no text)'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(r'^Reply to Priya: Which potato\?')),
      findsOneWidget,
    );
    handle.dispose();
  });
}
