// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Splitting a message body into plain-text and fenced-code blocks.
///
/// Marks are read from left to right, as Discord does, and a block opens and
/// closes anywhere in a line, which is how most bots write one. Two marks that
/// each begin a line belong together, whatever is in the lines between. The
/// server finds the same blocks in `crates/slimm-server/src/code_fences.rs`.
library;

import 'copied_mentions.dart' show withoutTokens;

const _fence = '```';
final RegExp _fenceOpen = RegExp(r'^```([A-Za-z0-9_+#-]*)\s*$');
final RegExp _something = RegExp(r'\S');

/// A first line that is a language and nothing else, with code below it.
final RegExp _language = RegExp(r'^([A-Za-z0-9_+#.-]*)[^\S\n]*\n(?=[\s\S]*\S)');
final RegExp _lineEnds = RegExp(r'^[\r\n]+|[\r\n]+$');
final RegExp _quoteMark = RegExp(r'^> ?');
final RegExp _onlyQuotes = RegExp(r'^ *(?:>|>>>) *$');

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

/// Where a line of its own closes a block that a line above it opened.
typedef _OwnClose = ({String language, int code, int close});

/// Where [line] closes a block: at a mark that nothing follows but the mark of
/// the next one. -1 when it closes none.
int _closesAt(String line) {
  final at = line.indexOf(_fence);
  if (at == -1) return -1;
  final rest = line.substring(at + _fence.length);
  return !_something.hasMatch(rest) || _fenceOpen.hasMatch(rest) ? at : -1;
}

/// The blocks whose two marks each begin a line, by where they open.
Map<int, _OwnClose> _ownLineBlocks(String content) {
  final found = <int, _OwnClose>{};
  ({int line, int at})? next;
  var end = content.length;
  for (final line in content.split('\n').reversed) {
    final start = end - line.length;
    final language = _fenceOpen.firstMatch(line)?.group(1);
    if (language != null && next != null && next.at == 0) {
      found[start] = (language: language, code: end + 1, close: next.line);
    }
    final at = _closesAt(line);
    if (at != -1) next = (line: start, at: at);
    end = start - 1;
  }
  return found;
}

/// The fenced blocks of [content], in order, its marks read from left to
/// right. One that nothing closes is not a fence at all, so it never swallows
/// what follows it.
List<FenceSpan> fenceSpans(String content) =>
    content.contains(_fence) ? _FenceReader(content).read() : const [];

/// The next mark from [from] on that is neither escaped nor in inline code; -1
/// when there is none.
int _nextFence(String content, int from) {
  var at = from;
  while ((at = content.indexOf('`', at)) != -1) {
    if (_isEscaped(content, at)) {
      at++;
    } else if (content.startsWith(_fence, at)) {
      return at;
    } else {
      at += _codeSpanLength(content, at) ?? 1;
    }
  }
  return -1;
}

class _FenceReader {
  _FenceReader(this._content);

  final String _content;
  late final _ownLines = _ownLineBlocks(_content);
  late final _emphasis = _Emphasis(_content);
  late final _lastBars = _content.lastIndexOf('||');

  /// A block whose spoiler is still closed would be drawn in the open.
  bool _inSpoiler = false;

  /// How far the spoiler marks are counted.
  int _counted = 0;

  /// Where the text after the last block begins.
  int _textFrom = 0;

  List<FenceSpan> read() {
    final spans = <FenceSpan>[];
    var at = 0;
    while ((at = _nextFence(_content, at)) != -1) {
      final own = _ownLines[at];
      final step = own == null
          ? _between(at)
          : (next: at, found: _ownSpan(_content, at, own));
      if (step == null) break;
      at = step.next;
      if (step.found case final found?) {
        spans.add(found);
        at = _textFrom = _counted = found.end;
        _inSpoiler = false;
      }
    }
    return spans;
  }

  /// The block that opens at [at] among other words, if it is one, and where to
  /// read on. Null when no mark follows.
  ({int next, FenceSpan? found})? _between(int at) {
    final close = _content.indexOf(_fence, at + _fence.length);
    if (close == -1) return null;
    if (_ownLines.containsKey(close) && _isInPassing(_content, at)) {
      return (next: at + _fence.length, found: null);
    }
    final end = close + _fence.length;
    final comesApart =
        _isInSpoiler(at, end) || _emphasis.isAround(at, end, from: _textFrom);
    return (
      next: end,
      found: comesApart ? null : _inlineSpan(_content, _textFrom, at, close),
    );
  }

  bool _isInSpoiler(int at, int end) {
    if ('||'.allMatches(_content.substring(_counted, at)).length.isOdd) {
      _inSpoiler = !_inSpoiler;
    }
    _counted = end;
    return _inSpoiler && _lastBars >= end;
  }
}

CodeBlock _block(String language, String code) =>
    CodeBlock(language.isEmpty ? null : language, withoutTokens(code));

FenceSpan _ownSpan(String content, int start, _OwnClose own) => (
  start: start,
  end: own.close + _fence.length,
  block: _block(
    own.language,
    own.close == own.code ? '' : content.substring(own.code, own.close - 1),
  ),
);

/// Whether the mark at [at] stands between the words of a line and so may only
/// be spoken of.
bool _isInPassing(String content, int at) {
  if (at == 0 || content[at - 1] == '\n') return false;
  final end = content.indexOf('\n', at);
  return !_fenceOpen.hasMatch(
    content.substring(at, end == -1 ? content.length : end),
  );
}

/// Where the marks for bold and struck through words are, a line at a time.
class _Emphasis {
  _Emphasis(this._content);

  final String _content;
  int _start = 0;
  int _end = -1;
  List<List<int>> _marks = const [];

  /// Whether the block from [at] to [end] stands on one line in words that are
  /// bold or struck through, which would come apart around it. The words begin
  /// after [from].
  bool isAround(int at, int end, {required int from}) {
    if (at < _start || at >= _end) _read(at);
    if (end > _end) return false;
    return _marks.any((marks) {
      final open = _countBefore(marks, at) - _countBefore(marks, from);
      return open.isOdd && marks.last >= end;
    });
  }

  static int _countBefore(List<int> marks, int place) {
    var (low, high) = (0, marks.length);
    while (low < high) {
      final middle = (low + high) >> 1;
      if (marks[middle] < place) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }

  void _read(int at) {
    _start = at == 0 ? 0 : _content.lastIndexOf('\n', at - 1) + 1;
    final end = _content.indexOf('\n', at);
    _end = end == -1 ? _content.length : end;
    final line = _content.substring(_start, _end);
    _marks = [
      for (final mark in const ['**', '~~'])
        [for (final match in mark.allMatches(line)) _start + match.start],
    ];
  }
}

/// The block between the marks at [at] and [close], after the text from [from].
FenceSpan? _inlineSpan(String content, int from, int at, int close) {
  final inside = content.substring(at + _fence.length, close);
  if (!_something.hasMatch(inside)) return null;
  final language = _language.firstMatch(inside);
  final rest = language == null ? inside : inside.substring(language.end);
  final code = rest.replaceAll(_lineEnds, '');
  final before = content.substring(from, at);
  final line = before.substring(before.lastIndexOf('\n') + 1);
  final isQuoted = _onlyQuotes.hasMatch(line);
  return (
    start: isQuoted ? at - line.length : at,
    end: close + _fence.length,
    block: _block(
      language?.group(1) ?? '',
      isQuoted
          ? [
              for (final line in code.split('\n'))
                line.replaceFirst(_quoteMark, ''),
            ].join('\n')
          : code,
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
