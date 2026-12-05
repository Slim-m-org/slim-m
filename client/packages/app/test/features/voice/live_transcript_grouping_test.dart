// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Consecutive transcript lines by one speaker read as one group: a single
/// avatar, name and time, then the lines, like chat messages.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/voice/providers/call_transcript.dart';
import 'package:slimm_app/src/features/voice/providers/call_transcript_marks.dart';
import 'package:slimm_app/src/features/voice/widgets/live_transcript_view.dart';
import 'package:slimm_app/src/features/voice/widgets/transcript_line_row.dart';
import 'package:slimm_app/src/features/voice/widgets/transcript_mark_chips.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

api.TranscriptLine _line(int seq, String speaker, int atSeconds) =>
    api.TranscriptLine(
      seq: seq,
      speakerId: speaker,
      at: atSeconds * 1000,
      text: 'said $seq',
    );

final _lines = [
  _line(1, 'pp', 0),
  _line(2, 'pp', 5),
  _line(3, 'pp', 9),
  _line(4, 'nick', 12),
  _line(5, 'pp', 15),
  _line(6, 'pp', 200),
];

class _Lines extends CallTranscriptController {
  @override
  CallTranscriptModel build(String arg) {
    transcriptId = arg;
    return CallTranscriptModel(lines: _lines, loaded: true, ongoing: true);
  }
}

class _Marks extends TranscriptMarksController {
  @override
  TranscriptMarksModel build(String arg) {
    transcriptId = arg;
    return const TranscriptMarksModel(
      marks: [
        api.TranscriptMark(
          id: 'm1',
          transcriptId: 't1',
          authorId: 'nick',
          at: 6000,
          kind: api.TranscriptMarkKind.mark,
          lineSeq: 2,
        ),
      ],
      loaded: true,
    );
  }
}

Future<void> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      callTranscriptProvider.overrideWith(_Lines.new),
      transcriptMarksProvider.overrideWith(_Marks.new),
      userProfileProvider.overrideWith((ref, id) async => null),
      sessionProvider.overrideWithValue(api.SessionStore()),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(body: LiveTranscriptView(transcriptId: 't1')),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

Finder _inLine(int seq, Finder what) =>
    find.descendant(of: find.byKey(transcriptLineKey(seq)), matching: what);

void main() {
  testWidgets('same-speaker lines share one header; a new speaker or a gap '
      'starts another', (tester) async {
    await _pump(tester);

    bool hasHeader(int seq) =>
        _inLine(seq, find.text('Someone')).evaluate().isNotEmpty;
    expect(
      [for (var s = 1; s <= 6; s++) hasHeader(s)],
      [true, false, false, true, true, true],
    );
    for (var s = 1; s <= 6; s++) {
      expect(find.text('said $s'), findsOneWidget);
    }
  });

  testWidgets('a grouped line keeps its text under the name and its mark', (
    tester,
  ) async {
    await _pump(tester);

    final head = tester.getTopLeft(_inLine(1, find.text('Someone')));
    final body = tester.getTopLeft(find.text('said 2'));
    expect(body.dx, head.dx);
    final chip = find.byKey(transcriptMarkChipKey('m1'));
    expect(chip, findsOneWidget);
    expect(
      tester.getTopLeft(chip).dy,
      greaterThan(tester.getBottomLeft(find.text('said 2')).dy - 1),
    );
    expect(
      tester.getTopLeft(chip).dy,
      lessThan(tester.getTopLeft(find.text('said 3')).dy),
    );
  });

  testWidgets('a grouped line is still announced with its speaker', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);

    expect(
      find.bySemanticsLabel(RegExp('^Someone, .*: said 2\$')),
      findsOneWidget,
    );
    handle.dispose();
  });
}
