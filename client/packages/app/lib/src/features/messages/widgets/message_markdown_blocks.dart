// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Splitting an already-fence-free text run into structural markdown blocks:
/// headings, block quotes and lists. Each is recognised a whole line at a
/// time, since none of them can start except at the beginning of a line, and
/// this file has no opinion about inline formatting inside one: that is
/// layered on separately by whoever renders a block's text, so a heading or a
/// list item can still carry `**bold**` without this file knowing about it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../hidden_characters.dart';

sealed class MarkdownBlock {
  const MarkdownBlock();
}

class ParagraphBlock extends MarkdownBlock {
  const ParagraphBlock(this.text);
  final String text;
}

/// [level] is 1, 2 or 3 for `#`, `##`, `###`.
class HeadingBlock extends MarkdownBlock {
  const HeadingBlock(this.level, this.text);
  final int level;
  final String text;
}

/// `-#` lines: smaller and quieter text, as bots put below a message.
class SmallTextBlock extends MarkdownBlock {
  const SmallTextBlock(this.text);
  final String text;
}

class QuoteBlock extends MarkdownBlock {
  const QuoteBlock(this.text, [this.blocks]);
  final String text;

  /// What a `>>> ` quote holds, which may be headings and lists; null for a
  /// quote of running text.
  final List<MarkdownBlock>? blocks;
}

/// How many list levels render: depth 0, 1 and 2. The composer's Tab stops at
/// the same depth, so what it lets you type is what a message shows.
const int kMaxListDepth = 3;

/// One list item. [depth] runs 0 to [kMaxListDepth] - 1, two spaces of indent
/// per level. [ordered] is the item's own marker kind, since a bullet can nest
/// under a number (and the reverse) without ending the list it sits in.
class ListItem {
  const ListItem(
    this.depth,
    this.text, {
    this.ordered = false,
    this.number = 1,
    this.checked,
    this.line = -1,
  });
  final int depth;
  final String text;
  final bool ordered;

  /// The number as typed. Only the first of a list counts, the others follow it.
  final int number;

  /// Null for a plain item; a task item is ticked or not. Only parsed when notes ask for it.
  final bool? checked;

  /// The source line holding the item, so a ticked box can be written back.
  final int line;
}

/// A fenced code block, which only notes recognise; [text] is everything between the fences.
class FenceBlock extends MarkdownBlock {
  const FenceBlock(this.text);
  final String text;
}

class ListBlock extends MarkdownBlock {
  const ListBlock(this.ordered, this.items);
  final bool ordered;
  final List<ListItem> items;
}

final RegExp _fenceMark = RegExp(r'^\s*```');
final RegExp _task = RegExp(r'^\[([ xX])\][ \t]+(.*)$');
final RegExp _small = RegExp(r'^-#[ \t]+(.*)$');
final RegExp _heading = RegExp(r'^(#{1,3})[ \t]+(.*)$');

/// A quote needs a space after its mark, as on Discord, so `>:(` and `>word`
/// stay as typed. Quotes nest, and every mark goes in one match: the whole
/// chain is one quote box instead of a box with `>` signs in it.
final RegExp _quoteMarker = RegExp(r'^(?:>[ \t]?)*>[ \t](.*)$');

/// `>>> ` quotes everything from there to the end.
final RegExp _quoteRestMarker = RegExp(r'^>>>[ \t](.*)$');

/// A note is a markdown document, where the space is not needed.
final RegExp _noteQuoteMarker = RegExp(r'^(?:>[ \t]?)+(.*)$');

/// An empty line of a quote, which only continues one.
final RegExp _bareMarks = RegExp(r'^(?:>[ \t]?)+$');
final RegExp _bullet = RegExp(r'^( {0,5})[-*][ \t]+(.*)$');
// A phone number or `007.` opens no list, so it stays as it was typed.
final RegExp _ordered = RegExp(r'^( {0,5})(0|[1-9]\d{0,8})\.[ \t]+(.*)$');

int _depthOf(String indent) => (indent.length ~/ 2).clamp(0, kMaxListDepth - 1);

/// Splits [text] into the block elements above.
///
/// A run of lines with none of the leading markers becomes one
/// [ParagraphBlock]: a plain message with no markdown at all still becomes
/// exactly one block. Its blank lines are tidied by [tidyBlankLines].
///
/// With [notes], fenced code and `- [ ]` task items are recognised too: messages have their own fences and no tasks.
List<MarkdownBlock> splitMarkdownBlocks(String text, {bool notes = false}) {
  final splitter = _BlockSplitter(notes: notes);
  text.split('\n').forEach(splitter.addLine);
  return splitter.finish();
}

/// Most blank lines a paragraph or quote keeps in a row; a longer run only pushes the rest of the transcript away.
const kMaxBlankLineRun = 2;

/// [lines] with blank ones dropped from both ends and any longer run cut to
/// [kMaxBlankLineRun]. A line that draws nothing (spaces, zero-width or
/// braille blanks) counts as blank and becomes empty.
List<String> tidyBlankLines(List<String> lines) {
  final out = <String>[];
  var run = 0;
  for (final line in lines) {
    if (visibleText(line).isNotEmpty) {
      run = 0;
      out.add(line);
    } else if (out.isNotEmpty && ++run <= kMaxBlankLineRun) {
      out.add('');
    }
  }
  while (out.isNotEmpty && out.last.isEmpty) {
    out.removeLast();
  }
  return out;
}

class _BlockSplitter {
  _BlockSplitter({required this.notes});

  final bool notes;
  int _line = -1;
  List<String>? _fence;
  final List<MarkdownBlock> _blocks = [];
  final List<String> _paragraph = [];
  final List<String> _quote = [];
  final List<String> _smallText = [];
  final List<ListItem> _listItems = [];
  bool _listOrdered = false;
  bool _quotingRest = false;

  void addLine(String line) {
    _line++;
    if (_quotingRest) {
      // One box only, so a further mark inside it is dropped.
      return _quote.add(_quoteMarker.firstMatch(line)?.group(1) ?? line);
    }
    if (notes && _takeFence(line)) return;
    if (!notes && _takeSmallText(line)) return;
    _flushSmallText();
    if (_takeHeading(line) || _takeQuote(line)) return;
    _flushQuote();
    if (_takeListItem(line)) return;
    _flushList();
    _paragraph.add(line);
  }

  List<MarkdownBlock> finish() {
    _closeFence();
    _flushParagraph();
    _flushSmallText();
    _flushQuote();
    _flushList();
    return _blocks;
  }

  bool _takeFence(String line) {
    final open = _fence;
    if (open != null) {
      if (_fenceMark.hasMatch(line)) {
        _closeFence();
      } else {
        open.add(line);
      }
      return true;
    }
    if (!_fenceMark.hasMatch(line)) return false;
    _flushParagraph();
    _flushQuote();
    _flushList();
    _fence = [];
    return true;
  }

  void _closeFence() {
    final lines = _fence;
    if (lines == null) return;
    _blocks.add(FenceBlock(lines.join('\n')));
    _fence = null;
  }

  bool _takeHeading(String line) {
    final heading = _heading.firstMatch(line);
    if (heading == null) return false;
    _flushParagraph();
    _flushQuote();
    _flushList();
    _blocks.add(HeadingBlock(heading.group(1)!.length, heading.group(2)!));
    return true;
  }

  bool _takeSmallText(String line) {
    final match = _small.firstMatch(line);
    if (match == null) return false;
    _flushParagraph();
    _flushQuote();
    _flushList();
    _smallText.add(match.group(1)!);
    return true;
  }

  void _flushSmallText() {
    if (_smallText.isEmpty) return;
    _blocks.add(SmallTextBlock(tidyBlankLines(_smallText).join('\n')));
    _smallText.clear();
  }

  bool _takeQuote(String line) {
    final text = _quoted(line);
    if (text == null) return false;
    _flushParagraph();
    _flushList();
    _quote.add(text);
    return true;
  }

  /// What [line] puts into a quote, or null when it is none.
  String? _quoted(String line) {
    if (notes) return _noteQuoteMarker.firstMatch(line)?.group(1);
    if (_quoteRestMarker.firstMatch(line) case final rest?) {
      _quotingRest = true;
      return rest.group(1);
    }
    if (_quote.isNotEmpty && _bareMarks.hasMatch(line)) return '';
    return _quoteMarker.firstMatch(line)?.group(1);
  }

  bool _takeListItem(String line) {
    final bullet = _bullet.firstMatch(line);
    final ordered = _ordered.firstMatch(line);
    final item = ordered ?? bullet;
    if (item == null) return false;
    _flushParagraph();
    final isOrdered = ordered != null;
    final depth = _depthOf(item.group(1)!);
    // Only a change of marker at the top level starts a new list; a nested one belongs to its parent.
    if (_listItems.isNotEmpty && depth == 0 && _listOrdered != isOrdered) {
      _flushList();
    }
    if (_listItems.isEmpty) _listOrdered = isOrdered;
    final text = item.group(isOrdered ? 3 : 2)!;
    final task = notes && !isOrdered ? _task.firstMatch(text) : null;
    _listItems.add(
      ListItem(
        depth,
        task == null ? text : task.group(2)!,
        ordered: isOrdered,
        number: isOrdered ? int.parse(item.group(2)!) : 1,
        checked: task == null ? null : task.group(1) != ' ',
        line: _line,
      ),
    );
    return true;
  }

  void _flushParagraph() {
    if (_paragraph.isEmpty) return;
    final text = tidyBlankLines(_paragraph).join('\n');
    // A blank line between two other blocks lands here as an empty paragraph; drop it, not a real block.
    if (text.isNotEmpty) _blocks.add(ParagraphBlock(text));
    _paragraph.clear();
  }

  void _flushQuote() {
    if (_quote.isEmpty) return;
    final text = tidyBlankLines(_quote).join('\n');
    _blocks.add(
      QuoteBlock(text, _quotingRest ? splitMarkdownBlocks(text) : null),
    );
    _quote.clear();
  }

  void _flushList() {
    if (_listItems.isEmpty) return;
    _blocks.add(ListBlock(_listOrdered, List.of(_listItems)));
    _listItems.clear();
  }
}

/// A block quote: a left rule beside the quoted content, matching Discord's
/// own cue rather than inventing a new one.
class MarkdownQuote extends StatelessWidget {
  const MarkdownQuote({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      padding: const EdgeInsets.only(left: AppSpacing.s12),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: tokens.borderSubtle, width: 3)),
      ),
      child: child,
    );
  }
}

/// One rendered list, nested up to [kMaxListDepth] levels. [children] is
/// already-built inline text per item, matching [items] one for one; this
/// widget only lays markers and indentation around what it is handed.
class MarkdownList extends StatelessWidget {
  const MarkdownList({
    super.key,
    required this.items,
    required this.children,
    this.style = AppText.body,
  });

  final List<ListItem> items;
  final List<Widget> children;

  /// What [children] are written in, so a marker stands on their line.
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final markers = _markersFor(items);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < items.length; i++)
          Padding(
            padding: EdgeInsets.only(
              left: items[i].depth * AppSpacing.s16,
              bottom: i == items.length - 1 ? 0 : AppSpacing.s4,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  constraints: const BoxConstraints(minWidth: AppSpacing.s20),
                  padding: const EdgeInsets.only(right: AppSpacing.s4),
                  child: Text(
                    markers[i],
                    style: style.copyWith(color: tokens.textSecondary),
                  ),
                ),
                Expanded(child: children[i]),
              ],
            ),
          ),
      ],
    );
  }
}

/// One marker per item: a bullet glyph per depth, or a number that counts on
/// from the first one typed, and starts again whenever a shallower item
/// intervenes, the way a nested sub-list counts.
List<String> _markersFor(List<ListItem> items) {
  const bullets = ['•', '–', '◦'];
  final counts = List<int?>.filled(kMaxListDepth, null);
  return [
    for (final item in items)
      () {
        counts.fillRange(item.depth + 1, kMaxListDepth, null);
        final last = counts[item.depth];
        final number = last == null ? item.number : last + 1;
        counts[item.depth] = item.ordered ? number : null;
        return item.ordered ? '$number.' : bullets[item.depth];
      }(),
  ];
}
