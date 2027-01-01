// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A browser gives a childless semantics node the pointer unless it is marked
/// transparent, so an empty overlay child must never lie bare over the page.
library;

import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_toolbar_anchor.dart';
import 'package:slimm_app/src/widgets/hover_reveal.dart';

List<SemanticsNode> _blankCoversAt(WidgetTester tester, Offset point) {
  final found = <SemanticsNode>[];
  final ratio = tester.view.devicePixelRatio;
  void visit(SemanticsNode node, Matrix4 parent) {
    final at = node.transform == null
        ? parent
        : parent.multiplied(node.transform!);
    final data = node.getSemanticsData();
    if (node.childrenCount == 0 &&
        data.label.isEmpty &&
        data.value.isEmpty &&
        data.actions == 0 &&
        data.hitTestBehavior != ui.SemanticsHitTestBehavior.transparent &&
        MatrixUtils.transformRect(at, node.rect).contains(point * ratio)) {
      found.add(node);
    }
    node.visitChildren((child) {
      visit(child, at);
      return true;
    });
  }

  visit(
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
    Matrix4.identity(),
  );
  return found;
}

void main() {
  testWidgets('a toolbar that went away leaves no cover over the field', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              HoverReveal(
                builder: (context, hovered, menuOpen, focusWithin) =>
                    MessageToolbarAnchor(
                      show: hovered,
                      toolbar: const SizedBox(width: 80, height: 24),
                      child: const SizedBox(
                        key: ValueKey('row'),
                        width: 300,
                        height: 60,
                      ),
                    ),
              ),
              const Spacer(),
              const TextField(key: ValueKey('box')),
            ],
          ),
        ),
      ),
    );
    final box = tester.getCenter(find.byKey(const ValueKey('box')));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('row'))));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await mouse.moveTo(box);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(_blankCoversAt(tester, box), isEmpty);
    semantics.dispose();
  });
}
