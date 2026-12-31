// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One-line previews of a message's text, for quotes and banners.
library;

import 'features/messages/widgets/message_fences.dart';
import 'features/messages/widgets/message_inline.dart';
import 'features/messages/widgets/message_time_text.dart';
import 'hidden_characters.dart';

final _unclosed = RegExp(r'```[\s\S]*$');
final _whitespace = RegExp(r'\s+');

/// What a spoiler reads as in a preview: the transcript hides it, so a quote
/// or a banner must not show what is under it.
const spoilerPlaceholder = '[spoiler]';

/// [content] flattened to one line of plain text: a fenced block becomes
/// "[code]", inline code loses its backticks, a spoiler becomes
/// [spoilerPlaceholder] and bold, italic and strikethrough lose their markers.
/// Of `[words](address)` only the words are left, whoever wrote it: nothing here is a link.
/// A channel in [channelNames] reads by name; any other as "#channel".
/// Walks the same parse the transcript renders, so a preview can never show
/// what the transcript hides. Empty when nothing is left.
String plainPreview(
  String content, {
  Map<String, String> channelNames = const {},
}) {
  final drawable = drawableText(content);
  final onlyCode = _codeOnlyPreview(drawable);
  if (onlyCode != null) return onlyCode;
  final text = parseInline(
    _withoutCode(drawable, ' [code] '),
    maskedLinks: true,
  ).map((node) => _flatten(node, channelNames)).join();
  return text.replaceAll(_whitespace, ' ').trim();
}

/// The first code line of a message that is nothing but a fenced block, else null.
String? _codeOnlyPreview(String content) {
  final text = content.trim();
  final spans = fenceSpans(text);
  // One that is still open reads as code too; a draft or a cut text ends so.
  final code = switch (spans) {
    [final only] when only.start == 0 && only.end == text.length =>
      only.block.code,
    [] => _openBlock.firstMatch(text)?.group(1),
    _ => null,
  };
  if (code == null) return null;
  for (final line in code.split('\n')) {
    final text = line.trim();
    if (text.isNotEmpty) return text;
  }
  return null;
}

final _openBlock = RegExp(r'^```[^\n`]*\n((?:(?!```)[\s\S])*)$');

/// [text] with [mark] for each block of code, an unclosed one included.
String _withoutCode(String text, String mark) {
  final out = StringBuffer();
  var from = 0;
  for (final span in fenceSpans(text)) {
    out
      ..write(text.substring(from, span.start))
      ..write(mark);
    from = span.end;
  }
  out.write(text.substring(from).replaceAll(_unclosed, mark));
  return out.toString();
}

final _inlineCode = RegExp(r'`[^`\n]+`');

/// [text] without its code, blocks and inline, as the server reads it for links and mentions.
String proseOutsideCode(String text) {
  final out = StringBuffer();
  var from = 0;
  for (final span in fenceSpans(text)) {
    out
      ..write(text.substring(from, span.start))
      ..write(' ');
    from = span.end;
  }
  out.write(text.substring(from));
  return out.toString().replaceAll(_inlineCode, ' ');
}

String _flatten(InlineNode node, Map<String, String> channels) =>
    switch (node) {
      InlineText(:final text) => text,
      InlineCode(:final text) => text,
      InlineMention(:final raw) => raw,
      InlinePerson(:final name) => '@${drawableText(name)}',
      InlineRoleMention(:final name) => '@$name',
      InlineEmoji(:final raw) => raw,
      InlineLink(:final url) => url,
      InlineTime() => describeTime(node),
      InlineMaskedLink(:final children, :final url, isApart: true) =>
        '${_flattenAll(children, channels)} $url',
      InlineMaskedLink(:final children) => _flattenAll(children, channels),
      InlineMessageLink(:final raw) => raw,
      InlineChannelMention(:final channelId) =>
        '#${channels[channelId] ?? 'channel'}',
      InlineBold(:final children) ||
      InlineItalic(:final children) ||
      InlineUnderline(:final children) ||
      InlineStrikethrough(:final children) => _flattenAll(children, channels),
      InlineSpoiler() => spoilerPlaceholder,
    };

String _flattenAll(List<InlineNode> nodes, Map<String, String> channels) =>
    nodes.map((node) => _flatten(node, channels)).join();

/// The `:shortcode:` tokens [content]'s parse reads as emoji, so a preview
/// draws as an image only what the transcript does: one inside inline code,
/// a fence or a spoiler is not among them.
Set<String> previewEmojiTokens(String content) {
  final found = <String>{};
  final text = _withoutCode(drawableText(content), ' ');
  for (final node in parseInline(text, maskedLinks: true)) {
    _collectEmoji(node, found);
  }
  return found;
}

void _collectEmoji(InlineNode node, Set<String> into) {
  switch (node) {
    case InlineEmoji(:final raw):
      into.add(raw);
    case InlineBold(:final children) ||
        InlineItalic(:final children) ||
        InlineUnderline(:final children) ||
        InlineStrikethrough(:final children) ||
        InlineMaskedLink(:final children):
      for (final child in children) {
        _collectEmoji(child, into);
      }
    default:
  }
}

/// [plainPreview] cut to [maxRunes] runes, or "(no text)" when it is empty.
/// Rune-safe: `String.substring` cuts mid-surrogate outside the BMP.
String previewSnippet(
  String content, {
  required int maxRunes,
  Map<String, String> channelNames = const {},
}) {
  final oneLine = plainPreview(content, channelNames: channelNames);
  if (oneLine.isEmpty) return '(no text)';
  final runes = oneLine.runes.toList(growable: false);
  if (runes.length <= maxRunes) return oneLine;
  return '${String.fromCharCodes(runes.take(maxRunes))}…';
}
