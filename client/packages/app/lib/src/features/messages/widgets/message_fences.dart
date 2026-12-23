// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Splitting a message body into plain-text and fenced-code blocks.
///
/// Marks on lines of their own are paired first. What is left is read as
/// Discord reads it, where a block opens and closes anywhere in a line, which
/// is how most bots write one. The server finds the same blocks in
/// `crates/slimm-server/src/code_fences.rs`.
library;

const _fence = '```';
final RegExp _fenceOpen = RegExp(r'^```([A-Za-z0-9_+#-]*)\s*$');
final RegExp _fenceClose = RegExp(r'^```\s*$');
final RegExp _textThenClose = RegExp(r'^(?:(?!```)[\s\S])+```\s*$');
final RegExp _something = RegExp(r'\S');

/// A first line that is a language and nothing else, with code below it.
final RegExp _language = RegExp(r'^([A-Za-z0-9_+#.-]*)[^\S\n]*\n(?=[\s\S]*\S)');
final RegExp _lineEnds = RegExp(r'^[\r\n]+|[\r\n]+$');
final RegExp _quoteMark = RegExp(r'^> ?', multiLine: true);

/// One piece of a message: either running text or a fenced code block.
sealed class MessageBlock {
  const MessageBlock();
}

class TextBlock extends MessageBlock {
  const TextBlock(this.text);
  final String text;
}

/// [language] is the raw fence token, un-normalised, or null for an
/// unlabelled fence (` ``` ` with nothing after it).
class CodeBlock extends MessageBlock {
  const CodeBlock(this.language, this.code);
  final String? language;
  final String code;
}

/// A block and where it is, both marks included.
typedef FenceSpan = ({int start, int end, CodeBlock block});

/// The fenced blocks of [content], in order. An opening fence with no closing
/// one after it is not a fence at all, so it never swallows what follows it.
List<FenceSpan> fenceSpans(String content) {
  if (!content.contains(_fence)) return const [];
  final spans = <FenceSpan>[];
  var from = 0;
  for (final whole in _wholeLineSpans(content)) {
    _inlineSpans(content, from, whole.start, spans);
    from = whole.end;
    spans.add(whole);
  }
  _inlineSpans(content, from, content.length, spans);
  return spans;
}

CodeBlock _block(String language, String code) =>
    CodeBlock(language.isEmpty ? null : language, code);

/// The blocks whose two marks have a line each to themselves.
List<FenceSpan> _wholeLineSpans(String content) {
  final spans = <FenceSpan>[];
  ({int start, int code, String language})? open;
  var start = 0;
  for (final line in content.split('\n')) {
    final next = start + line.length + 1;
    if (open == null) {
      final language = _fenceOpen.firstMatch(line)?.group(1);
      if (language != null) {
        open = (start: start, code: next, language: language);
      }
    } else if (_fenceClose.hasMatch(line)) {
      final code = start == open.code
          ? ''
          : content.substring(open.code, start - 1);
      spans.add((
        start: open.start,
        end: start + _fence.length,
        block: _block(open.language, code),
      ));
      open = null;
    } else if (_endsInAClose(line)) {
      // Not one of these then, but one of the others.
      open = null;
    }
    start = next;
  }
  return spans;
}

/// Whether a block that opened above ends in the text of this line.
bool _endsInAClose(String line) => _textThenClose.hasMatch(line);

/// The blocks between [from] and [to] that share a line with other text or
/// have only one.
void _inlineSpans(String content, int from, int to, List<FenceSpan> spans) {
  final text = content.substring(from, to);
  // A block whose spoiler is still closed would be drawn in the open.
  final lastBars = text.lastIndexOf('||');
  var inSpoiler = false;
  var counted = 0;
  var textFrom = 0;
  var at = 0;
  while ((at = text.indexOf('`', at)) != -1) {
    if (_isEscaped(text, at)) {
      at++;
    } else if (text.startsWith(_fence, at)) {
      final close = text.indexOf(_fence, at + _fence.length);
      if (close == -1) return;
      final end = close + _fence.length;
      if ('||'.allMatches(text.substring(counted, at)).length.isOdd) {
        inSpoiler = !inSpoiler;
      }
      counted = end;
      final found = inSpoiler && lastBars >= end
          ? null
          : _inlineBlock(
              text.substring(textFrom, at),
              text.substring(at + _fence.length, close),
            );
      if (found != null) {
        spans.add((
          start: from + at - found.quoteMark,
          end: from + end,
          block: found.block,
        ));
        textFrom = end;
        inSpoiler = false;
      }
      at = end;
    } else {
      at += _codeSpanLength(text, at) ?? 1;
    }
  }
}

/// What stands [inside] both marks, after the text [before] the first one.
/// [quoteMark] is how much of that text only says that the block is quoted.
({int quoteMark, CodeBlock block})? _inlineBlock(String before, String inside) {
  if (!_something.hasMatch(inside)) return null;
  final language = _language.firstMatch(inside);
  final rest = language == null ? inside : inside.substring(language.end);
  final code = rest.replaceAll(_lineEnds, '');
  final line = before.substring(before.lastIndexOf('\n') + 1);
  final isQuoted = const {'>', '>>>'}.contains(line.replaceAll(' ', ''));
  return (
    quoteMark: isQuoted ? line.length : 0,
    block: _block(
      language?.group(1) ?? '',
      isQuoted ? code.replaceAll(_quoteMark, '') : code,
    ),
  );
}

/// How long the code span opening at [at] is, both its marks included.
int? _codeSpanLength(String text, int at) {
  for (var end = at + 1; end < text.length; end++) {
    if (text[end] == '\n') return null;
    if (text[end] == '`') return end > at + 1 ? end + 1 - at : null;
  }
  return null;
}

/// Whether an odd run of backslashes stands before [at].
bool _isEscaped(String text, int at) {
  var before = at;
  while (before > 0 && text[before - 1] == r'\') {
    before--;
  }
  return (at - before).isOdd;
}

final RegExp _restOfLine = RegExp(r'[^\S\n]*(\n?)');

/// Splits [content] on fenced code. The text around a block loses the line
/// break beside it, which only set the block apart.
List<MessageBlock> splitMessageBlocks(String content) {
  final spans = fenceSpans(content);
  if (spans.isEmpty) return [TextBlock(content)];
  final blocks = <MessageBlock>[];
  var from = 0;
  var endsInBreak = false;
  for (final (:start, :end, :block) in spans) {
    final text = content.substring(from, start);
    if (text.isNotEmpty) {
      blocks.add(
        TextBlock(
          text.endsWith('\n') ? text.substring(0, text.length - 1) : text,
        ),
      );
    }
    blocks.add(block);
    final rest = _restOfLine.matchAsPrefix(content, end)!;
    endsInBreak = rest.group(1) == '\n';
    from = rest.end;
  }
  if (endsInBreak || from < content.length) {
    blocks.add(TextBlock(content.substring(from)));
  }
  return blocks;
}
