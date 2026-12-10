// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A finger tap opens any cell of a board that also answers a long press,
/// the corners and the bottom row included.
///
/// Mouse taps are what a Linux test sends by default, so these drive the
/// pointers as touch.
library;

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/modules/widgets/module_scene.dart';
import 'package:slimm_app/src/features/modules/widgets/module_scene_view.dart';
import 'package:slimm_design_system/design_system.dart';

const _cols = 9;
const _boardKey = Key('board');

final _board = jsonEncode({
  r'$slim': 'scene/1',
  'width': 100,
  'height': 100,
  'ops': [
    {
      'op': 'cells',
      'cols': _cols,
      'rows': _cols,
      'data': '0' * (_cols * _cols),
      'palette': ['sunken'],
      'tap': 'dig',
      'alt': 'flag',
    },
  ],
  'state': 's',
  'live': true,
});

void main() {
  testWidgets('a touch tap opens every cell, edges and corners included', (
    tester,
  ) async {
    final actions = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              key: _boardKey,
              width: 360,
              child: ModuleSceneView(
                initial: parseModuleScene(_board)!,
                runCommand: (input) async {
                  actions.add(jsonDecode(input)['action'] as String);
                  return api.RunModuleCommandResult(ok: true, output: _board);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // The frame draws a 1px border and rounds its corners.
    final origin =
        tester.getTopLeft(find.byKey(_boardKey)) + const Offset(1, 1);
    const cell = 358 / _cols;
    final expected = <String>[];
    for (var row = 0; row < _cols; row++) {
      for (var col = 0; col < _cols; col++) {
        final inset = (row + col).isEven ? 10.0 : cell - 10;
        final at = origin + Offset(col * cell + inset, row * cell + inset);
        final touch = await tester.startGesture(
          at,
          kind: PointerDeviceKind.touch,
        );
        await touch.up();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        expected.add('dig:$row,$col');
      }
    }
    await tester.pump(const Duration(seconds: 1));
    expect(actions, expected);
  });
}
