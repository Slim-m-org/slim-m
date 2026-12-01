// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas with a call (decision 0148): the drawing tools are a card at the left edge, undo, redo, the overflow and
/// close are in the header, and the pill holds only the primary call controls plus More.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/armed_stamp.dart';
import 'package:slimm_app/src/features/channels/providers/channel_permissions.dart';
import 'package:slimm_app/src/features/voice/providers/live_call_transcript.dart';
import 'package:slimm_app/src/features/voice/providers/voice_flags.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_button.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_call_dock.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_card.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/canvas_call_dock_fixtures.dart';

const _voice = VoiceFlags(state: VoiceSessionState.connected, channelId: 'c1');

Future<void> _pump(
  WidgetTester tester,
  double window, {
  bool toolsHidden = false,
}) async {
  tester.view.physicalSize = Size(window, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final compact = window < 600;
  await pumpCanvasCallDock(
    tester,
    withCall: true,
    callVoice: _voice,
    canvas: buildCanvasDockData(canUndo: true, toolsHidden: toolsHidden),
    width: compact ? window - 24 : window,
    touch: compact,
    compact: compact,
    overrides: [
      canvasStampsSupportedProvider.overrideWithValue(false),
      myChannelPermissionsProvider('c1').overrideWithValue(
        Perm.connect |
            Perm.speak |
            Perm.useSoundboard |
            Perm.viewChannel |
            Perm.viewTranscripts,
      ),
      liveCallTranscriptIdProvider('c1').overrideWithValue('t1'),
    ],
  );
  await tester.pump();
}

Rect _label(WidgetTester tester, String label) =>
    tester.getRect(find.bySemanticsLabel(RegExp('^$label\$')).first);

void main() {
  for (final window in [1280.0, 1024.0, 800.0, 640.0]) {
    testWidgets('at $window the tools are a card at the left edge, undo is in '
        'the header and the pill holds the call alone', (tester) async {
      await _pump(tester, window);
      expect(tester.takeException(), isNull);
      final pill = tester.getRect(
        find.descendant(
          of: find.bySubtype<CanvasCallDock>(),
          matching: find.bySubtype<FloatingDockCard>(),
        ),
      );
      final toolCard = tester.getRect(find.byKey(canvasToolCardKey));
      final leave = _label(tester, 'Leave call');
      expect(toolCard.left, AppSpacing.s12);
      for (final tool in ['Pan', 'Pen', 'Note', 'Shape', 'Eraser']) {
        expect(
          toolCard.contains(_label(tester, tool).center),
          isTrue,
          reason: tool,
        );
        expect(
          pill.contains(_label(tester, tool).center),
          isFalse,
          reason: tool,
        );
      }
      for (final edit in [
        'Undo',
        'Redo',
        'More canvas actions',
        'Close canvas',
      ]) {
        expect(
          _label(tester, edit).bottom,
          lessThan(toolCard.top),
          reason: edit,
        );
      }
      expect(find.bySemanticsLabel('Close canvas'), findsOneWidget);
      expect(find.bySemanticsLabel('More canvas actions'), findsOneWidget);
      expect(toolCard.overlaps(pill), isFalse);
      expect(leave.right, lessThanOrEqualTo(pill.right));
      expect(pill.right, lessThanOrEqualTo(window));
      expect(pill.left, greaterThanOrEqualTo(0));
      final more = _label(tester, 'More');
      expect(more.left, greaterThan(_label(tester, 'Share a screen').right));
      expect(more.right, lessThanOrEqualTo(leave.left));
      for (final label in ['Soundboard', 'Captions', 'Mark this moment']) {
        expect(find.bySemanticsLabel(RegExp('^$label')), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    });
  }

  testWidgets(
    'folding the tools away leaves the call group alone in the card',
    (tester) async {
      await _pump(tester, 640, toolsHidden: true);
      expect(find.bySemanticsLabel(RegExp('^Pen')), findsNothing);
      expect(_label(tester, 'More').right, lessThanOrEqualTo(640));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    },
  );

  testWidgets('at phone width nothing in the call card clips', (tester) async {
    await _pump(tester, 390);
    expect(tester.takeException(), isNull);
    for (final e in find.bySubtype<CallDockButton>().evaluate()) {
      final r = tester.getRect(find.byElementPredicate((x) => x == e));
      expect(r.left, greaterThanOrEqualTo(0));
      expect(r.right, lessThanOrEqualTo(390));
    }
    expect(_label(tester, 'More').bottom, lessThanOrEqualTo(900));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });
}
