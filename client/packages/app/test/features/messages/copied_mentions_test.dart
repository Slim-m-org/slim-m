// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The people a copied text names, by what the message says beside its text.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/local_message_of.dart';
import 'package:slimm_app/src/features/messages/widgets/copied_mentions.dart';
import 'package:slimm_app/src/features/messages/widgets/message_fences.dart';
import 'package:slimm_app/src/features/messages/widgets/message_inline.dart';
import 'package:slimm_app/src/features/palette/widgets/palette_highlight.dart';
import 'package:slimm_app/src/message_preview.dart';

api.CopiedMention _of(String userId, String content, String text) =>
    api.CopiedMention(userId: userId, start: content.indexOf(text), text: text);

/// The people a content names, and the plain text around them.
List<Object> _read(String content, List<api.CopiedMention> mentions) => [
  for (final node in parseInline(withPeople(content, mentions)))
    switch (node) {
      InlinePerson(:final userId, :final name) => (userId, name),
      InlineText(:final text) => text,
      _ => node.runtimeType,
    },
];

void main() {
  test('a name with any sign in it is one person', () {
    const odd = r'\@a] *b* @c \@d `e` _f_ ||g|| https://x.y \u{1F600} ann';
    const content = '$odd: *hi* $odd';
    final first = _of('u1', content, odd);
    final second = api.CopiedMention(
      userId: 'u2',
      start: content.lastIndexOf(odd),
      text: odd,
    );
    final name = odd.substring(2);
    expect(_read(content, [first, second]), [
      ('u1', name),
      ': ',
      InlineItalic,
      ' ',
      ('u2', name),
    ]);
  });

  test('without them, or with ones that do not fit, the text stays', () {
    const content = r'ask \@Ann';
    expect(_read(content, const []), ['ask @Ann']);
    for (final (start, text) in [
      (3, r'\@Ann'),
      (4, r'\@Bob'),
      (99, r'\@Ann'),
      (-1, r'\@Ann'),
      (4, ''),
    ]) {
      final wrong = api.CopiedMention(userId: 'u', start: start, text: text);
      expect(_read(content, [wrong]), ['ask @Ann'], reason: '$start "$text"');
    }
  });

  test("Discord's own numbers are not shown to anybody", () {
    const text =
        'ask <@123456789012345678> or <@&123456789012345678> in '
        '<#123456789012345678>, not `<@123456789012345678>` or <@12>';
    expect(
      plainPreview(text),
      'ask @unknown-user or @unknown-role in #channel, '
      'not <@123456789012345678> or <@12>',
    );
  });

  test('nobody can write a token', () {
    final token = withPeople(r'\@Ann', [_of('u1', r'\@Ann', r'\@Ann')]);
    expect(parseInline(withPeople(token, const [])).single, isA<InlineText>());
  });

  test('a link before a name ends where the name begins', () {
    const content = r'https://example.com/a\@Ann';
    expect(_read(content, [_of('u1', content, r'\@Ann')]), [
      InlineLink,
      ('u1', 'Ann'),
    ]);
  });

  test('code shows the name and no token', () {
    const content = 'see `\\@Ann` and\n```\n\\@Bob\n```';
    final text = withPeople(content, [
      _of('u1', content, r'\@Ann'),
      _of('u2', content, r'\@Bob'),
    ]);
    final blocks = splitMessageBlocks(text);
    final inline = parseInline((blocks.first as TextBlock).text);
    expect(inline.whereType<InlineCode>().single.text, '@Ann');
    expect((blocks.last as CodeBlock).code, '@Bob');
  });

  test('a preview calls them what they are called now', () {
    const content = r'**thanks** \@Old_name_ and \@Bob';
    final text = withPeople(content, [
      _of('u1', content, r'\@Old_name_'),
      _of('u2', content, r'\@Bob'),
    ], nameOf: (id) => id == 'u1' ? '_New_ *name*' : null);
    expect(plainPreview(text), 'thanks @_New_ *name* and @Bob');
    expect(withoutTokens(text), '**thanks** @_New_ *name* and @Bob');
  });

  test('an address holds the name and no token', () {
    const bare = r'https://x.example/\@Ann';
    List<InlineNode> read(String content) => parseInline(
      withPeople(content, [_of('u1', content, r'\@Ann')]),
      maskedLinks: true,
    );
    final bracketed = read('<$bare>').single as InlineLink;
    expect(bracketed.url, 'https://x.example/@Ann');
    final masked = read('[his page]($bare)').single as InlineMaskedLink;
    expect(masked.url, 'https://x.example/@Ann');
    expect(read(r'slimm://message?a=\@Ann'), [
      isA<InlineMessageLink>().having(
        (l) => l.raw,
        'raw',
        isNot(contains('u1')),
      ),
      isA<InlinePerson>(),
    ]);
  });

  group('a search hit is cut by the names in it', () {
    // As long as a real one, since it is part of the token.
    const moss = '019b0a1c-2f3e-7abc-8def-0123456789ab';
    String cut(String content, String terms) => withoutTokens(
      paletteSnippet(
        withPeople(content, [_of(moss, content, r'\@Moss Garden')]),
        terms,
      ),
    );
    final far = List.filled(30, 'padding').join(' ');

    test('one that fits is whole', () {
      expect(
        cut(r'hey ok \@Moss Garden dinner is at eight', 'dinner'),
        'hey ok @Moss Garden dinner is at eight',
      );
    });

    test('a name far in is brought into view, and never cut', () {
      expect(
        cut('$far \\@Moss Garden came', 'moss'),
        '\u2026padding padding padding @Moss Garden came',
      );
      expect(
        cut('$far \\@Moss Garden came around at eight', 'eight'),
        '\u2026@Moss Garden came around at eight',
      );
    });

    test('what is in the token itself is no hit', () {
      expect(
        cut('\\@Moss Garden $far room 20', '20'),
        '\u2026padding padding padding room 20',
      );
    });
  });

  test('a message read by itself says whom it means', () {
    const mention = {'user_id': 'u1', 'start': 0, 'text': r'\@Ann'};
    final read = localMessageOf(
      api.Message.fromJson(const {
        'id': 'm1',
        'channel_id': 'c1',
        'seq': 1,
        'content': r'\@Ann',
        'created_at': 1,
        'copied_mentions': [mention],
        'forwarded': {
          'message_id': 'm0',
          'channel_id': 'c0',
          'created_at': 1,
          'content': r'\@Ann',
          'copied_mentions': [mention],
        },
      }),
    );
    expect(read.copiedMentions.single.userId, 'u1');
    expect(read.forwarded!.copiedMentions.single.userId, 'u1');
  });
}
