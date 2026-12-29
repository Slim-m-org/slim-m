// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Consecutive transcript lines by one speaker read as one group: a single
/// avatar, name and time, then the lines, like chat messages.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/user_profiles.dart';
import 'package:slimm_app/src/features/members/widgets/user_avatar.dart';
import 'package:slimm_app/src/features/settings/providers/display_density.dart';
import 'package:slimm_app/src/features/voice/providers/call_transcript.dart';
import 'package:slimm_app/src/features/voice/providers/call_transcript_marks.dart';
import 'package:slimm_app/src/features/voice/widgets/live_transcript_view.dart';
import 'package:slimm_app/src/features/voice/widgets/transcript_blocks.dart';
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

class _GroupSpacing extends GroupSpacingController {
  _GroupSpacing(super.ref, int spacing) {
    state = spacing;
  }
}

Future<void> _pump(
  WidgetTester tester, {
  Widget body = const LiveTranscriptView(transcriptId: 't1'),
  int groupSpacing = 0,
}) async {
  tester.view.physicalSize = const Size(900, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      callTranscriptProvider.overrideWith(_Lines.new),
      transcriptMarksProvider.overrideWith(_Marks.new),
      userProfileProvider.overrideWith((ref, id) async => null),
      sessionProvider.overrideWithValue(api.SessionStore()),
      groupSpacingControllerProvider.overrideWith(
        (ref) => _GroupSpacing(ref, groupSpacing),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: body),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

Finder _inLine(int seq, Finder what) =>
    find.descendant(of: find.byKey(transcriptLineKey(seq)), matching: what);

Finder _avatar(int seq) =>
    _inLine(seq, find.byWidgetPredicate((w) => w is UserAvatar));

final _band = find.byWidgetPredicate(
  (w) =>
      w is DecoratedBox &&
      w.decoration is BoxDecoration &&
      (w.decoration as BoxDecoration).color == AppTokens.light.accentSoft,
);

/// The first four lines as rows, [highlighted] lit as a jump leaves it.
Widget _rows(int highlighted) => Column(
  children: [
    for (final (i, line) in _lines.take(4).indexed)
      TranscriptLineRow(
        block: TranscriptBlock.single(line),
        highlighted: line.seq == highlighted,
        grouped: transcriptLineGroups(
          i == 0 ? null : TranscriptBlock.single(_lines[i - 1]),
          TranscriptBlock.single(line),
        ),
      ),
  ],
);

void main() {
  testWidgets('same-speaker lines share one header; a new speaker or a gap '
      'starts another', (tester) async {
    await _pump(tester);

    bool hasHeader(int seq) =>
        _inLine(seq, find.text('Deleted user')).evaluate().isNotEmpty;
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

    final head = tester.getTopLeft(_inLine(1, find.text('Deleted user')));
    final body = tester.getTopLeft(find.text('said 2'));
    expect(body.dx, head.dx);
    final chip = find.byKey(transcriptMarkChipKey('m1'));
    expect(chip, findsOneWidget);
    expect(
      tester.getTopLeft(chip).dy - tester.getBottomLeft(find.text('said 2')).dy,
      AppSpacing.s4,
      reason: 'a mark sits clear of the line it marks',
    );
    expect(
      tester.getTopLeft(chip).dy,
      lessThan(tester.getTopLeft(find.text('said 3')).dy),
    );
  });

  testWidgets('group spacing adds to the gap above a new speaker only', (
    tester,
  ) async {
    await _pump(tester, groupSpacing: 16);

    expect(
      tester.getTopLeft(_avatar(4)).dy -
          tester.getBottomLeft(find.text('said 3')).dy,
      AppDensity.normal.rowGap + 16,
    );
    expect(
      tester.getTopLeft(find.text('said 2')).dy -
          tester.getBottomLeft(find.text('said 1')).dy,
      AppDensity.normal.groupedRowGap,
    );
  });

  for (final (seq, what) in [(1, 'a group head'), (2, 'a grouped line')]) {
    testWidgets('a jump highlight frames $what evenly and covers no '
        'neighbour', (tester) async {
      await _pump(tester, body: _rows(seq));

      expect(_band, findsOneWidget);
      final band = tester.getRect(_band);
      final top = seq == 1
          ? tester.getTopLeft(_avatar(1)).dy
          : tester.getTopLeft(find.text('said $seq')).dy;
      final bottom = tester.getBottomLeft(find.text('said $seq')).dy;
      expect(top - band.top, greaterThan(0));
      expect(band.bottom - bottom, top - band.top, reason: 'even above/below');
      if (seq > 1) {
        final above = tester.getBottomLeft(find.text('said ${seq - 1}')).dy;
        expect(band.top, greaterThanOrEqualTo(above));
      }
      final below = tester.getTopLeft(find.text('said ${seq + 1}')).dy;
      expect(band.bottom, lessThanOrEqualTo(below));
    });
  }

  testWidgets('every line is announced once, with its speaker and time', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(tester);

    for (final seq in [1, 2, 4]) {
      expect(
        find.bySemanticsLabel(RegExp('^Deleted user, .*: said $seq\$')),
        findsOneWidget,
      );
    }
    expect(find.bySemanticsLabel('Deleted user'), findsNothing);
    handle.dispose();
  });

  testWidgets(
    'a merged paragraph is one row with each segment in its tooltip',
    (tester) async {
      const block = TranscriptBlock([
        api.TranscriptLine(seq: 1, speakerId: 'pp', at: 0, text: 'we went out'),
        api.TranscriptLine(
          seq: 2,
          speakerId: 'pp',
          at: 2000,
          text: 'and came back',
        ),
      ]);
      await _pump(
        tester,
        body: const TranscriptLineRow(block: block, highlighted: false),
      );

      expect(find.text('we went out and came back'), findsOneWidget);
      expect(find.text('Deleted user'), findsOneWidget);
      expect(find.byKey(transcriptLineKey(2)), findsNothing);
      expect(
        find.byTooltip(RegExp('we went out\\n.*and came back')),
        findsOneWidget,
      );
    },
  );
}
