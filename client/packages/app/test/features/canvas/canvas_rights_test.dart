// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who may change a canvas object, and every way in asking that one rule.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_comments.dart';
import 'package:slimm_app/src/features/canvas/providers/canvas_rights.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_pane_harness.dart';

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _pump(
  WidgetTester tester, {
  required String authorId,
  Size size = const Size(1280, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = CanvasPaneFixture(
    channelPermissions: Perm.viewChannel | Perm.useCanvas,
  )..objects = [canvasNoteJson('a', x: 40, authorId: authorId)];
  final container = fixture.container(
    extraOverrides: [canvasCommentsEnabledProvider.overrideWithValue(true)],
  );
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  await pumpCanvasPane(tester, container);
  await _frames(tester);
  await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
  await _frames(tester);
}

Finder _item(String label) =>
    find.byWidgetPredicate((w) => w is AppMenuItem && w.label == label);

CanvasRights _rights({
  bool manageCanvas = false,
  String? selfId = 'me',
  bool locked = false,
}) {
  final document = CanvasDocument();
  document.applyPlaced(
    CanvasStrokeInput(
      id: 'a',
      seq: 1,
      zIndex: 1,
      x: 0,
      y: 0,
      w: 10,
      h: 10,
      points: const [0, 0, 10, 10],
      width: 2,
      colorKey: 'ink',
      authorId: selfId == null ? null : 'me',
    ),
  );
  return CanvasRights(
    document: document,
    isLocked: (_) => locked,
    manageCanvas: manageCanvas,
    selfId: selfId,
  );
}

void main() {
  test('a lock stops everything but a moderator delete', () {
    final author = _rights(locked: true);
    expect(
      (author.owns('a'), author.mayChange('a'), author.mayDelete('a')),
      (true, false, false),
    );
    final moderator = _rights(manageCanvas: true, locked: true);
    expect((moderator.mayChange('a'), moderator.mayDelete('a')), (false, true));
  });

  test('an object with no author is not the own of somebody unknown', () {
    expect(_rights(selfId: null).owns('a'), isFalse);
    expect(canvasOwns(null, manageCanvas: false, selfId: null), isFalse);
    expect(canvasOwns(null, manageCanvas: true, selfId: null), isTrue);
  });

  testWidgets("the menu on somebody else's object keeps Comment", (
    tester,
  ) async {
    await _pump(tester, authorId: 'other');
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await _frames(tester);
    expect(_item('Comment'), findsOneWidget);
    expect(_item('Edit note'), findsNothing);
    expect(_item('Lock in place'), findsNothing);
  });

  testWidgets("Enter opens no editor on somebody else's note", (tester) async {
    await _pump(tester, authorId: 'other');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _frames(tester);
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('Enter opens the editor on your own note', (tester) async {
    await _pump(tester, authorId: 'me');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await _frames(tester);
    expect(tester.testTextInput.hasAnyClients, isTrue);
  });

  for (final (authorId, offered) in [('me', 1), ('other', 0)]) {
    testWidgets('the phone menu offers changes on $authorId object: $offered', (
      tester,
    ) async {
      await _pump(tester, authorId: authorId, size: const Size(390, 844));
      await tester.tap(find.bySemanticsLabel('More canvas actions'));
      await _frames(tester);
      expect(_item('Enter fullscreen'), findsOneWidget);
      expect(_item('Delete'), findsNWidgets(offered));
      expect(_item('Bring to front'), findsNWidgets(offered));
    });
  }
}
