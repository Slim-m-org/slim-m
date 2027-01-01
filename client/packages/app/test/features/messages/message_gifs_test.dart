// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A message whose text is only the link to a gif shows the gif and no link.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/message_extras.dart'
    show MessageExtras;
import 'package:slimm_app/src/features/messages/widgets/message_gifs.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';

import 'message_row_harness.dart';

const _link = 'https://klipy.com/gifs/a-cat-that-waves';

/// No picture, so that nothing has to be fetched to draw the row.
const _shown = api.Attachment(
  id: 'g1',
  filename: 'a-cat-that-waves.bin',
  contentType: 'application/octet-stream',
  size: 1,
  gif: api.AttachmentGif(link: _link),
);

Widget _row(String content, List<api.Attachment> attachments) => harness(
  MessageRow(
    message: message(content: content),
    grouped: false,
    showNewDivider: false,
    knownUsernames: const {},
    actions: noActions,
    editing: false,
    callbacks: MessageRowCallbacks(
      onRetry: () {},
      onDiscard: () {},
      onPickReaction: (_) {},
      onReactionTap: (_) {},
      onVote: (_) {},
      onSubmitEdit: (_) {},
      onCancelEdit: () {},
    ),
    extras: MessageExtras(attachments: attachments),
  ),
);

void main() {
  test('only links whose gifs are there count as shown', () {
    expect(isOnlyGifLinks(' $_link\n', const [_shown]), isTrue);
    expect(isOnlyGifLinks('look $_link', const [_shown]), isFalse);
    expect(
      isOnlyGifLinks('$_link https://a.example/', const [_shown]),
      isFalse,
    );
    expect(isOnlyGifLinks(_link, const []), isFalse);
    expect(isOnlyGifLinks('', const [_shown]), isFalse);
  });

  testWidgets('a link alone gives way to its gif', (tester) async {
    await tester.pumpWidget(_row(_link, const [_shown]));
    await tester.pump();
    expect(find.textContaining(_link, findRichText: true), findsNothing);

    await tester.pumpWidget(_row('look $_link', const [_shown]));
    await tester.pump();
    expect(find.textContaining(_link, findRichText: true), findsOneWidget);

    await tester.pumpWidget(_row(_link, const []));
    await tester.pump();
    expect(find.textContaining(_link, findRichText: true), findsOneWidget);
  });
}
