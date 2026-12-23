// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Connections through the whole pane (decision 0137): the Connect tool, the side dots, re-attaching an end, the label and Delete, with the geometry of every press asserted.
library;

import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_edge_layer.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';
import 'canvas_edge_harness.dart';
import 'canvas_pane_harness.dart';

void main() {
  testWidgets(
    'a press on the line selects the connection and Delete erases it',
    (tester) async {
      final fixture = await openEdgePane(tester);
      final document = surfaceDocument(tester);
      final route = document.edges.routeOf(document.edges.liveEdge('e')!)!;
      expect(route.start, const Offset(220, 130));
      expect(route.end, const Offset(400, 130));

      final gesture = await tester.startGesture(
        onScreen(tester, route.midpoint),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.up();
      await tester.pump();

      expect(document.selectedObjectId.value, 'e');
      expect(find.bySemanticsLabel('Delete connection'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await waitUntil(tester, () => fixture.postedOps.isNotEmpty);
      expect(fixture.postedOps.single['kind'], 'remove');
      expect(fixture.postedOps.single['object_ids'], ['e']);
      expect(document.edges.isAlive('e'), isFalse);
    },
  );

  testWidgets('a press beside the line selects nothing', (tester) async {
    await openEdgePane(tester);
    final document = surfaceDocument(tester);
    final route = document.edges.routeOf(document.edges.liveEdge('e')!)!;
    final gesture = await tester.startGesture(
      onScreen(tester, route.midpoint + const Offset(0, 40)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pump();
    expect(document.selectedObjectId.value, isNull);
  });

  testWidgets('the Connect tool draws a connection from one note to another', (
    tester,
  ) async {
    final fixture = await openEdgePane(tester);
    await tester.tap(find.bySemanticsLabel('Connect'));
    await tester.pump();

    // From the middle of the note to the middle of the one below it.
    await dragOnBoard(
      tester,
      onScreen(tester, const Offset(460, 130)),
      onScreen(tester, const Offset(460, 330)),
    );
    await waitUntil(
      tester,
      () => fixture.posted.any((p) => p['kind'] == 'edge'),
    );

    final placed = fixture.posted.singleWhere((p) => p['kind'] == 'edge');
    final props = placed['props'] as Map<String, dynamic>;
    expect(props['from'], {'object_id': 'b'});
    expect(props['to'], {'object_id': 'c'});
    expect(props['arrow'], 'end');
    final document = surfaceDocument(tester);
    expect(document.edges.attachedTo('c').length, 1);
    expect(document.selectedObjectId.value, placed['id']);
  });

  testWidgets(
    'a connection dropped on empty board keeps a free end where it was let go',
    (tester) async {
      final fixture = await openEdgePane(tester);
      await tester.tap(find.bySemanticsLabel('Connect'));
      await tester.pump();
      await dragOnBoard(
        tester,
        onScreen(tester, const Offset(160, 130)),
        onScreen(tester, const Offset(300, 450)),
      );
      await waitUntil(
        tester,
        () => fixture.posted.any((p) => p['kind'] == 'edge'),
      );
      final props = fixture.posted.single['props'] as Map<String, dynamic>;
      expect(props['from'], {'object_id': 'a'});
      expect(props['to'], {'x': 300.0, 'y': 450.0});
    },
  );

  testWidgets(
    'connections drawn while the first is still saving are all sent',
    (tester) async {
      final fixture = await openEdgePane(tester);
      fixture.placeGate = Completer<void>();
      await tester.tap(find.bySemanticsLabel('Connect'));
      await tester.pump();
      List<Map<String, dynamic>> sent() => [
        ...fixture.posted.where((p) => p['kind'] == 'edge'),
      ];

      await dragOnBoard(
        tester,
        onScreen(tester, const Offset(460, 130)),
        onScreen(tester, const Offset(460, 330)),
      );
      await waitUntil(tester, () => sent().length == 1);
      await dragOnBoard(
        tester,
        onScreen(tester, const Offset(160, 130)),
        onScreen(tester, const Offset(460, 330)),
      );
      await waitUntil(tester, () => sent().length == 2);
      fixture.placeGate!.complete();
      await pumpFrames(tester, frames: 10);

      final edges = surfaceDocument(tester).edges;
      expect(edges.attachedTo('c').length, 2);
    },
  );

  testWidgets('a reply landing mid drag keeps the line being drawn', (
    tester,
  ) async {
    final fixture = await openEdgePane(tester);
    fixture.placeGate = Completer<void>();
    await tester.tap(find.bySemanticsLabel('Connect'));
    await tester.pump();
    await dragOnBoard(
      tester,
      onScreen(tester, const Offset(460, 130)),
      onScreen(tester, const Offset(460, 330)),
    );
    await waitUntil(tester, () => fixture.posted.isNotEmpty);

    final gesture = await tester.startGesture(
      onScreen(tester, const Offset(160, 130)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.moveTo(onScreen(tester, const Offset(300, 450)));
    await tester.pump();
    fixture.placeGate!.complete();
    await pumpFrames(tester, frames: 10);

    expect(surfaceDocument(tester).edges.draft.value, isNotNull);
    await gesture.up();
    await waitUntil(tester, () => fixture.posted.length == 2);
  });

  testWidgets('a click that goes nowhere draws nothing', (tester) async {
    final fixture = await openEdgePane(tester);
    await tester.tap(find.bySemanticsLabel('Connect'));
    await tester.pump();
    final gesture = await tester.startGesture(
      onScreen(tester, const Offset(160, 130)),
      kind: PointerDeviceKind.mouse,
    );
    await gesture.up();
    await tester.pump();
    expect(fixture.posted.where((p) => p['kind'] == 'edge'), isEmpty);
  });

  testWidgets(
    'a selected note shows four dots and a drag from one starts at that side',
    (tester) async {
      final fixture = await openEdgePane(tester);
      final document = surfaceDocument(tester);
      await tester.tapAt(onScreen(tester, const Offset(160, 130)));
      await tester.pump();
      expect(document.edges.dotsOn.value, 'a');

      // The bottom dot of note a, to the middle of note c.
      await dragOnBoard(
        tester,
        onScreen(tester, const Offset(160, 160)),
        onScreen(tester, const Offset(460, 330)),
        kind: PointerDeviceKind.touch,
      );
      await waitUntil(
        tester,
        () => fixture.posted.any((p) => p['kind'] == 'edge'),
      );
      final props = fixture.posted.single['props'] as Map<String, dynamic>;
      expect(props['from'], {'object_id': 'a', 'side': 'bottom'});
      expect(props['to'], {'object_id': 'c'});
    },
  );

  testWidgets(
    'dragging an end handle onto another note re-attaches it with one edit',
    (tester) async {
      final fixture = await openEdgePane(tester);
      final document = surfaceDocument(tester);
      final route = document.edges.routeOf(document.edges.liveEdge('e')!)!;
      await tester.tapAt(onScreen(tester, route.midpoint));
      await tester.pump();
      expect(document.selectedObjectId.value, 'e');

      await dragOnBoard(
        tester,
        onScreen(tester, route.end),
        onScreen(tester, const Offset(460, 330)),
      );
      await waitUntil(
        tester,
        () => fixture.postedOps.any((o) => o['kind'] == 'edit'),
      );

      final edit = fixture.postedOps.singleWhere((o) => o['kind'] == 'edit');
      expect(edit['object_id'], 'e');
      expect(edit['props'], {
        'to': {'object_id': 'c'},
      });
      expect(
        (document.edges.liveEdge('e')!.spec.to as AttachedEnd).objectId,
        'c',
      );
    },
  );

  testWidgets('a drag that would free both ends snaps back and sends nothing', (
    tester,
  ) async {
    final fixture = await openEdgePane(
      tester,
      extra: [
        {
          ...edgeJson('f', 'a', 'b', 5),
          'props': {
            'from': {'object_id': 'a'},
            'to': {'x': 700.0, 'y': 500.0},
          },
        },
      ],
    );
    final document = surfaceDocument(tester);
    final edge = document.edges.liveEdge('f')!;
    await waitUntil(tester, () => document.edges.routeOf(edge) != null);
    final route = document.edges.routeOf(edge)!;
    await tester.tapAt(onScreen(tester, route.pointAt(0.5)));
    await tester.pump();
    expect(document.selectedObjectId.value, 'f');

    await dragOnBoard(
      tester,
      onScreen(tester, route.start),
      onScreen(tester, const Offset(650, 560)),
    );
    expect(fixture.postedOps.where((o) => o['kind'] == 'edit'), isEmpty);
    expect(document.edges.liveEdge('f')!.spec.from, const AttachedEnd('a'));
  });

  testWidgets(
    'Enter on a selected connection opens its label and saving sends one edit',
    (tester) async {
      final fixture = await openEdgePane(tester);
      final document = surfaceDocument(tester);
      final route = document.edges.routeOf(document.edges.liveEdge('e')!)!;
      await tester.tapAt(onScreen(tester, route.midpoint));
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(document.edges.labelEdit.value, 'e');
      expect(find.byKey(canvasEdgeLabelFieldKey), findsOneWidget);

      await tester.enterText(find.byKey(canvasEdgeLabelFieldKey), ' needs ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await waitUntil(
        tester,
        () => fixture.postedOps.any((o) => o['kind'] == 'edit'),
      );
      expect(fixture.postedOps.single['props'], {'label': 'needs'});
      expect(document.edges.liveEdge('e')!.spec.label, 'needs');
    },
  );

  testWidgets(
    'a server that predates connections shows no Connect tool and ignores C',
    (tester) async {
      await openEdgePane(tester, edges: false);
      expect(find.bySemanticsLabel('Connect'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.pump();
      final document = surfaceDocument(tester);
      final press = await tester.startGesture(
        onScreen(tester, const Offset(160, 130)),
        kind: PointerDeviceKind.mouse,
      );
      await press.up();
      await tester.pump();
      expect(document.edges.dotsOn.value, isNull);
    },
  );

  testWidgets(
    'a remote move of an end re-routes the connection on the next frame',
    (tester) async {
      await openEdgePane(tester);
      final document = surfaceDocument(tester);
      final edge = document.edges.liveEdge('e')!;
      final before = document.edges.routeOf(edge)!.end;
      document
        ..moveObject('b', 400, 300, 120, 60)
        ..refresh();
      await tester.pump();
      final after = document.edges.routeOf(edge)!.end;
      expect(before, const Offset(400, 130));
      expect(after.dy, isNot(before.dy));
    },
  );

  for (final width in [390.0, 800.0]) {
    testWidgets('the connection bar stays inside a $width wide pane', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await openEdgePane(
        tester,
        extra: [
          edgeNoteJson('d', width - 130, 300, 5),
          edgeNoteJson('f', width - 130, 500, 6),
          {...edgeJson('g', 'd', 'f', 7), 'x': width - 130, 'y': 300.0},
        ],
      );
      final document = surfaceDocument(tester);
      final route = document.edges.routeOf(document.edges.liveEdge('g')!)!;
      await tester.tapAt(onScreen(tester, route.midpoint));
      await tester.pump();
      expect(document.selectedObjectId.value, 'g');

      final left = onScreen(tester, Offset.zero).dx;
      final bar = tester.getRect(find.bySemanticsLabel('Connection options'));
      expect(bar.left, greaterThanOrEqualTo(left));
      expect(bar.right, lessThanOrEqualTo(left + width));
      expect(bar.width, greaterThan(100));
    });
  }

  testWidgets('a label with hidden characters or too many scalars is cleaned', (
    tester,
  ) async {
    final fixture = await openEdgePane(tester);
    final document = surfaceDocument(tester);
    final route = document.edges.routeOf(document.edges.liveEdge('e')!)!;
    await tester.tapAt(onScreen(tester, route.midpoint));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();

    const family = '\u{1F468}\u200D\u{1F469}\u200D\u{1F467}';
    await tester.enterText(
      find.byKey(canvasEdgeLabelFieldKey),
      'a\u200Bb${family * 40}',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitUntil(
      tester,
      () => fixture.postedOps.any((o) => o['kind'] == 'edit'),
    );
    final label = (fixture.postedOps.single['props'] as Map)['label'] as String;
    expect(label.startsWith('ab'), isTrue);
    expect(label.runes.length, lessThanOrEqualTo(120));
  });

  testWidgets('Connect to... from the object menu is finished with the keys', (
    tester,
  ) async {
    final fixture = await openEdgePane(tester);
    final document = surfaceDocument(tester);
    final menu = await tester.startGesture(
      onScreen(tester, const Offset(160, 130)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    await menu.up();
    await pumpFrames(tester);
    await tester.tap(find.text('Connect to...'));
    await pumpFrames(tester);
    expect(document.edges.connectFrom.value, 'a');

    await tester.tapAt(onScreen(tester, const Offset(700, 500)));
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await tester.pump();
    expect(document.edges.draft.value?.targetObjectId, 'c');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await waitUntil(
      tester,
      () => fixture.posted.any((p) => p['kind'] == 'edge'),
    );

    final props = fixture.posted.single['props'] as Map<String, dynamic>;
    expect(props['from'], {'object_id': 'a'});
    expect(props['to'], {'object_id': 'c'});
    expect(document.edges.connectFrom.value, isNull);
  });

  testWidgets('Escape cancels a keyboard connection and sends nothing', (
    tester,
  ) async {
    final fixture = await openEdgePane(tester);
    final document = surfaceDocument(tester);
    await tester.tapAt(onScreen(tester, const Offset(700, 500)));
    document.edges.connectFrom.value = 'a';
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(document.edges.connectFrom.value, isNull);
    expect(document.edges.draft.value, isNull);
    expect(fixture.posted.where((p) => p['kind'] == 'edge'), isEmpty);
  });
}
