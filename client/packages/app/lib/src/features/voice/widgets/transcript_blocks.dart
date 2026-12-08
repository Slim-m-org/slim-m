// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Folds a transcript's consecutive segments from one speaker into paragraphs
/// at render time; the stored lines, their seq order and search are untouched.
library;

import 'package:slimm_api/api.dart' as api;

/// A pause up to this long keeps a speaker's next segment in the same paragraph.
const transcriptMergeGap = Duration(milliseconds: 2500);

/// A one-word fragment ("Oh.") joins its neighbour across a longer pause.
const transcriptFragmentGap = Duration(seconds: 6);

/// A paragraph stops growing at this many characters.
const transcriptBlockMaxChars = 400;

/// A paragraph stops growing once it spans this long.
const transcriptBlockMaxSpan = Duration(seconds: 30);

class TranscriptBlock {
  const TranscriptBlock(this.segments);

  TranscriptBlock.single(api.TranscriptLine line) : segments = [line];

  /// The original lines in seq order, never empty.
  final List<api.TranscriptLine> segments;

  api.TranscriptLine get first => segments.first;
  int get seq => first.seq;
  String get speakerId => first.speakerId;
  int get at => first.at;
  int get end => segments.last.endAt ?? segments.last.at;
  String get text => segments.map((s) => s.text).join(' ');

  bool contains(int seq) => segments.any((s) => s.seq == seq);
}

bool _isFragment(api.TranscriptLine line) =>
    line.text.trim().split(RegExp(r'\s+')).length <= 1;

bool _joins(TranscriptBlock block, api.TranscriptLine next) {
  final last = block.segments.last;
  if (last.speakerId != next.speakerId) return false;
  final gap = next.at - (last.endAt ?? last.at);
  final limit = _isFragment(last) || _isFragment(next)
      ? transcriptFragmentGap
      : transcriptMergeGap;
  if (gap >= limit.inMilliseconds) return false;
  return block.text.length + next.text.length < transcriptBlockMaxChars &&
      (next.endAt ?? next.at) - block.at <
          transcriptBlockMaxSpan.inMilliseconds;
}

List<TranscriptBlock> mergeTranscriptLines(List<api.TranscriptLine> lines) {
  final blocks = <List<api.TranscriptLine>>[];
  for (final line in lines) {
    if (blocks.isNotEmpty && _joins(TranscriptBlock(blocks.last), line)) {
      blocks.last.add(line);
    } else {
      blocks.add([line]);
    }
  }
  return [for (final b in blocks) TranscriptBlock(b)];
}
