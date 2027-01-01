// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The framework hands the macOS and Windows engine updates it refuses, after
/// which a screen reader's question can end the app. Repaired, none is.
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/repairing_binding.dart';
import 'package:slimm_app/src/desktop/semantics_update_repair.dart';

import '../support/engine_semantics_tree.dart';

/// One framework, seen twice: as the stock engine gets it, and repaired.
class _Binding extends AutomatedTestWidgetsFlutterBinding {
  var engine = EngineSemanticsTree();
  void Function(EngineSemanticsTree view)? replayLast;

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() => EngineTreeBuilder(
    super.createSemanticsUpdateBuilder(),
    (update, names, fields) {
      engine.commit(update, names, fields);
      replayLast = (view) => view.commit(update, names, fields);
    },
  );
}

class _RepairedBinding extends _Binding with RepairsSemanticsUpdates {
  var stock = EngineSemanticsTree();

  @override
  ui.SemanticsUpdateBuilder createSemanticsUpdateBuilder() => EngineTreeBuilder(
    super.createSemanticsUpdateBuilder(),
    (update, names, fields) => stock.commit(update, names, fields),
  );
}

/// A window with an engine tree of its own.
class _Window extends TestFlutterView {
  _Window(TestFlutterView main, this.viewId, this._binding)
    : super(
        view: main,
        platformDispatcher: main.platformDispatcher,
        display: main.display,
      );

  final _Binding _binding;
  final tree = EngineSemanticsTree();

  @override
  final int viewId;

  @override
  void render(ui.Scene scene, {Size? size}) {}

  @override
  void updateSemantics(ui.SemanticsUpdate update) => _binding.replayLast!(tree);
}

/// A box that starts and stops reading all its words as one.
class _ReadAsOne extends SingleChildRenderObjectWidget {
  const _ReadAsOne({required this.merged, required super.child});

  final bool merged;

  @override
  _RenderReadAsOne createRenderObject(BuildContext context) =>
      _RenderReadAsOne(merged);

  @override
  void updateRenderObject(BuildContext context, _RenderReadAsOne box) =>
      box.merged = merged;
}

class _RenderReadAsOne extends RenderProxyBox {
  _RenderReadAsOne(this._merged);

  bool _merged;
  set merged(bool value) {
    _merged = value;
    markNeedsSemanticsUpdate();
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..isSemanticBoundary = true
      ..isMergingSemanticsOfDescendants = _merged;
  }
}

SemanticsNodeUpdate _node(List<int> children) =>
    (children: Int32List.fromList(children), send: (_, _) {});

/// Plans each update and gives it to the engine's own rules.
class _Rig {
  final repair = SemanticsTreeRepair();
  final engine = EngineSemanticsTree();
  final gone = <int>{};
  final missing = <int>{};

  void send(Map<int, List<int>> update) {
    final plan = repair.plan({
      for (final MapEntry(:key, :value) in update.entries) key: _node(value),
    }, isAlive: (id) => !gone.contains(id));
    missing
      ..clear()
      ..addAll(plan.missing);
    if (plan.detach.isNotEmpty) engine.commit(plan.detach);
    engine.commit(plan.nodes);
    expect(engine.refusals, isEmpty);
  }
}

void main() {
  final binding = _RepairedBinding();

  setUp(() {
    binding
      ..engine = EngineSemanticsTree()
      ..stock = EngineSemanticsTree();
  });

  testWidgets('a slider on a page that fades in', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              PageRouteBuilder<void>(
                transitionDuration: const Duration(milliseconds: 200),
                transitionsBuilder: (_, animation, _, child) =>
                    FadeTransition(opacity: animation, child: child),
                pageBuilder: (_, _, _) => Scaffold(
                  body: Column(
                    children: [
                      const Text('Volume'),
                      Slider(value: 0.5, onChanged: (_) {}),
                      const Tooltip(message: 'Help', child: Text('About')),
                    ],
                  ),
                ),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(
      binding.stock.refusals,
      isNotEmpty,
      reason: 'once the framework is sound, the repair can go',
    );
    expect(binding.engine.refusals, isEmpty);
    final read = [
      for (final id in binding.engine.children.keys) binding.engine.labels[id],
    ].join('\n');
    for (final told in ['Volume', '50%', 'About']) {
      expect(read, contains(told));
    }
  });

  testWidgets('what floats over a page tells its place within its new parent', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: Text('Under')));
    final page = tester.element(find.text('Under'));
    for (var opened = 0; opened < 2; opened++) {
      showDialog<void>(
        context: page,
        builder: (_) =>
            AlertDialog(content: Slider(value: 0.5, onChanged: (_) {})),
      ).ignore();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }

      final engine = binding.engine;
      final owner = binding.renderViews.first.owner!.semanticsOwner!;
      var floating = 0;
      for (final MapEntry(key: parent, value: children)
          in engine.children.entries) {
        for (final id in children) {
          final node = owner.getSemanticsNode(id)!;
          if (node.getSemanticsData().traversalChildIdentifier == null) {
            continue;
          }
          floating++;
          expect(engine.sent[id]![#traversalParent], parent);
        }
      }
      expect(floating, greaterThan(0));
      expect(binding.hasScheduledFrame, isFalse, reason: 'asked only once');
      Navigator.of(page).pop();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
  });

  testWidgets('every field reaches the engine as the framework gave it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: [
            const Material(child: TextField(maxLength: 9)),
            Semantics(
              container: true,
              identifier: 'field',
              label: 'label',
              hint: 'hint',
              headingLevel: 2,
              link: true,
              linkUrl: Uri.parse('https://example.com'),
              role: ui.SemanticsRole.alert,
              controlsNodes: const {'other'},
              validationResult: ui.SemanticsValidationResult.invalid,
              hitTestBehavior: ui.SemanticsHitTestBehavior.opaque,
              localeForSubtree: const Locale('nl'),
              child: const SizedBox.square(dimension: 9),
            ),
          ],
        ),
      ),
    );
    await tester.pump();

    final given = binding.stock.sent;
    final told = {
      for (final id in binding.engine.children.keys)
        id: binding.engine.sent[id]!,
    };
    final special = told.values.singleWhere((f) => f[#identifier] == 'field');
    expect(special[#headingLevel], 2);
    expect(special[#role], ui.SemanticsRole.alert);
    expect(special[#hitTestBehavior], ui.SemanticsHitTestBehavior.opaque);
    for (final MapEntry(key: id, value: fields) in told.entries) {
      expect(
        {...fields}..remove(#childrenInTraversalOrder),
        {...given[id]!}..remove(#childrenInTraversalOrder),
      );
    }
  });

  testWidgets('words that were read as one and no longer are', (tester) async {
    final link = TapGestureRecognizer()..onTap = () {};
    addTearDown(link.dispose);
    Widget page({required bool merged}) => MaterialApp(
      home: _ReadAsOne(
        merged: merged,
        child: Text.rich(
          TextSpan(
            text: 'Read the ',
            children: [TextSpan(text: 'rules', recognizer: link)],
          ),
        ),
      ),
    );
    await tester.pumpWidget(page(merged: true));
    await tester.pumpWidget(page(merged: false));
    await tester.pump();

    expect(binding.stock.refusals, isNotEmpty);
    expect(binding.engine.refusals, isEmpty);
    expect([
      for (final id in binding.engine.children.keys) binding.engine.labels[id],
    ], contains('rules'));
  });

  testWidgets('each window gets its own nodes', (tester) async {
    final windows = [
      for (final id in [101, 102]) _Window(tester.view, id, binding),
    ];
    Future<void> show(String first, String second) => tester.pumpWidget(
      wrapWithView: false,
      ViewCollection(
        views: [
          for (final (i, words) in [first, second].indexed)
            View(
              view: windows[i],
              child: MaterialApp(home: Text(words)),
            ),
        ],
      ),
    );
    await show('general', 'camera');
    await show('general', 'screen');
    await show('quiet', 'screen');

    for (final (i, words) in ['quiet', 'screen'].indexed) {
      final tree = windows[i].tree;
      expect(tree.refusals, isEmpty);
      expect([
        for (final id in tree.children.keys) tree.labels[id],
      ], contains(words));
    }
  });

  test('a listed node the framework did not send again keeps its place', () {
    final rig = _Rig()
      ..send({
        0: [1, 2],
        1: [3],
        2: [],
        3: [4],
        4: [],
      })
      ..send({
        1: [],
        2: [3],
      });
    expect(rig.engine.children, {
      0: [1, 2],
      1: <int>[],
      2: [3],
      3: [4],
      4: <int>[],
    });
  });

  test('a node nobody lists waits until somebody does', () {
    final rig = _Rig()
      ..send({
        0: [1],
        1: [],
        9: [],
      });
    expect(rig.engine.children.keys, unorderedEquals([0, 1]));
    rig.send({
      1: [9],
    });
    expect(rig.engine.children[1], [9]);
  });

  test('a listed node never sent is asked for and left out until it comes', () {
    final rig = _Rig()
      ..send({
        0: [1, 2],
        1: [],
      });
    expect(rig.missing, {2});
    expect(rig.engine.children[0], [1]);
    rig.send({2: []});
    expect(rig.missing, isEmpty);
    expect(rig.engine.children[0], [1, 2]);
  });

  test('a node moves out of a subtree that moves as well', () {
    final rig = _Rig()
      ..send({
        0: [1],
        1: [2],
        2: [3],
        3: [4],
        4: [],
      })
      ..send({
        1: [11],
        11: [2, 12],
        2: [3],
        3: [],
        12: [4],
        4: [],
      });
    expect(rig.engine.children, {
      0: [1],
      1: [11],
      11: [2, 12],
      2: [3],
      3: <int>[],
      12: [4],
      4: <int>[],
    });
  });

  test('two parents listing one node leave it with one', () {
    final rig = _Rig()
      ..send({
        0: [1, 2],
        1: [3],
        2: [3],
        3: [],
      });
    final holding = rig.engine.children.values.where((c) => c.contains(3));
    expect(holding, hasLength(1));
  });
}
