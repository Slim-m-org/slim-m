// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A text box whose placement fails reopens its editor with the typed text,
/// and a second placement while one saves says so instead of vanishing.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_app/src/features/canvas/screens/canvas_engine.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_ops_controller.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_quick_placement.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_text_tool.dart';
import 'package:slimm_app/src/features/canvas/widgets/canvas_text_editor.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_test_support/slimm_test_support.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

class _FakeOps implements CanvasOpsController {
  _FakeOps(this.document);

  @override
  final CanvasDocument document;

  @override
  bool Function(String objectId) get isLocked =>
      (_) => false;

  @override
  bool deletedHere(String id) => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeEngine implements CanvasEngine {
  _FakeEngine(this.document) : ops = _FakeOps(document);

  @override
  final CanvasDocument document;
  final errors = <String>[];

  @override
  final CanvasOpsController ops;

  @override
  String? get error => null;

  @override
  void reportError(String? message) => errors.add(message ?? '');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CanvasQuickPlacement _placement(CanvasDocument document, int status) =>
    CanvasQuickPlacement(
      client: testApi(
        (request) async => http.Response('{"error":"no"}', status),
      ),
      channelId: 'c1',
      document: document,
      timedOutUntil: () => null,
    );

void main() {
  testWidgets('a failed text placement reopens the editor with the text', (
    tester,
  ) async {
    final document = CanvasDocument();
    final engine = _FakeEngine(document);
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
    late final CanvasTextTool tool;
    tool = CanvasTextTool(
      engine: engine,
      placement: () => _placement(document, 409),
      ref: ref,
      currentTool: () => CanvasTool.text,
      changed: ([mutate]) => mutate?.call(),
      onPlaced: (_, _) {},
      focusBoard: () {},
      spectating: () => false,
      typing: () => tool.draft != null,
      onIdle: () {},
    );
    const at = Offset(40, 50);
    tool.place(at);
    final editor = tool.editor(onEscape: () {})! as CanvasTextEditor;

    await tester.runAsync(() async {
      editor.onSave(editor.initial.copyWith(text: 'a long paragraph'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });

    final reopened = tool.editor(onEscape: () {});
    expect(tool.draft, at);
    expect((reopened! as CanvasTextEditor).initial.text, 'a long paragraph');
    expect(engine.errors, isNotEmpty);
  });

  testWidgets(
    'a failed placement waits for the box being typed, then returns',
    (tester) async {
      final document = CanvasDocument();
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
      late final CanvasTextTool tool;
      tool = CanvasTextTool(
        engine: _FakeEngine(document),
        placement: () => _placement(document, 409),
        ref: ref,
        currentTool: () => CanvasTool.text,
        changed: ([mutate]) => mutate?.call(),
        onPlaced: (_, _) {},
        focusBoard: () {},
        spectating: () => false,
        typing: () => tool.draft != null,
        onIdle: () {},
      );
      Widget? open() => tool.editor(onEscape: () {});
      tool.place(const Offset(40, 50));
      final first = open()! as CanvasTextEditor;

      await tester.runAsync(() async {
        first.onSave(first.initial.copyWith(text: 'first box'));
        tool.place(const Offset(300, 300));
        await Future<void>.delayed(const Duration(milliseconds: 500));
      });

      expect(tool.draft, const Offset(300, 300));
      tool.cancelDraft();
      expect(tool.draft, const Offset(40, 50));
      expect((open()! as CanvasTextEditor).initial.text, 'first box');
    },
  );

  testWidgets('placing again keeps a refused box that reopened with its text', (
    tester,
  ) async {
    final document = CanvasDocument();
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
    late final CanvasTextTool tool;
    tool = CanvasTextTool(
      engine: _FakeEngine(document),
      placement: () => _placement(document, 409),
      ref: ref,
      currentTool: () => CanvasTool.text,
      changed: ([mutate]) => mutate?.call(),
      onPlaced: (_, _) {},
      focusBoard: () {},
      spectating: () => false,
      typing: () => tool.draft != null,
      onIdle: () {},
    );
    Widget? open() => tool.editor(onEscape: () {});
    tool.place(const Offset(40, 50));
    final first = open()! as CanvasTextEditor;
    await tester.runAsync(() async {
      first.onSave(first.initial.copyWith(text: 'kept text'));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    expect(tool.draft, const Offset(40, 50));

    tool.place(const Offset(300, 300));

    expect(tool.draft, const Offset(40, 50));
    expect((open()! as CanvasTextEditor).initial.text, 'kept text');
  });

  testWidgets('saving an edit to a placed box reopens the waiting box', (
    tester,
  ) async {
    final document = CanvasDocument()
      ..applyPlaced(
        const CanvasStrokeInput(
          id: 't',
          seq: 1,
          zIndex: 1,
          x: 500,
          y: 500,
          w: 100,
          h: 40,
          points: [],
          width: 0,
          colorKey: 'blue',
          kind: CanvasObjectKind.text,
          text: 'placed',
          textSize: 'medium',
        ),
      );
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
    late final CanvasTextTool tool;
    tool = CanvasTextTool(
      engine: _FakeEngine(document),
      placement: () => _placement(document, 409),
      ref: ref,
      currentTool: () => CanvasTool.text,
      changed: ([mutate]) => mutate?.call(),
      onPlaced: (_, _) {},
      focusBoard: () {},
      spectating: () => false,
      typing: () => tool.active,
      onIdle: () {},
    );
    tool.place(const Offset(40, 50));
    final first = tool.editor(onEscape: () {})! as CanvasTextEditor;
    await tester.runAsync(() async {
      first.onSave(first.initial.copyWith(text: 'waiting'));
      tool.edit('t');
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    expect(tool.draft, isNull);

    final edit = tool.editor(onEscape: () {})! as CanvasTextEditor;
    edit.onSave(edit.initial);

    expect(tool.draft, const Offset(40, 50));
  });

  test(
    'a second placement while one saves reports instead of vanishing',
    () async {
      final gate = Completer<http.Response>();
      final placement = CanvasQuickPlacement(
        client: testApi((request) => gate.future),
        channelId: 'c1',
        document: CanvasDocument(),
        timedOutUntil: () => null,
      );
      final messages = <String>[];
      const offer = api.CanvasTileOffer(moduleId: 'm', tile: 't');

      unawaited(placement.placeModuleTile(Offset.zero, offer, onError: (_) {}));
      final second = await placement.placeModuleTile(
        const Offset(300, 300),
        offer,
        onError: messages.add,
      );

      expect(second, isNull);
      expect(messages, ['Still saving the last item.']);
      gate.complete(http.Response('{"error":"no"}', 409));
    },
  );
}
