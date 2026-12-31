// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Underline, bold italic and quotes read as on Discord, in what was copied
/// from there and in what is written here.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/message_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/message_inline.dart';
import 'package:slimm_app/src/features/messages/widgets/message_markdown_blocks.dart';

/// [nodes] written back as tags, to read a tree at a glance.
String _tags(List<InlineNode> nodes) => nodes.map((node) {
  return switch (node) {
    InlineText(:final text) => text,
    InlineBold(:final children) => '<b>${_tags(children)}</b>',
    InlineItalic(:final children) => '<i>${_tags(children)}</i>',
    InlineUnderline(:final children) => '<u>${_tags(children)}</u>',
    InlineSpoiler(:final children) => '<sp>${_tags(children)}</sp>',
    InlineStrikethrough(:final children) => '<s>${_tags(children)}</s>',
    _ => '?',
  };
}).join();

String _read(String text) => _tags(parseInline(text));

List<String> _blocks(String text, {bool notes = false}) => [
  for (final block in splitMarkdownBlocks(text, notes: notes))
    switch (block) {
      QuoteBlock(:final text) => 'quote:$text',
      ParagraphBlock(:final text) => 'text:$text',
      _ => 'other',
    },
];

void main() {
  test('two underscores underline', () {
    expect(_read('__Rules__ apply'), '<u>Rules</u> apply');
    expect(_read('**__both__**'), '<b><u>both</u></b>');
    expect(_read('___all___'), '<u><i>all</i></u>');
    expect(_read('_one_'), '<i>one</i>');
    expect(_read('a__b__c and snake_case_name'), 'a__b__c and snake_case_name');
    expect(_read('__open'), '__open');
  });

  test('three stars are bold and italic, with none left over', () {
    expect(_read('***WOW***'), '<b><i>WOW</i></b>');
    expect(_read('**bold *and italic***'), '<b>bold <i>and italic</i></b>');
    expect(_read('**bold** *italic*'), '<b>bold</b> <i>italic</i>');
  });

  test('two spoilers or strikes side by side stay two', () {
    expect(_read('||snape||||kills||'), '<sp>snape</sp><sp>kills</sp>');
    expect(
      _read('||pop||||pop||||pop||'),
      '<sp>pop</sp><sp>pop</sp><sp>pop</sp>',
    );
    expect(_read('~~a~~~~b~~'), '<s>a</s><s>b</s>');
    expect(plainPreview('||snape||||kills||'), isNot(contains('kills')));
  });

  test('headings and lists stay ones inside a long quote', () {
    final quote =
        splitMarkdownBlocks('>>> # Rules\n- a\n>>> b').single as QuoteBlock;
    expect(quote.blocks, [
      isA<HeadingBlock>(),
      isA<ListBlock>(),
      isA<ParagraphBlock>(),
    ]);
    expect((quote.blocks!.last as ParagraphBlock).text, 'b');
  });

  test('three marks quote everything after them', () {
    expect(_blocks('>>> rules\nbe nice\n\n- no spam'), [
      'quote:rules\nbe nice\n\n- no spam',
    ]);
    expect(_blocks('hi\n>>> a\nb'), ['text:hi', 'quote:a\nb']);
  });

  test('a mark with no space after it is no quote', () {
    for (final text in ['>:(', '>be me', '>>word', '>', '>>>']) {
      expect(_blocks(text), ['text:$text']);
    }
    expect(_blocks('> a\n>\n> b'), ['quote:a\n\nb']);
    expect(_blocks('> > deep'), ['quote:deep']);
    expect(_blocks('>> deep'), ['quote:deep']);
  });

  test('a note is a markdown document and keeps its own rule', () {
    expect(_blocks('>word', notes: true), ['quote:word']);
    expect(_blocks('>>> a\nb', notes: true), ['quote:a', 'text:b']);
  });
}
