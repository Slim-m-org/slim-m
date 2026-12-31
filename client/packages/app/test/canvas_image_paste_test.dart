// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real paste route end to end: the Ctrl+V keystroke, the native
/// clipboard read, the upload, the placement, and - the thing report 2 in
/// the backlog channel asked about - whether the just-pasted image can then
/// be dragged with the Move tool.
///
/// Every other canvas move test places its object directly through the
/// fixture's own `objects` list or a bare `placeCanvasObject` POST, never
/// through `CanvasImagePaste` itself, so this is the one place the actual
/// paste-to-drag path is exercised rather than assumed to behave the same.
///
/// The whole gesture has to run inside `tester.runAsync`: decoding a real
/// PNG through `ui.instantiateImageCodec` is genuine engine work a fake
/// clock never completes, the same reason `canvas_pane_test.dart`'s own
/// hydration tests already need it.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'features/canvas/canvas_pane_harness.dart';

/// A board the caller may draw on and put a picture on.
const _mayPaste = Perm.viewChannel | Perm.useCanvas | Perm.attachFiles;

const _channel = MethodChannel('top.npcserver.slimm/clipboard_image');

void _mockClipboard(Uint8List bytes) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, (call) async {
        switch (call.method) {
          case 'hasImage':
            return true;
          case 'readImage':
            return bytes;
          default:
            return null;
        }
      });
}

Future<void> _pressPaste(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
}

/// Pumps in real time until [done]: the paste runs a real decode and upload that a fake clock never completes.
Future<void> _pumpUntil(WidgetTester tester, bool Function() done) async {
  await tester.runAsync(() async {
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (!done() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await tester.pump();
    }
  });
  await tester.pump();
  expect(done(), isTrue, reason: 'the paste never finished within 30s');
}

void main() {
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });

  testWidgets('Ctrl+V places a real image, and dragging it '
      'with the Move tool immediately after moves it and posts one move op', (
    tester,
  ) async {
    _mockClipboard(canvasPngFixture);
    final fixture = CanvasPaneFixture(channelPermissions: _mayPaste);
    final container = fixture.container();
    addTearDown(container.dispose);
    addTearDown(fixture.events.close);
    await pumpCanvasPane(tester, container);
    await tester.pumpAndSettle();

    await _pressPaste(tester);
    // A real codec decode needs real asynchrony; waiting on the posted object observes it where pumpAndSettle alone never would.
    await _pumpUntil(
      tester,
      () =>
          fixture.posted.isNotEmpty &&
          surfaceDocument(
                tester,
              ).objectBounds(fixture.posted.single['id'] as String) !=
              null,
    );

    expect(fixture.posted, hasLength(1));
    expect(fixture.posted.single['kind'], 'image');
    final pastedId = fixture.posted.single['id'] as String;
    final placedBounds = surfaceDocument(tester).objectBounds(pastedId);
    expect(
      placedBounds,
      isNotNull,
      reason:
          'a paste that placed nothing is not this bug, but is worth '
          'knowing about on its own',
    );

    // A fresh paste already selects itself and switches to Move (see canvas_pane_gestures.dart's `_selectPlaced`), so no tool tap is needed here - dragging its own body is the real next gesture.
    final start = screenFor(
      tester,
      Offset(
        placedBounds!.x + placedBounds.w / 2,
        placedBounds.y + placedBounds.h / 2,
      ),
    );
    final gesture = await tester.startGesture(start);
    await gesture.moveTo(start + const Offset(30, 20));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      fixture.postedOps,
      hasLength(1),
      reason:
          'the drag that follows a fresh paste must move it, not '
          'silently do nothing',
    );
    expect(fixture.postedOps.single['kind'], 'move');
    expect(fixture.postedOps.single['object_id'], pastedId);

    final movedBounds = surfaceDocument(tester).objectBounds(pastedId)!;
    expect(movedBounds.x, placedBounds.x + 30);
    expect(movedBounds.y, placedBounds.y + 20);
  });

  for (final refusal in {
    413: 'That image is too big to upload.',
    507: 'This server has no storage left. Tell an admin.',
  }.entries) {
    testWidgets('a ${refusal.key} on upload says why, not a bare failure', (
      tester,
    ) async {
      _mockClipboard(canvasPngFixture);
      final fixture = CanvasPaneFixture(
        channelPermissions: _mayPaste,
        attachmentUploadStatus: refusal.key,
      );
      final container = fixture.container();
      addTearDown(container.dispose);
      addTearDown(fixture.events.close);
      await pumpCanvasPane(tester, container);
      await tester.pumpAndSettle();

      await _pressPaste(tester);
      await _pumpUntil(
        tester,
        () => find.text(refusal.value).evaluate().isNotEmpty,
      );

      expect(find.text(refusal.value), findsOneWidget);
      expect(fixture.posted, isEmpty);
    });
  }
}
