// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The macOS and Windows engine cuts a node off at every box above it, so what
/// an overlay draws outside its anchor needs room made for it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/messages/message_row_harness.dart';
import '../support/engine_semantics_tree.dart';
import '../support/repaired_semantics_binding.dart';

void main() {
  final binding = RepairedBinding();

  setUp(() {
    binding
      ..engine = EngineSemanticsTree()
      ..stock = EngineSemanticsTree();
  });

  // Down, and up: near the window's foot the menu opens above the pointer.
  for (final (where, click) in [
    ('below', const Offset(30, 20)),
    ('above', const Offset(30, 680)),
  ]) {
    testWidgets('the entries of a message menu drawn $where its row are read '
        'where they are', (tester) async {
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        harness(
          Align(
            alignment: where == 'below'
                ? Alignment.topLeft
                : Alignment.bottomLeft,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MessageContextMenuRegion(
                  content: 'hello',
                  actions: noActions,
                  onPickReaction: (_) {},
                  child: const SizedBox(width: 400, height: 40),
                ),
                const Text('next message'),
              ],
            ),
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      await tester.tapAt(
        click,
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await settle();

      final owner = binding.renderViews.first.owner!.semanticsOwner!;
      int told(EngineSemanticsTree tree, String words) =>
          tree.children.keys.singleWhere((id) => tree.labels[id] == words);
      for (final words in ['Thumbs up', 'Copy text', 'Save message']) {
        final drawn = tester.getRect(
          words == 'Thumbs up'
              ? find.bySemanticsLabel(words)
              : find.widgetWithText(AppMenuItem, words),
        );
        final id = told(binding.engine, words);
        expect(
          binding.engine.boundsOf(id),
          rectMoreOrLessEquals(drawn),
          reason: words,
        );
        expect(
          binding.stock.boundsOf(id).height,
          lessThan(drawn.height),
          reason: 'once the engine cuts nothing off, the widening can go',
        );
      }
      final next = told(binding.engine, 'next message');
      expect(
        binding.engine.boundsOf(next),
        rectMoreOrLessEquals(tester.getRect(find.text('next message'))),
      );
      // The reading order is the framework's own.
      expect(binding.engine.children, binding.stock.children);
      expect(binding.engine.refusals, isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle();
      expect(find.text('Copy text'), findsNothing);
      for (final id in binding.engine.children.keys) {
        expect(owner.getSemanticsNode(id), isNotNull);
        for (final field in [#rect, #transform]) {
          expect(
            binding.engine.sent[id]![field],
            binding.stock.sent[id]![field],
            reason: 'node $id is given its own place back',
          );
        }
      }
      semantics.dispose();
    });
  }

  testWidgets('a popover of a popover, each left of and above its anchor', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    final outer = OverlayPortalController()..show();
    final inner = OverlayPortalController();
    Widget floating(double at, Widget child) => Positioned(
      left: at,
      top: at,
      width: 120,
      height: 60,
      child: Semantics(container: true, explicitChildNodes: true, child: child),
    );
    Widget word(String words) => Semantics(container: true, child: Text(words));

    await tester.pumpWidget(
      MaterialApp(
        home: Stack(
          children: [
            Positioned(
              left: 400,
              top: 400,
              child: AppOverlayPortal(
                controller: outer,
                overlayChildBuilder: (_) => floating(
                  200,
                  AppOverlayPortal(
                    controller: inner,
                    overlayChildBuilder: (_) => floating(20, word('inner')),
                    child: word('outer'),
                  ),
                ),
                child: word('anchor'),
              ),
            ),
          ],
        ),
      ),
    );
    for (final step in [() {}, inner.show, inner.hide, inner.show]) {
      step();
      await tester.pump();
      await tester.pump();
      for (final words in ['anchor', 'outer', if (inner.isShowing) 'inner']) {
        final id = binding.engine.children.keys.singleWhere(
          (id) => binding.engine.labels[id] == words,
        );
        expect(
          binding.engine.boundsOf(id),
          rectMoreOrLessEquals(tester.getRect(find.text(words))),
          reason: words,
        );
      }
    }
    expect(binding.engine.refusals, isEmpty);
    semantics.dispose();
  });
}
