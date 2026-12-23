// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Fullscreen: what the canvas drops, what it deliberately keeps, and the
/// three ways back out.
///
/// Driven through the whole [CanvasPane] rather than [CanvasPaneBody] alone,
/// because the two halves that could most easily be wired wrong are the ones
/// only the real pane owns: the provider the shell reads to hide the rail,
/// and the tool swap that keeps a one-finger drag from drawing in a mode
/// whose whole point is looking rather than drawing.
///
/// Every claim about the surface reclaiming the identity strip's space is
/// read off the real, laid-out `RenderBox` through `support/geometry.dart`,
/// never off whether a widget is in the tree: a bar that unmounted while
/// something else took its place would pass a presence check and fail a
/// person looking at the screen.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_bar.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_fullscreen.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'package:slimm_app/src/features/voice/providers/call_arrivals.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../support/fake_voice.dart';
import '../voice/voice_controller_harness.dart';
import 'canvas_pane_harness.dart';
import '../../support/geometry.dart';

/// The identity strip's own fixed height, the space fullscreen hands back.
const _barHeight = AppSizes.headerBar;

Future<void> _enterFullscreen(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More canvas actions'));
  await tester.pump();
  await tester.tap(find.text('Enter fullscreen'));
  await tester.pumpAndSettle();
}

/// Fullscreen tucks the dock behind a handle; this brings it back.
Future<void> _revealDock(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Show controls'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the surface takes the identity strip\'s own height back, measured '
      'rather than inferred from the bar having unmounted', (tester) async {
    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container);

    final before = tester.getRect(find.byType(CanvasSurface));
    expect(find.byType(CanvasBar), findsOneWidget);
    expectEdgeGap(
      tester,
      find.byType(CanvasSurface),
      GeometryEdge.top,
      _barHeight,
    );

    await _enterFullscreen(tester);

    expect(find.byType(CanvasBar), findsNothing);
    expectEdgeGap(tester, find.byType(CanvasSurface), GeometryEdge.top, 0);
    // The strip's height, not merely "some more": a change that dropped the bar and left a gap where it was would pass the assertion above and fail this one.
    final after = tester.getRect(find.byType(CanvasSurface));
    expect(after.height - before.height, closeTo(_barHeight, 0.5));
  });

  testWidgets(
    'entering disarms the pen, and leaving hands back the tool that was '
    'actually in use rather than the default',
    (tester) async {
      final fixture = CanvasPaneFixture();
      final container = fixture.container();
      addTearDown(container.dispose);
      addTearDown(fixture.events.close);
      await pumpCanvasPane(tester, container);

      // A tool that is neither the pen nor the one fullscreen forces, so a fix that merely restored the default would pass nothing here.
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CanvasSurface>(find.byType(CanvasSurface)).tool,
        CanvasTool.note,
      );

      await _enterFullscreen(tester);

      expect(
        tester.widget<CanvasSurface>(find.byType(CanvasSurface)).tool,
        CanvasTool.pan,
        reason: 'a one-finger drag would otherwise still place a note',
      );

      await _revealDock(tester);
      await tester.tap(find.bySemanticsLabel('Exit fullscreen'));
      await tester.pumpAndSettle();

      expect(
        tester.widget<CanvasSurface>(find.byType(CanvasSurface)).tool,
        CanvasTool.note,
      );
    },
  );

  testWidgets('the dock keeps its tools in fullscreen, and the way back takes '
      'the close button\'s place', (tester) async {
    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container);

    expect(find.bySemanticsLabel('Pen'), findsOneWidget);
    expect(find.bySemanticsLabel('Exit fullscreen'), findsNothing);

    await _enterFullscreen(tester);
    await _revealDock(tester);

    for (final kept in const ['Pen', 'Note', 'Eraser', 'Undo']) {
      expect(
        find.bySemanticsLabel(kept).hitTestable(),
        findsOneWidget,
        reason: '$kept is a canvas control fullscreen must not take away',
      );
    }
    expect(find.bySemanticsLabel('Close canvas'), findsNothing);
    expect(find.bySemanticsLabel('Exit fullscreen'), findsOneWidget);
  });

  testWidgets('Escape leaves fullscreen, and is not bound outside it', (
    tester,
  ) async {
    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container);

    // Bound only while there is something to escape from, so Escape keeps reaching whatever else would have handled it.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(container.read(canvasFullscreenProvider), isNull);
    expect(find.byType(CanvasBar), findsOneWidget);

    await _enterFullscreen(tester);
    expect(container.read(canvasFullscreenProvider), 'c1');

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(container.read(canvasFullscreenProvider), isNull);
    expect(find.byType(CanvasBar), findsOneWidget);
  });

  testWidgets('the way back carries a real accessible name, dumped rather '
      'than assumed from the widget', (tester) async {
    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    // Disposed inline, never through addTearDown: the binding's own handle check runs the instant the test body returns, strictly before any tearDown callback - the same ordering this project has already recorded for a pending timer.
    final handle = tester.ensureSemantics();
    await pumpCanvasPane(tester, container);
    await _enterFullscreen(tester);
    await _revealDock(tester);

    final tree = tester
        .binding
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!
        .toStringDeep();

    expect(tree, contains('Exit fullscreen'));
    // A label with no action behind it is a sentence a screen reader reads out and cannot act on.
    expect(
      tester.getSemantics(find.bySemanticsLabel('Exit fullscreen')),
      isSemantics(label: 'Exit fullscreen', hasTapAction: true),
    );
    handle.dispose();
  });

  testWidgets('closing the canvas clears fullscreen with it', (tester) async {
    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container);
    await _enterFullscreen(tester);
    expect(container.read(canvasFullscreenProvider), 'c1');

    // Leaving fullscreen first is the only route to Close canvas, which is the point: the two are cleared together either way.
    await _revealDock(tester);
    await tester.tap(find.bySemanticsLabel('Exit fullscreen'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('Close canvas'));
    await tester.pumpAndSettle();

    expect(container.read(canvasFullscreenProvider), isNull);
  });

  testWidgets('fullscreen insets for a left cutout', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(left: 36);
    addTearDown(() {
      tester.view.resetPadding();
      tester.view.resetDevicePixelRatio();
    });

    final fixture = CanvasPaneFixture();
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container);

    expect(tester.getTopLeft(find.byType(CanvasSurface)).dx, 0);

    await _enterFullscreen(tester);

    expect(tester.getTopLeft(find.byType(CanvasSurface)).dx, 36);
  });

  testWidgets('who joins the call shows in fullscreen only', (tester) async {
    late FakeVoiceController voice;
    const call = VoiceState(
      channelId: 'c1',
      state: VoiceSessionState.connected,
    );
    Future<void> join(String name) async {
      voice.show(
        call.copyWith(
          participants: [
            VoiceParticipant(
              identity: name,
              name: name,
              isSpeaking: false,
              isMuted: false,
              isLocal: false,
              isScreenSharing: false,
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(AppMotion.base);
    }

    final fixture = CanvasPaneFixture();
    final container = fixture.container(
      extraOverrides: [
        voiceControllerProvider.overrideWith(
          (ref) => voice = FakeVoiceController(
            ref,
            session: FakeSession(),
            initial: call,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    container.read(voiceControllerProvider);
    await pumpCanvasPane(tester, container);
    final notice = find.byKey(const Key('call-joined-notice'));

    await join('Kiki');
    expect(notice, findsNothing);

    await _enterFullscreen(tester);
    await join('Taka');
    expect(notice, findsOneWidget);
    await tester.pump(kArrivalShown);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  });
}
