// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Dragging or tapping the conversation closes the composer's photo, emoji or
/// GIF panel, the way it already puts the keyboard away.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/providers/composer_panel.dart';

import '../../channel_history_harness.dart';

void main() {
  for (final (name, act) in [
    (
      'dragging',
      (WidgetTester t) => t.drag(find.text('message 38'), const Offset(0, 120)),
    ),
    ('tapping', (WidgetTester t) => t.tap(find.text('message 38'))),
  ]) {
    testWidgets('$name the conversation closes the open panel', (tester) async {
      final seqs = [for (var seq = 1; seq <= 40; seq++) seq];
      final h = await mountChannel(tester, serverSeqs: seqs, seededSeqs: seqs);
      final panel = composerPanelProvider('c1');
      h.container.read(panel.notifier).state = const ComposerPanelRequest(
        ComposerPanel.photos,
      );
      await flush(tester);
      expect(h.container.read(panel), isNotNull);

      await act(tester);
      await flush(tester);

      expect(h.container.read(panel), isNull);

      // The local store's streams close on a timer, which has to run out before the test ends.
      await tester.pumpWidget(const SizedBox());
      await flush(tester);
    });
  }
}
