// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings, Joining on a small phone: the joining rows' titles are
/// read in full, at the normal text size and at 130 percent.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/routing/routes.dart';

import '../../ui_snapshot_support.dart';

const _titles = [
  'Who can join',
  'New account limits',
  'Check for banned people',
  'Two-factor authentication',
];

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in ['phone-320', 'phone-portrait']) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('every title is whole at $viewport, text x$scale', (
        tester,
      ) async {
        await renderSurface(
          tester,
          Routes.adminJoining,
          viewport,
          'dark',
          'totp-row-$viewport-${(scale * 100).round()}',
          textScaler: TextScaler.linear(scale),
          afterSettle: (tester) async {
            for (final title in _titles) {
              final paragraph = tester.renderObject<RenderParagraph>(
                find.text(title),
              );
              expect(paragraph.didExceedMaxLines, isFalse, reason: title);
            }
          },
        );
      });
    }
  }
}
