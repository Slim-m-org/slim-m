// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings on a small phone: the titles of Joining and Signing in are
/// read in full, at the normal text size and at 130 percent.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/space_panes.dart';

import '../../support/async_wait.dart';
import '../../ui_snapshot_support.dart';

const _titles = {
  SpacePane.joining: [
    'Who can join',
    'New account limits',
    'Check for banned people',
  ],
  SpacePane.signingIn: ['Two-factor authentication'],
};

void main() {
  setUpAll(loadRealFonts);

  for (final viewport in ['phone-320', 'phone-portrait']) {
    for (final scale in [1.0, 1.3]) {
      for (final MapEntry(key: pane, value: titles) in _titles.entries) {
        testWidgets(
          'every title of $pane is whole at $viewport, text x$scale',
          (tester) async {
            await renderSurface(
              tester,
              Routes.spaceSettingsPane(pane),
              viewport,
              'dark',
              '$pane-rows-$viewport-${(scale * 100).round()}',
              textScaler: TextScaler.linear(scale),
              afterSettle: (tester) async {
                if (pane == SpacePane.joining) {
                  await tester.ensureVisible(find.text('More checks'));
                  await tester.tap(find.text('More checks'));
                  await pumpFrames(tester, frames: 20);
                }
                for (final title in titles) {
                  final paragraph = tester.renderObject<RenderParagraph>(
                    find.text(title),
                  );
                  expect(paragraph.didExceedMaxLines, isFalse, reason: title);
                }
              },
            );
          },
        );
      }
    }
  }
}
