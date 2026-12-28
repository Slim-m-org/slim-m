// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings, Invites on a small phone: the two-factor row's title is
/// read in full, at the normal text size and at 130 percent.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/routing/routes.dart';

import '../../ui_snapshot_support.dart';

const _title = 'Two-factor authentication';

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in ['phone-320', 'phone-portrait']) {
    for (final scale in [1.0, 1.3]) {
      testWidgets('the title is whole at $viewport, text x$scale', (
        tester,
      ) async {
        await renderSurface(
          tester,
          Routes.adminInvites,
          viewport,
          'dark',
          'totp-row-$viewport-${(scale * 100).round()}',
          textScaler: TextScaler.linear(scale),
          afterSettle: (tester) async {
            final title = tester.renderObject<RenderParagraph>(
              find.text(_title),
            );
            expect(title.didExceedMaxLines, isFalse);
          },
        );
      });
    }
  }
}
