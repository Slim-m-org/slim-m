// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A click that lands while a text box is being typed opens no note over it.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_note_editing.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

class _FakeEngine implements CanvasEngine {
  _FakeEngine(this.document);

  @override
  final CanvasDocument document;

  @override
  String? get error => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('placing a note while a box is being typed opens nothing', (
    tester,
  ) async {
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (context, r, _) {
            ref = r;
            return const SizedBox();
          },
        ),
      ),
    );
    var typing = true;
    final notes = CanvasNoteEditing(
      engine: _FakeEngine(CanvasDocument()),
      placement: () => throw StateError('no placement expected'),
      ref: ref,
      changed: ([mutate]) => mutate?.call(),
      onPlaced: (_, _) {},
      focusBoard: () {},
      spectating: () => false,
      currentTool: () => CanvasTool.note,
      onEscaped: () {},
      typing: () => typing,
      onIdle: () {},
    );

    notes.placeDraft(const Offset(40, 50));
    expect(notes.session, isNull);

    typing = false;
    notes.placeDraft(const Offset(40, 50));
    expect(notes.session, isNotNull);
  });
}
