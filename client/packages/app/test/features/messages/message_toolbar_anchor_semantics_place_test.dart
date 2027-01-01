// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A toolbar's overlay stays attached once a row was hovered; its pane-sized node must not answer for a message.
library;

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row.dart';

import '../../support/engine_semantics_tree.dart';
import '../../support/repaired_semantics_binding.dart';
import 'package:slimm_app/src/features/messages/widgets/message_row_callbacks.dart';
import 'message_row_harness.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

MessageRow _row(int i) => MessageRow(
  message: message(id: 'm$i', content: 'words $i'),
  grouped: i > 1,
  showNewDivider: false,
  knownUsernames: const {},
  callbacks: MessageRowCallbacks(
    onRetry: noop,
    onDiscard: noop,
    onPickReaction: (_) {},
    onReactionTap: (_) {},
    onVote: (_) {},
    onSubmitEdit: (_) {},
    onCancelEdit: noop,
  ),
  actions: noActions,
  editing: false,
);

void main() {
  final binding = RepairedBinding();

  setUp(() {
    binding
      ..engine = EngineSemanticsTree()
      ..stock = EngineSemanticsTree();
  });

  String? answers(Offset point) =>
      binding.engine.labels[binding.engine.at(point)];

  /// The tallest box told for what an overlay comes in.
  double overlaidHeight() => [
    for (final id in binding.engine.children.keys)
      if (binding.engine.sent[id]![#traversalParent] != -1)
        (binding.engine.sent[id]![#rect] as Rect).height,
  ].reduce(math.max);

  testWidgets('every message answers at its own place while a toolbar shows '
      'and after it went', (tester) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      harness(
        platform: TargetPlatform.windows,
        ListView(children: [for (var i = 1; i <= 6; i++) _row(i)]),
      ),
    );
    await _settle(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(800, 650));

    Offset words(int i) => tester.getCenter(find.textContaining('words $i'));
    void everyMessageAnswers(String when) {
      for (var i = 1; i <= 6; i++) {
        expect(answers(words(i)), contains('words $i'), reason: when);
      }
    }

    for (var round = 0; round < 2; round++) {
      await mouse.moveTo(words(2));
      await _settle(tester);
      everyMessageAnswers('while the toolbar of message 2 shows');
      final react = tester.getCenter(find.bySemanticsLabel('Add reaction'));
      expect(answers(react), contains('Add reaction'));
      expect(overlaidHeight(), lessThan(40), reason: 'only the toolbar');

      await mouse.moveTo(const Offset(800, 650));
      await _settle(tester);
      everyMessageAnswers('after the pointer left');
      expect(overlaidHeight(), 1, reason: 'nothing of the overlay is left');
      expect(answers(react), isNot(contains('Add reaction')));
    }
    expect(binding.engine.refusals, isEmpty);
    semantics.dispose();
  });
}
