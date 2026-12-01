// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The object menu's Comment entry: shown only when the server keeps comments, and it names the object.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_object_context_menu.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../support/async_wait.dart';

CanvasStrokeInput _note() => const CanvasStrokeInput(
  id: 'photo',
  seq: 1,
  zIndex: 1,
  x: 100,
  y: 100,
  w: 80,
  h: 60,
  points: [],
  width: 0,
  colorKey: 'shape',
  kind: CanvasObjectKind.note,
  text: 'note',
  authorId: 'me',
);

Widget _menu(CanvasDocument document, {ValueChanged<String>? onComment}) =>
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 400,
          child: CanvasObjectContextMenu(
            document: document,
            canManage: false,
            selfId: 'me',
            requests: CanvasObjectMenuRequests(),
            tool: CanvasTool.pan,
            onBringToFront: (_) {},
            onSendToBack: (_) {},
            onDeleteSelected: (_) {},
            onAddNoteAt: (_) {},
            onRecenter: () {},
            onToolChanged: (_) {},
            onComment: onComment,
          ),
        ),
      ),
    );

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(120, 120), buttons: kSecondaryButton);
  await pumpFrames(tester);
}

void main() {
  testWidgets(
    'Comment names the object under the pointer and closes the menu',
    (tester) async {
      final document = CanvasDocument()..applyPlaced(_note());
      addTearDown(document.dispose);
      final asked = <String>[];
      await tester.pumpWidget(_menu(document, onComment: asked.add));

      await _openMenu(tester);
      await tester.tap(find.text('Comment'));
      await pumpFrames(tester);

      expect(asked, ['photo']);
      expect(find.text('Comment'), findsNothing);
    },
  );

  testWidgets('a server without comments offers no Comment entry', (
    tester,
  ) async {
    final document = CanvasDocument()..applyPlaced(_note());
    addTearDown(document.dispose);
    await tester.pumpWidget(_menu(document));

    await _openMenu(tester);

    expect(find.text('Bring to front'), findsOneWidget);
    expect(find.text('Comment'), findsNothing);
  });
}
