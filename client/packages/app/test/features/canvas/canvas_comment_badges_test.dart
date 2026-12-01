// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The comment badge on a commented object: where it sits, what it counts, and that it opens the thread.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_comments.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_comment_badges.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

class _Counts extends CanvasCommentCountsController {
  _Counts(this.initial);

  final CanvasCommentCountsState initial;

  @override
  CanvasCommentCountsState build(String channelId) => initial;
}

CanvasStrokeInput _note(String id, double x) => CanvasStrokeInput(
  id: id,
  seq: 1,
  zIndex: 1,
  x: x,
  y: 100,
  w: 80,
  h: 60,
  points: const [],
  width: 0,
  colorKey: 'shape',
  kind: CanvasObjectKind.note,
  text: 'note',
  authorId: 'me',
);

Future<void> _pump(
  WidgetTester tester,
  CanvasDocument document,
  CanvasCommentCountsState counts,
  List<String> opened, {
  bool enabled = true,
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [
      canvasCommentsEnabledProvider.overrideWithValue(enabled),
      canvasCommentCountsProvider.overrideWith(() => _Counts(counts)),
    ],
    child: MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: Scaffold(
        body: SizedBox(
          width: 600,
          height: 400,
          child: CanvasCommentBadges(
            channelId: 'c1',
            document: document,
            onOpen: opened.add,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('a badge sits inside its object\'s top-right corner and counts', (
    tester,
  ) async {
    final document = CanvasDocument()
      ..applyPlaced(_note('a', 100))
      ..applyPlaced(_note('b', 300));
    addTearDown(document.dispose);
    await _pump(tester, document, {
      'a': const CanvasObjectComments(count: 3, resolved: false),
    }, []);

    final camera = document.camera;
    final badge = tester.getRect(
      find.byKey(const ValueKey('canvas-comment-badge-a')),
    );
    final right = (100 + 80 - camera.x) * camera.zoom;
    expect(badge.right, closeTo(right - AppSpacing.s4, 0.5));
    expect(
      badge.top,
      closeTo((100 - camera.y) * camera.zoom + AppSpacing.s4, 0.5),
    );
    expect(find.text('3'), findsOneWidget);
    expect(find.byKey(const ValueKey('canvas-comment-badge-b')), findsNothing);
  });

  testWidgets('tapping a badge opens that object\'s thread', (tester) async {
    final document = CanvasDocument()..applyPlaced(_note('a', 100));
    addTearDown(document.dispose);
    final opened = <String>[];
    await _pump(tester, document, {
      'a': const CanvasObjectComments(count: 1, resolved: false),
    }, opened);

    await tester.tap(find.byKey(const ValueKey('canvas-comment-badge-a')));

    expect(opened, ['a']);
  });

  testWidgets('a badge follows its object when the view pans', (tester) async {
    final document = CanvasDocument()..applyPlaced(_note('a', 100));
    addTearDown(document.dispose);
    await _pump(tester, document, {
      'a': const CanvasObjectComments(count: 1, resolved: false),
    }, []);
    final before = tester.getTopLeft(
      find.byKey(const ValueKey('canvas-comment-badge-a')),
    );

    document.setCamera(const Camera(x: 40, y: 20));
    await tester.pump();

    final after = tester.getTopLeft(
      find.byKey(const ValueKey('canvas-comment-badge-a')),
    );
    expect(after.dx - before.dx, closeTo(-40, 0.5));
    expect(after.dy - before.dy, closeTo(-20, 0.5));
  });

  testWidgets('a server without comments draws no badges at all', (
    tester,
  ) async {
    final document = CanvasDocument()..applyPlaced(_note('a', 100));
    addTearDown(document.dispose);
    await _pump(
      tester,
      document,
      {'a': const CanvasObjectComments(count: 1, resolved: false)},
      [],
      enabled: false,
    );

    expect(find.byKey(const ValueKey('canvas-comment-badge-a')), findsNothing);
  });
}
