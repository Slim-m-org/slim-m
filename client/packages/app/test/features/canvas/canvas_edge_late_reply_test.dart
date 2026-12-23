// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a connection still waiting for the server leaves to the person who drew it: their selection, and the right to delete it.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';

import '../../support/async_wait.dart';
import 'canvas_edge_harness.dart';
import 'canvas_pane_harness.dart';

void main() {
  testWidgets('a late reply leaves what was selected meanwhile selected', (
    tester,
  ) async {
    final fixture = await openEdgePane(tester);
    fixture.placeGate = Completer<void>();
    final document = surfaceDocument(tester);
    await tester.tap(find.bySemanticsLabel('Connect'));
    await tester.pump();
    await dragOnBoard(
      tester,
      onScreen(tester, const Offset(460, 130)),
      onScreen(tester, const Offset(460, 330)),
    );
    await waitUntil(
      tester,
      () => fixture.posted.any((p) => p['kind'] == 'edge'),
    );
    await tester.tap(find.bySemanticsLabel('Pan'));
    await tester.pump();
    await tester.tapAt(
      onScreen(tester, const Offset(130, 130)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(document.selectedObjectId.value, 'a');

    fixture.placeGate!.complete();
    await waitUntil(
      tester,
      () =>
          document.edges.liveEdge(fixture.posted.single['id'] as String)!.seq >
          0,
    );
    await tester.pump();
    expect(document.selectedObjectId.value, 'a');
  });

  for (final byKey in [true, false]) {
    final how = byKey ? 'the Delete key' : 'its button';
    testWidgets('a connection deleted by $how while saving is removed after', (
      tester,
    ) async {
      final fixture = await openEdgePane(tester);
      fixture.placeGate = Completer<void>();
      final document = surfaceDocument(tester);
      await tester.tap(find.bySemanticsLabel('Connect'));
      await tester.pump();
      await dragOnBoard(
        tester,
        onScreen(tester, const Offset(460, 130)),
        onScreen(tester, const Offset(460, 330)),
      );
      await waitUntil(
        tester,
        () => fixture.posted.any((p) => p['kind'] == 'edge'),
      );
      final id = fixture.posted.single['id'] as String;
      await tester.tap(find.bySemanticsLabel('Pan'));
      await tester.pump();
      final route = document.edges.routeOf(document.edges.liveEdge(id)!)!;
      await tester.tapAt(
        onScreen(tester, route.midpoint),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(document.selectedObjectId.value, id);

      if (byKey) {
        await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      } else {
        await tester.tap(find.bySemanticsLabel('Delete connection'));
      }
      await pumpFrames(tester, frames: 5);
      expect(document.edges.isAlive(id), isFalse);
      expect(fixture.postedOps, isEmpty, reason: 'the server has no $id yet');

      fixture.placeGate!.complete();
      await waitUntil(tester, () => fixture.postedOps.isNotEmpty);
      expect(fixture.postedOps.single['object_ids'], [id]);
      await pumpFrames(tester, frames: 5);
      expect(document.edges.isAlive(id), isFalse);

      final container = ProviderScope.containerOf(
        tester.element(find.bySemanticsLabel('Pan')),
      );
      await container.read(canvasEngineProvider('c1').notifier).ops.undo();
      expect(fixture.postedOps.last['kind'], 'restore');
      expect(fixture.postedOps.last['target_op'], 'server-op-1');
    });
  }
}
