// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A card row with a labelled button keeps its words readable on a small phone:
/// the button moves under them rather than squeezing them into a column.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_detail_row.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

/// The card's width inside a 320dp window.
const _cardWidth = 288.0;

Future<void> _pump(WidgetTester tester, double scale, Widget row) =>
    tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        builder: (context, child) => MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: child!,
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: SizedBox(width: _cardWidth, child: row),
          ),
        ),
      ),
    );

double _textWidth(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(find.text(text)).constraints.maxWidth;

void main() {
  setUpAll(loadRealFonts);

  for (final scale in [1.0, 1.3, 2.0]) {
    testWidgets('the words get the row at text x$scale', (tester) async {
      await _pump(
        tester,
        scale,
        SettingsDetailRow(
          icon: AppIcons.shield,
          title: 'Two-factor authentication',
          badge: const AppBadge(variant: AppBadgeVariant.warn, label: 'Off'),
          detail: 'Changing it signs out your other devices.',
          trailing: AppButton(label: 'Turn on', onPressed: () {}),
        ),
      );
      final title = tester.renderObject<RenderParagraph>(
        find.text('Two-factor authentication'),
      );
      expect(title.didExceedMaxLines, isFalse);
      expect(
        _textWidth(tester, 'Changing it signs out your other devices.'),
        greaterThan(180),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a badged title stays whole with nothing or a toggle beside it', (
    tester,
  ) async {
    for (final row in [
      const SettingsDetailRow(
        icon: AppIcons.shield,
        title: 'Two-factor authentication',
        badge: AppBadge(variant: AppBadgeVariant.role, label: 'On'),
        detail: 'On.',
      ),
      SettingsDetailRow(
        title: 'Require fingerprint or screen lock',
        detail: 'Uses your device passcode if biometrics fail.',
        trailing: AppToggle(value: false, onChanged: (_) {}),
      ),
    ]) {
      await _pump(tester, 1, row);
      final title = tester.renderObject<RenderParagraph>(find.text(row.title));
      expect(title.didExceedMaxLines, isFalse, reason: row.title);
      expect(tester.takeException(), isNull);
    }
  });
}
