// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A scene text field keeps its browser text input across a submit.
///
/// Done unfocuses a field and the refocus afterwards reopens the input
/// connection outside the key event, which a web build does not honour: the
/// field looked focused and swallowed every keystroke until it was refocused.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/widgets/module_scene.dart';
import 'package:slimm_app/src/features/modules/widgets/module_scene_view.dart';
import 'package:slimm_design_system/design_system.dart';

const _scene = {
  r'$slim': 'scene/1',
  'width': 100,
  'height': 100,
  'ops': [
    {'op': 'input', 'x': 21, 'y': 80, 'w': 58, 'submit': 'guess'},
  ],
};

void main() {
  testWidgets('a submit never closes the field\'s input connection', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: SizedBox(
            width: 500,
            child: ModuleSceneView(
              initial: parseModuleScene(jsonEncode(_scene))!,
              runCommand: (_) async => api.RunModuleCommandResult(
                ok: true,
                output: jsonEncode(_scene),
              ),
            ),
          ),
        ),
      ),
    );
    final field = find.bySemanticsLabel('Scene input');
    await tester.tap(field);
    await tester.pump();
    tester.testTextInput.log.clear();

    await tester.enterText(field, 'crane');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.pump();

    final closed = tester.testTextInput.log.where(
      (c) => c.method == 'TextInput.clearClient',
    );
    expect(closed, isEmpty);
    expect(tester.testTextInput.isVisible, isTrue);
    handle.dispose();
  });
}
