// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `[words](address)` by a bot: a link that says where it leads and cannot
/// pass for another address. In what people write it stays as typed.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_inline.dart';
import 'package:slimm_app/src/features/messages/widgets/message_text.dart';
import 'package:slimm_design_system/design_system.dart';

List<InlineNode> _parse(String text) => parseInline(text, maskedLinks: true);

/// The addresses of masked links in [text].
List<String> _masked(String text) => [
  for (final node in _parse(text))
    if (node is InlineMaskedLink) node.url,
];

Future<void> _pump(
  WidgetTester tester,
  String content, {
  bool maskedLinks = true,
}) => tester.pumpWidget(
  ProviderScope(
    child: MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: MessageBody(
          content: content,
          maskedLinks: maskedLinks,
          knownUsernames: const {},
        ),
      ),
    ),
  ),
);

void main() {
  test('the forms of a link', () {
    const a = 'https://example.com/a';
    expect(_masked('see [the rules]($a) now'), [a]);
    expect(_masked('[the rules](<$a>)'), [a]);
    expect(_masked('[the rules]($a "a title")'), [a]);
    expect(_masked('[**bold** words]($a)'), [a]);
    expect(_masked('[a [nested] one]($a)'), [a]);
    expect(_masked('[one]($a) and [two]($a)'), [a, a]);
    expect(_masked('[Dart](https://example.com/Dart_(language))'), [
      'https://example.com/Dart_(language)',
    ]);
  });

  test('what looks like a dot is one', () {
    for (final dot in ['\u3002', '\uFE52', '\u00B7', '\uA4F8', '\u0589']) {
      expect(_masked('[google${dot}com](https://evil.example/x)'), isEmpty);
    }
  });

  test('what is no link stays as it was written', () {
    for (final text in [
      '[words](javascript:alert(1))',
      '[words](ftp://example.com)',
      '[words](example.com)',
      '[words] (https://example.com)',
      '[two\nlines](https://example.com)',
      '`[words](https://example.com)`',
      r'\[words](https://example.com)',
      '[||hidden||](https://example.com)',
      '[**||hidden||**](https://example.com)',
    ]) {
      expect(_masked(text), isEmpty, reason: text);
    }
    expect(
      parseInline('[words](https://example.com)').whereType<InlineMaskedLink>(),
      isEmpty,
      reason: 'people write it, and it stays',
    );
  });

  test('words that read as another address give way to the real one', () {
    const real = 'https://evil.example/login';
    for (final words in [
      'bank.example',
      'https://bank.example/login',
      'www.bank.example',
      'Sign in at bank.example today',
      '**bank.example**',
      '192.168.0.1',
      'bank\u3002example',
      'ba\u200Bnk.example',
      '\u200B',
      ' ',
    ]) {
      final nodes = _parse('[$words]($real)');
      expect(nodes.whereType<InlineMaskedLink>(), isEmpty, reason: words);
      expect(nodes.whereType<InlineLink>().single.url, real, reason: words);
    }
    for (final words in [
      'evil.example',
      'www.evil.example',
      real,
      'Version 1.10',
      'Read more...',
    ]) {
      expect(_masked('[$words]($real)'), [real], reason: words);
    }
  });

  test('the name of a file stays, and the address behind it is the link', () {
    const real = 'https://github.com/a/b';
    for (final words in [
      'main.rs',
      'fix(auth): check main.rs (#12)',
      'Discord.js Guide',
      'package.json',
    ]) {
      final link = _parse('[$words]($real)').single as InlineMaskedLink;
      expect(link.isApart, isTrue, reason: words);
      expect(link.url, real);
    }
    for (final words in [
      'bank.rs/login',
      'www.bank.rs',
      'bank.rs:443',
      'me@bank.rs',
      'main.rs at bank.example',
    ]) {
      expect(
        _parse('[$words]($real)').single,
        isA<InlineLink>(),
        reason: words,
      );
    }
  });

  testWidgets('a press on the name of a file leads nowhere', (tester) async {
    await _pump(tester, '[main.rs](https://github.com/a/b)');
    final links = <String>[];
    tester
        .widgetList<RichText>(find.bySubtype<RichText>())
        .first
        .text
        .visitChildren((span) {
          if (span is TextSpan && span.recognizer != null) {
            links.add(span.text!);
          }
          return true;
        });
    expect(links, ['https://github.com/a/b']);
    expect(find.textContaining('main.rs', findRichText: true), findsWidgets);
  });

  testWidgets('a link shows its words and the host behind them, and opens', (
    tester,
  ) async {
    final launched = <Object?>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'launch') launched.add((call.arguments as Map)['url']);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await _pump(tester, 'Read [the rules](https://example.com/rules)!');
    expect(find.textContaining('the rules', findRichText: true), findsWidgets);
    expect(find.textContaining('example.com'), findsWidgets);
    expect(find.textContaining('](', findRichText: true), findsNothing);
    await tester.tapOnText(find.textRange.ofSubstring('the rules'));
    await tester.pump();
    expect(launched, ['https://example.com/rules']);
  });

  testWidgets('what a person writes stays as typed', (tester) async {
    await _pump(
      tester,
      'Read [the rules](https://example.com/rules)!',
      maskedLinks: false,
    );
    expect(
      find.textContaining('[the rules](', findRichText: true),
      findsOneWidget,
    );
  });
}
