// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A one-line preview of a message draws the deployment's own emoji as the
/// image the transcript draws, never as the `:shortcode:` that was typed.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/custom_emoji_image.dart';
import 'package:slimm_app/src/features/messages/widgets/message_preview_text.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_banner.dart';
import 'package:slimm_app/src/features/messages/widgets/reply_quote.dart';
import 'package:slimm_design_system/design_system.dart';

import 'message_row_harness.dart';

final _png = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  ),
);

const _content = 'like the ones that like you :smart:';
final _emoji = find.byWidgetPredicate(
  (w) => w is CustomEmojiImage && w.emojiId == 'emoji-smart',
);

Widget _harness(Widget child, {Map<String, String> index = _index}) => harness(
  child,
  overrides: [
    customEmojiIndexProvider.overrideWithValue(index),
    customEmojiImageProvider.overrideWith((ref, id) => _png),
  ],
);

const _index = {'smart': 'emoji-smart'};

void main() {
  testWidgets('a reply quote draws the parent\'s own emoji as its image', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        ReplyQuote(
          resolved: message(id: 'parent', content: _content),
          onTap: () {},
        ),
      ),
    );
    await tester.pump();

    expect(_emoji, findsOneWidget);
    expect(find.textContaining(':smart:'), findsNothing);
    expect(find.textContaining('like the ones that like you'), findsOneWidget);
    // The image is one caption line tall and stays inside the quote's own line.
    final line = AppText.caption.fontSize! * AppText.caption.height!;
    expect(tester.getSize(_emoji), Size.square(line));
    final quote = tester.getRect(find.byKey(ReplyQuote.quoteKey));
    final image = tester.getRect(_emoji);
    expect(image.top, greaterThanOrEqualTo(quote.top));
    expect(image.bottom, lessThanOrEqualTo(quote.bottom));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a shortcode the deployment does not have stays as typed', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        ReplyQuote(
          resolved: message(id: 'parent', content: _content),
          onTap: () {},
        ),
        index: const {'other': 'emoji-other'},
      ),
    );
    await tester.pump();

    expect(_emoji, findsNothing);
    expect(find.textContaining(':smart:'), findsOneWidget);
  });

  testWidgets('a shortcode inside inline code stays text in the quote', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        ReplyQuote(
          resolved: message(id: 'parent', content: 'type `:smart:` to add it'),
          onTap: () {},
        ),
      ),
    );
    await tester.pump();

    expect(_emoji, findsNothing);
    expect(find.textContaining('type :smart: to add it'), findsOneWidget);
  });

  testWidgets('the reply banner over the composer draws it too', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        ReplyBanner(
          message: message(content: _content),
          onCancel: () {},
        ),
      ),
    );
    await tester.pump();

    expect(_emoji, findsOneWidget);
    expect(find.textContaining(':smart:'), findsNothing);
  });

  testWidgets('a pinned, saved, thread or inbox row draws it too', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        const MessagePreviewText(
          messageId: 'm1',
          content: _content,
          mentions: [],
        ),
      ),
    );
    await tester.pump();

    expect(_emoji, findsOneWidget);
    expect(find.textContaining(':smart:'), findsNothing);
  });
}
