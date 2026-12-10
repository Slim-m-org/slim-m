// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One-line previews of a message's text, for quotes and banners.
library;

import 'features/messages/widgets/message_inline.dart';
import 'hidden_characters.dart';

final _fence = RegExp(r'```[\s\S]*?(?:```|$)');
final _fenceBody = RegExp(r'^```[^\n`]*\n((?:(?!```)[\s\S])*)(?:```)?$');
final _whitespace = RegExp(r'\s+');

/// What a spoiler reads as in a preview: the transcript hides it, so a quote
/// or a banner must not show what is under it.
const spoilerPlaceholder = '[spoiler]';

/// [content] flattened to one line of plain text: a fenced block becomes
/// "[code]", inline code loses its backticks, a spoiler becomes
/// [spoilerPlaceholder] and bold, italic and strikethrough lose their markers.
/// Walks the same parse the transcript renders, so a preview can never show
/// what the transcript hides. Empty when nothing is left.
String plainPreview(String content) {
  final drawable = drawableText(content);
  final onlyCode = _codeOnlyPreview(drawable);
  if (onlyCode != null) return onlyCode;
  final withoutFences = drawable.replaceAll(_fence, ' [code] ');
  final text = parseInline(withoutFences).map(_flatten).join();
  return text.replaceAll(_whitespace, ' ').trim();
}

/// The first code line of a message that is nothing but a fenced block, else null.
String? _codeOnlyPreview(String content) {
  final match = _fenceBody.firstMatch(content.trim());
  if (match == null) return null;
  for (final line in match.group(1)!.split('\n')) {
    final text = line.trim();
    if (text.isNotEmpty) return text;
  }
  return null;
}

String _flatten(InlineNode node) => switch (node) {
  InlineText(:final text) => text,
  InlineCode(:final text) => text,
  InlineMention(:final raw) => raw,
  InlineRoleMention(:final name) => '@$name',
  InlineEmoji(:final raw) => raw,
  InlineLink(:final url) => url,
  InlineMessageLink(:final raw) => raw,
  InlineChannelMention() => '#channel',
  InlineBold(:final children) ||
  InlineItalic(:final children) ||
  InlineStrikethrough(:final children) => children.map(_flatten).join(),
  InlineSpoiler() => spoilerPlaceholder,
};

/// The `:shortcode:` tokens [content]'s parse reads as emoji, so a preview
/// draws as an image only what the transcript does: one inside inline code,
/// a fence or a spoiler is not among them.
Set<String> previewEmojiTokens(String content) {
  final found = <String>{};
  final text = drawableText(content).replaceAll(_fence, ' ');
  for (final node in parseInline(text)) {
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
        InlineStrikethrough(:final children):
      for (final child in children) {
        _collectEmoji(child, into);
      }
    default:
  }
}

/// [plainPreview] cut to [maxRunes] runes, or "(no text)" when it is empty.
/// Rune-safe: `String.substring` cuts mid-surrogate outside the BMP.
String previewSnippet(String content, {required int maxRunes}) {
  final oneLine = plainPreview(content);
  if (oneLine.isEmpty) return '(no text)';
  final runes = oneLine.runes.toList(growable: false);
  if (runes.length <= maxRunes) return oneLine;
  return '${String.fromCharCodes(runes.take(maxRunes))}…';
}
