// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The close button's tooltip opens above the header, never over the caption or first field.
library;

import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

const _caption = 'Ask an admin of Hearth for a reset code.';

Widget _body({Widget? trailing}) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppSheetHeader(
          'Reset your password',
          caption: _caption,
          trailing: trailing,
        ),
        const SizedBox(key: Key('field'), height: 120, width: double.infinity),
      ],
    );

Future<void> _open(WidgetTester tester, Widget body, double height) async {
  tester.view.physicalSize = Size(1280, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppSheet<void>(context, builder: (_) => body),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

void _expectClear(WidgetTester tester) {
  final tip = tester.getRect(find.text('Close'));
  expect(tip.overlaps(tester.getRect(find.text(_caption))), isFalse);
  expect(tip.overlaps(tester.getRect(find.byKey(const Key('field')))), isFalse);
}

void main() {
  for (final (name, body) in <(String, Widget)>[
    ('the header\'s own close button', _body()),
    (
      'a header with its own trailing',
      _body(trailing: const AppSheetCloseButton())
    ),
  ]) {
    for (final height in [900.0, 500.0]) {
      testWidgets('$name, by hover, ${height.toInt()} high', (tester) async {
        await _open(tester, body, height);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(find.bySemanticsLabel('Close')));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        _expectClear(tester);
      });

      testWidgets('$name, by keyboard, ${height.toInt()} high', (tester) async {
        await _open(tester, body, height);
        for (var i = 0; i < 4 && find.text('Close').evaluate().isEmpty; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump(const Duration(seconds: 1));
        }
        _expectClear(tester);
      });
    }
  }
}
