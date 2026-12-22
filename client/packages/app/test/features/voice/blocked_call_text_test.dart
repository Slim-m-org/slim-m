// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a blocked member said or noted on a call stays out of the reader's
/// transcript, marks, caption chip and transcript search.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/blocks_controller.dart';
import 'package:slimm_app/src/features/voice/providers/call_mark_chip.dart';
import 'package:slimm_app/src/features/voice/providers/call_transcript.dart';
import 'package:slimm_app/src/features/voice/providers/call_transcript_marks.dart';
import 'package:slimm_app/src/features/voice/providers/transcript_search.dart';
import 'package:slimm_app/src/features/voice/providers/visible_transcript.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';
import '../../support/fake_sync.dart';

const _tokens = api.TokenPair(
  userId: 'me',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 4102444800000,
);

Map<String, Object?> _mark(String id, String author, int? lineSeq) => {
  'id': id,
  'transcript_id': 't1',
  'author_id': author,
  'at': 1,
  'line_seq': lineSeq,
  'kind': 'note',
  'text': 'note $id',
};

Map<String, Object?> _line(int seq, String speaker) => {
  'seq': seq,
  'speaker_id': speaker,
  'at': seq,
  'text': 'said by $speaker',
};

ProviderContainer _container(
  Stream<api.ServerEvent> events, {
  List<Map<String, Object?>>? lines,
  List<Map<String, Object?>>? marks,
}) {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
      liveEventsProvider.overrideWithValue(events),
      syncControllerProvider.overrideWith(NoopSyncController.new),
      mockApiOverride((request) async {
        final body = switch (request.url.path) {
          '/blocks' => ['bob'],
          '/voice/transcripts/t1/marks' => {
            'marks': marks ?? [_mark('m1', 'bob', 1), _mark('m2', 'ann', 2)],
          },
          '/voice/transcripts/t1' => {
            'id': 't1',
            'channel_id': 'vc',
            'started_at': 0,
            'ended_at': 9,
            'mode': 'always',
            'lines': lines ?? [_line(1, 'bob'), _line(2, 'ann')],
            'next_after_seq': null,
          },
          '/search/transcripts' => [
            for (final who in ['bob', 'ann'])
              {
                'transcript_id': 't1',
                'channel_id': 'vc',
                'seq': 1,
                'speaker_id': who,
                'at': 1,
                'text': 'ship $who',
                'highlight': '<mark>ship</mark> $who',
              },
          ],
          _ => <String>[],
        };
        return http.Response(
          jsonEncode(body),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(condition(), isTrue);
}

void main() {
  test('a blocked speaker\'s lines and notes are left out', () async {
    final container = _container(const Stream.empty());
    container
      ..listen(blocksProvider, (_, _) {})
      ..listen(visibleTranscriptLinesProvider('t1'), (_, _) {})
      ..listen(visibleTranscriptMarksProvider('t1'), (_, _) {});
    await _until(
      () =>
          container.read(blocksProvider).settled &&
          container.read(callTranscriptProvider('t1')).loaded &&
          container.read(transcriptMarksProvider('t1')).loaded,
    );

    final lines = container.read(visibleTranscriptLinesProvider('t1'));
    final marks = container.read(visibleTranscriptMarksProvider('t1')).marks;

    expect(lines.map((l) => l.speakerId), ['ann']);
    expect(marks.map((m) => m.id), ['m2']);
    expect(container.read(callTranscriptProvider('t1')).lines, hasLength(2));
  });

  test('a note on a blocked member\'s line moves to a visible line', () async {
    final container = _container(
      const Stream.empty(),
      lines: [_line(1, 'ann'), _line(2, 'bob'), _line(3, 'bob')],
      marks: [_mark('own', 'me', 3), _mark('top', 'me', 2)],
    );
    container
      ..listen(blocksProvider, (_, _) {})
      ..listen(visibleTranscriptMarksProvider('t1'), (_, _) {});
    await _until(
      () =>
          container.read(blocksProvider).settled &&
          container.read(callTranscriptProvider('t1')).loaded &&
          container.read(transcriptMarksProvider('t1')).loaded,
    );

    final marks = container.read(visibleTranscriptMarksProvider('t1')).marks;

    expect(marks.map((m) => (m.id, m.lineSeq)), [('own', 1), ('top', 1)]);
  });

  test('a note before any visible line moves to the first one', () async {
    final container = _container(
      const Stream.empty(),
      lines: [_line(1, 'bob'), _line(2, 'ann')],
      marks: [_mark('own', 'me', 1)],
    );
    container
      ..listen(blocksProvider, (_, _) {})
      ..listen(visibleTranscriptMarksProvider('t1'), (_, _) {});
    await _until(
      () =>
          container.read(blocksProvider).settled &&
          container.read(callTranscriptProvider('t1')).loaded &&
          container.read(transcriptMarksProvider('t1')).loaded,
    );

    final marks = container.read(visibleTranscriptMarksProvider('t1')).marks;

    expect(marks.map((m) => m.lineSeq), [2]);
  });

  test('a note event from a blocked member shows no chip', () async {
    final events = Stream<api.ServerEvent>.fromIterable(const [
      api.CallTranscriptMarkChanged(
        channelId: 'vc',
        transcriptId: 't1',
        markId: 'm1',
        mark: api.TranscriptMark(
          id: 'm1',
          transcriptId: 't1',
          authorId: 'bob',
          at: 1,
          kind: api.TranscriptMarkKind.note,
          text: 'hi',
        ),
      ),
      api.CallTranscriptMarkChanged(
        channelId: 'vc',
        transcriptId: 't1',
        markId: 'm2',
        mark: api.TranscriptMark(
          id: 'm2',
          transcriptId: 't1',
          authorId: 'ann',
          at: 2,
          kind: api.TranscriptMarkKind.note,
          text: 'hi',
        ),
      ),
    ]);
    final container = _container(events);
    container.listen(blocksProvider, (_, _) {});
    await _until(() => container.read(blocksProvider).settled);
    final authors = <String?>[];
    container.listen(
      callMarkChipProvider('vc'),
      (_, chip) => authors.add(chip?.authorId),
    );
    await _until(() => authors.isNotEmpty);

    expect(authors, ['ann']);
  });

  test('transcript search drops hits from a blocked speaker', () async {
    final container = _container(const Stream.empty());
    container.listen(blocksProvider, (_, _) {});
    await _until(() => container.read(blocksProvider).settled);

    final hits = await searchTranscriptHits(container.read, 'ship');

    expect(hits.map((h) => h.speakerId), ['ann']);
  });
}
