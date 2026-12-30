// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the keyboard may do to somebody else's object on the board: step to it
/// and comment on it, but never delete or restack it, as the server refuses.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_design_system/design_system.dart';

import 'canvas_pane_harness.dart';

Future<CanvasPaneFixture> _pump(
  WidgetTester tester, {
  required String authorId,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final fixture = CanvasPaneFixture(
    channelPermissions: Perm.viewChannel | Perm.useCanvas,
  )..objects = [canvasNoteJson('a', x: 40, authorId: authorId)];
  final container = fixture.container();
  addTearDown(container.dispose);
  addTearDown(fixture.events.close);
  await pumpCanvasPane(tester, container);
  await _frames(tester);
  await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
  await _frames(tester);
  expect(surfaceDocument(tester).selectedObjectId.value, 'a');
  return fixture;
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

AppMenuItem? _item(WidgetTester tester, String label) => tester
    .widgetList<AppMenuItem>(
      find.byWidgetPredicate((w) => w is AppMenuItem && w.label == label),
    )
    .firstOrNull;

bool _offered(WidgetTester tester, String label) =>
    _item(tester, label)?.onTap != null;

void main() {
  testWidgets('the Delete key removes your own object', (tester) async {
    final fixture = await _pump(tester, authorId: 'me');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await _frames(tester);
    expect(fixture.deletedObjects, ['a']);
  });

  testWidgets("the Delete key leaves somebody else's object alone", (
    tester,
  ) async {
    final fixture = await _pump(tester, authorId: 'other');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await _frames(tester);
    expect(fixture.deletedObjects, isEmpty);
  });

  testWidgets('the menu key offers Delete on your own object', (tester) async {
    await _pump(tester, authorId: 'me');
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await _frames(tester);
    expect(_offered(tester, 'Delete'), isTrue);
  });

  testWidgets("the menu key offers no Delete or restack on somebody else's", (
    tester,
  ) async {
    await _pump(tester, authorId: 'other');
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await _frames(tester);
    expect(_offered(tester, 'Delete'), isFalse);
    expect(_offered(tester, 'Bring to front'), isFalse);
    expect(_offered(tester, 'Send to back'), isFalse);
  });
}
