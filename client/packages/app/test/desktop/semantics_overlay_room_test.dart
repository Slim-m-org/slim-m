// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The macOS and Windows engine cuts a node off at every box above it, so what
/// an overlay draws outside its anchor needs room made for it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/message_context_menu.dart';
import 'package:slimm_app/src/features/messages/widgets/message_toolbar_anchor.dart';
import 'package:slimm_design_system/design_system.dart';

import '../features/messages/message_row_harness.dart';
import '../support/engine_semantics_tree.dart';
import '../support/repaired_semantics_binding.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// A list of messages whose first was hovered and left, which keeps its toolbar's overlay.
Future<ScrollController> _hoverFirstRow(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 700);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final hovered = ValueNotifier(false);
  addTearDown(hovered.dispose);
  final scroll = ScrollController();
  addTearDown(scroll.dispose);

  await tester.pumpWidget(
    MaterialApp(
      home: ListView(
        controller: scroll,
        children: [
          for (var i = 1; i <= 20; i++)
            ValueListenableBuilder(
              valueListenable: hovered,
              builder: (_, show, _) => MessageToolbarAnchor(
                show: show && i == 1,
                toolbar: const SizedBox(height: 32, child: Text('toolbar')),
                child: Semantics(
                  container: true,
                  child: SizedBox(height: 60, child: Text('message $i')),
                ),
              ),
            ),
        ],
      ),
    ),
  );
  for (final show in [true, false]) {
    hovered.value = show;
    await _settle(tester);
  }
  return scroll;
}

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
      await tester.tapAt(
        click,
        buttons: kSecondaryButton,
        kind: PointerDeviceKind.mouse,
      );
      await _settle(tester);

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

      final anchor = binding.engine.children.keys.singleWhere(
        (id) => binding.engine.children[id]!.any(
          (child) => binding.engine.sent[child]![#traversalParent] == id,
        ),
      );
      final open = binding.engine.boundsOf(anchor);
      final row = binding.stock.boundsOf(anchor);
      expect(open.expandToInclude(row), open);
      expect(open.height, greaterThan(row.height));
      expect(open.height, lessThan(700), reason: 'no more than the menu needs');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.text('Copy text'), findsNothing);
      expect(binding.engine.boundsOf(anchor), binding.stock.boundsOf(anchor));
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

  testWidgets('a row that was hovered once keeps its own box', (tester) async {
    await _hoverFirstRow(tester);
    final emptied = <int>{};
    for (final id in binding.engine.children.keys) {
      // The attached, empty overlay is the one thing told differently.
      if (binding.engine.sent[id]![#rect] != binding.stock.sent[id]![#rect]) {
        emptied.add(id);
        continue;
      }
      expect(
        binding.engine.boundsOf(id, clipped: false),
        binding.stock.boundsOf(id, clipped: false),
        reason: 'node $id ${binding.engine.labels[id]}',
      );
    }
    expect(emptied, isNotEmpty);
    for (final id in emptied) {
      expect(binding.engine.labels[id], isEmpty);
      expect(binding.engine.sent[id]![#rect].size, const Size(1, 1));
    }
  });

  testWidgets('pointing at a message below a hovered one answers it', (
    tester,
  ) async {
    await _hoverFirstRow(tester);
    for (final i in [3, 5]) {
      final point = tester.getCenter(find.text('message $i'));
      expect(binding.engine.labels[binding.engine.at(point)], 'message $i');
    }
  });

  testWidgets('an empty overlay adds no nodes to a scroll step', (
    tester,
  ) async {
    final scroll = await _hoverFirstRow(tester);
    binding.engine.sent.clear();
    binding.stock.sent.clear();
    scroll.jumpTo(30);
    await _settle(tester);
    expect(binding.engine.sent.keys, unorderedEquals(binding.stock.sent.keys));
  });

  testWidgets('an overlay that is one named node as large as the window', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: AppOverlayPortal(
            controller: OverlayPortalController()..show(),
            overlayChildBuilder: (_) => Positioned.fill(
              child: Semantics(
                container: true,
                label: 'everything',
                child: const SizedBox.expand(),
              ),
            ),
            child: const SizedBox(width: 100, height: 40),
          ),
        ),
      ),
    );
    await tester.pump();

    final id = binding.engine.children.keys.singleWhere(
      (id) => binding.engine.labels[id] == 'everything',
    );
    expect(binding.engine.boundsOf(id), const Rect.fromLTWH(0, 0, 900, 700));
    semantics.dispose();
  });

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
