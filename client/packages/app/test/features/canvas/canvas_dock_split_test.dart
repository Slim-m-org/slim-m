// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Decision 0148 on the real pane: above phone width the call pill holds only the call, the tools are a vertical card at
/// the left edge, and undo, redo, the overflow and the canvas toggle live in the header (a corner card where there is no header).
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_bar.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_fullscreen.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_pane_overlays.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_card.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tools_row.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_call_controls.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_rtc/rtc.dart';

import '../voice/voice_controller_harness.dart';
import 'canvas_pane_harness.dart';

const _call = VoiceState(channelId: 'c1', state: VoiceSessionState.connected);

Future<void> _pump(
  WidgetTester tester,
  Size size, {
  bool call = true,
  bool fullscreen = false,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = CanvasPaneFixture();
  final container = fixture.container(
    extraOverrides: [
      if (call)
        voiceControllerProvider.overrideWith(
          (ref) => FixedVoiceController(ref, _call),
        ),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  if (fullscreen) {
    container.read(canvasFullscreenProvider.notifier).state = 'c1';
  }
  await pumpCanvasPane(tester, container, tool: null);
}

Finder _label(String label) => find.bySemanticsLabel(RegExp('^$label'));

Finder get _pill => find.descendant(
  of: find.byKey(canvasCallDockKey),
  matching: find.bySubtype<FloatingDockCard>(),
);

void main() {
  for (final size in const [Size(1280, 800), Size(1920, 1080)]) {
    group('at ${size.width.toInt()}x${size.height.toInt()}', () {
      testWidgets('a call alone has no tool card and a pill of call controls', (
        tester,
      ) async {
        await _pump(tester, size);
        final pill = tester.getRect(_pill);

        expect(find.bySubtype<CanvasToolCard>(), findsOneWidget);
        expect(find.bySubtype<CallControls>(), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(canvasCallDockKey),
            matching: find.bySubtype<CanvasToolsRow>(),
          ),
          findsNothing,
          reason: 'no canvas tool or edit control is in the pill',
        );
        for (final label in ['Pan', 'Pen', 'Eraser', 'Undo', 'Redo']) {
          expect(
            pill.contains(tester.getCenter(_label(label).first)),
            isFalse,
            reason: label,
          );
        }
        expect(_label('More canvas actions'), findsOneWidget);
        expect(_label('Leave call'), findsOneWidget);
        expect(pill.height, lessThan(60), reason: 'one row');
        expect(pill.center.dx, closeTo(size.width / 2, 1));
      });

      testWidgets('the tools are a vertical card on the left edge, clear of '
          'the header, the chips and the pill', (tester) async {
        await _pump(tester, size);
        final card = tester.getRect(find.byKey(canvasToolCardKey));
        final pan = tester.getCenter(_label('Pan').first);
        final eraser = tester.getCenter(_label('Eraser').first);

        expect(card.left, AppSpacing.s12);
        expect(eraser.dy, greaterThan(pan.dy), reason: 'a column');
        expect((eraser.dx - pan.dx).abs(), lessThan(1));
        expect(
          card.top,
          greaterThanOrEqualTo(
            AppSizes.headerBar + canvasToolCardTopClear - AppSizes.headerBar,
          ),
        );
        expect(card.overlaps(tester.getRect(_pill)), isFalse);
        expect(card.bottom, lessThan(tester.getRect(_pill).top));
        final bar = tester.getRect(find.bySubtype<CanvasBar>());
        expect(card.top, greaterThan(bar.bottom));
      });

      testWidgets('undo, redo, the overflow and one canvas toggle are in the '
          'header', (tester) async {
        await _pump(tester, size);
        final bar = tester.getRect(find.bySubtype<CanvasBar>());

        for (final label in [
          'Undo',
          'Redo',
          'More canvas actions',
          'Close canvas',
        ]) {
          expect(_label(label), findsOneWidget, reason: label);
          expect(
            bar.contains(tester.getCenter(_label(label).first)),
            isTrue,
            reason: '$label is in the header',
          );
        }
        expect(
          find.bySemanticsLabel(RegExp(r'^More$')).evaluate().length,
          lessThanOrEqualTo(1),
          reason: 'the pill has the one More; the canvas overflow is the other',
        );
      });

      testWidgets('a canvas with no call has the card and header actions, no '
          'bottom pill', (tester) async {
        await _pump(tester, size, call: false);

        expect(find.bySubtype<CanvasToolCard>(), findsOneWidget);
        expect(_label('Undo'), findsOneWidget);
        expect(_pill, findsNothing);
        expect(find.bySubtype<CallControls>(), findsNothing);
      });

      testWidgets('fullscreen keeps the card and floats the header actions at '
          'the top right, with the way out', (tester) async {
        await _pump(tester, size, fullscreen: true);

        expect(find.bySubtype<CanvasBar>(), findsNothing);
        expect(find.bySubtype<CanvasToolCard>(), findsOneWidget);
        for (final label in ['Undo', 'Redo', 'More canvas actions']) {
          final at = tester.getCenter(_label(label).first);
          expect(at.dx, greaterThan(size.width / 2), reason: label);
          expect(at.dy, lessThan(60), reason: label);
        }
        expect(_label('Close canvas'), findsNothing);
        expect(find.byTooltip('Exit fullscreen'), findsOneWidget);
      });
    });
  }

  testWidgets(
    'a short window floats the header actions in a corner card, no header '
    'row',
    (tester) async {
      await _pump(tester, const Size(1000, 420));

      expect(find.bySubtype<CanvasBar>(), findsNothing);
      expect(_label('Undo'), findsOneWidget);
      expect(_label('Close canvas'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the tool card stays inside a window too short to hold it', (
    tester,
  ) async {
    await _pump(tester, const Size(1000, 420));

    final card = tester.getRect(find.bySubtype<CanvasToolCardOverlay>());
    expect(card.bottom, lessThanOrEqualTo(420));
    expect(tester.takeException(), isNull);
  });
}
