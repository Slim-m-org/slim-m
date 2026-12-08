// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Merging a transcript's consecutive segments into paragraphs.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/widgets/transcript_blocks.dart';

api.TranscriptLine _line(
  int seq,
  String text, {
  String speaker = 'a',
  required int at,
  int? lasts,
}) => api.TranscriptLine(
  seq: seq,
  speakerId: speaker,
  at: at,
  endAt: at + (lasts ?? 1000),
  text: text,
);

List<List<int>> _seqs(List<api.TranscriptLine> lines) => [
  for (final b in mergeTranscriptLines(lines))
    [for (final s in b.segments) s.seq],
];

void main() {
  test('a short pause from the same speaker joins one paragraph', () {
    final blocks = mergeTranscriptLines([
      _line(1, 'we went to the shop', at: 0),
      _line(2, 'and then came back', at: 2000),
    ]);
    expect(blocks, hasLength(1));
    expect(blocks.single.text, 'we went to the shop and then came back');
    expect(blocks.single.seq, 1);
  });

  test('a longer pause or another speaker starts a new block', () {
    expect(
      _seqs([
        _line(1, 'we went to the shop', at: 0),
        _line(2, 'and then came back', at: 9000),
        _line(3, 'right on time then', speaker: 'b', at: 10000),
        _line(4, 'it was nice too', at: 11500),
      ]),
      [
        [1],
        [2],
        [3],
        [4],
      ],
    );
  });

  test('one-word fragments fold into their neighbours across a pause', () {
    expect(
      _seqs([
        _line(1, 'that was a long day', at: 0),
        _line(2, 'Oh.', at: 4500),
        _line(3, 'That.', at: 8000),
        _line(4, 'I did not expect it at all', at: 10000),
      ]),
      [
        [1, 2, 3, 4],
      ],
    );
  });

  test('a monologue breaks at the character cap and at the time span', () {
    final long = 'word ' * 60;
    expect(
      _seqs([
        _line(1, long, at: 0),
        _line(2, long, at: 1500),
        _line(3, long, at: 3000),
      ]),
      [
        [1],
        [2],
        [3],
      ],
    );
    expect(
      _seqs([
        for (var i = 0; i < 20; i++)
          _line(i, 'a few words here', at: i * 2500, lasts: 1200),
      ]).length,
      greaterThan(1),
    );
  });

  test('a late segment from the same speaker extends the last paragraph', () {
    final lines = [
      _line(1, 'we went to the shop', at: 0),
      _line(2, 'and then came back', at: 2000),
    ];
    expect(_seqs(lines), [
      [1, 2],
    ]);
    lines.add(_line(3, 'it was closed anyway', at: 4200));
    expect(_seqs(lines), [
      [1, 2, 3],
    ]);
  });

  test('text is joined as sent, never rewritten', () {
    final block = mergeTranscriptLines([
      _line(1, 'Heavy sweating,', at: 0),
      _line(2, 'heavy sweating, no', at: 1500),
    ]).single;
    expect(block.text, 'Heavy sweating, heavy sweating, no');
  });
}
