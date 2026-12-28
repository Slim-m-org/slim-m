// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A select row's value goes under its label when the two do not fit beside each other.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_fonts.dart';

const _label = 'Who can join';
const _long = 'Anyone with the address';

Future<void> _pump(
  WidgetTester tester, {
  required double scale,
  String value = _long,
  String? description,
  String label = _label,
  bool isDefault = false,
}) async {
  tester.view.physicalSize = const Size(390, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(390, 800),
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(
          body: SettingsSectionCard(
            children: [
              SettingsSelectRow<int>(
                label: label,
                description: description,
                value: 0,
                choices: [
                  SettingsChoice(value: 0, label: value, isDefault: isDefault),
                  const SettingsChoice(value: 1, label: 'Nobody'),
                ],
                onChanged: (_) {},
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The words fit on their line, or go on to the next.
void _expectWhole(WidgetTester tester, String text) {
  final paragraph = tester.renderObject<RenderParagraph>(find.text(text));
  final needed = paragraph.getMaxIntrinsicWidth(double.infinity);
  final wraps =
      paragraph.maxLines == null && paragraph.overflow != TextOverflow.ellipsis;
  expect(
    wraps || paragraph.size.width >= needed - 0.5,
    isTrue,
    reason: '$text is cut: ${paragraph.size.width} of $needed',
  );
}

bool _isUnder(WidgetTester tester, String value) =>
    tester.getTopLeft(find.text(value)).dy >=
    tester.getBottomLeft(find.text(_label)).dy;

void main() {
  setUpAll(loadRealFonts);

  for (final isDefault in [false, true]) {
    for (final scale in [1.0, 1.15, 1.3, 1.6, 2.0]) {
      testWidgets('nothing is cut at $scale, default $isDefault', (
        tester,
      ) async {
        await _pump(tester, scale: scale, isDefault: isDefault);
        _expectWhole(tester, _label);
        _expectWhole(tester, _long);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('a label longer than the row wraps above its value', (
    tester,
  ) async {
    const label = 'Who may read what was said before they came in';
    await _pump(tester, scale: 1.6, label: label);
    _expectWhole(tester, _long);
    expect(tester.takeException(), isNull);
    expect(
      tester.getTopLeft(find.text(_long)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text(label)).dy),
    );
  });

  testWidgets('a value that fits stays beside its label', (tester) async {
    await _pump(tester, scale: 1);
    expect(_isUnder(tester, _long), isFalse);
    await _pump(tester, scale: 1.3, value: 'Nobody else');
    expect(_isUnder(tester, 'Nobody else'), isFalse);
  });

  testWidgets('a value with no room starts where its label starts', (
    tester,
  ) async {
    await _pump(tester, scale: 1.6);
    expect(_isUnder(tester, _long), isTrue);
    expect(
      tester.getTopLeft(find.text(_long)).dx,
      tester.getTopLeft(find.text(_label)).dx,
    );
  });

  testWidgets('a described row puts it last, under the description', (
    tester,
  ) async {
    const description = 'How a new account comes in.';
    await _pump(tester, scale: 1.3, description: description);
    _expectWhole(tester, _long);
    expect(
      tester.getTopLeft(find.text(_long)).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(find.text(description)).dy),
    );
  });
}
