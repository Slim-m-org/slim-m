// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What was picked while a shape, a frame or a note was still saving stays picked when the reply lands.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_note_in_place_support.dart';
import 'canvas_pane_harness.dart';

Future<void> _place(WidgetTester tester, String tool) async {
  await waitUntil(
    tester,
    () => find.bySemanticsLabel(tool).evaluate().isNotEmpty,
  );
  await tester.tap(find.bySemanticsLabel(tool));
  await tester.pump();
  await clickWorld(tester, const Offset(400, 300));
  await pumpFrames(tester, frames: 15);
  if (tool != 'Note') return;
  await typeNote(tester, 'typing');
  await clickWorld(tester, const Offset(700, 500));
}

void main() {
  for (final (tool, picked) in [
    ('Shape', {'a'}),
    ('Frame', {'a'}),
    ('Note', {'a'}),
    ('Note', {'a', 'b'}),
  ]) {
    testWidgets('a late reply to a $tool keeps the $picked picked since', (
      tester,
    ) async {
      final fixture = CanvasPaneFixture()
        ..placeGate = Completer<void>()
        ..objects = [
          canvasNoteJson('a', x: 40, seq: 1),
          canvasNoteJson('b', x: 40, seq: 2),
        ];
      fixture.routes = (request) async => request.url.path == '/version'
          ? jsonResponse({
              'name': 'slim-m',
              'version': '0.118.0',
              'protocol': 1,
              'push_enabled': false,
              'invite_required': false,
              'claimed': true,
              'canvas_frames': true,
            })
          : null;
      final container = fixture.container();
      addTearDown(container.dispose);
      addTearDown(fixture.events.close);
      await pumpCanvasPane(tester, container, tool: 'Pan');
      final document = surfaceDocument(tester);
      await waitUntil(tester, () => document.isAlive('b'));

      await _place(tester, tool);
      await waitUntil(tester, () => fixture.posted.isNotEmpty);
      // As the keyboard or a screen reader picks, which leaves the armed tool alone.
      document.multiSelection.select(picked);

      fixture.placeGate!.complete();
      await pumpFrames(tester, frames: 30);

      expect(document.multiSelection.all, picked);
    });
  }
}
