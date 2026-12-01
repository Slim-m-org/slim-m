// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first-call "Mic: ..." bubble takes its own row above the dock, so it never covers a tile's name label or the tile.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_dock_hint.dart';
import 'package:slimm_app/src/features/voice/widgets/call_participant_tiles.dart';
import 'package:slimm_app/src/widgets/floating_dock_card.dart';

import '../../support/call_screen_phone_harness.dart';
import '../settings/home_shell_harness.dart' show teardown;

bool _overlaps(Rect a, Rect b) {
  final i = a.intersect(b);
  return i.width > 0 && i.height > 0;
}

void main() {
  for (final (name, size) in const [
    ('1280x800', Size(1280, 800)),
    ('390x844', Size(390, 844)),
  ]) {
    testWidgets('the mic bubble covers no tile or tile label at $name', (
      tester,
    ) async {
      final s = await pumpCallScreen(
        tester,
        size,
        share: false,
        bots: false,
        firstCall: true,
      );
      await tester.pump(const Duration(milliseconds: 400));

      final bubble = find.byKey(DockHintAnchor.bubbleKey);
      expect(bubble, findsOneWidget, reason: 'the first-call cue is showing');
      final bubbleRect = tester.getRect(bubble);
      final tiles = find.bySubtype<CallParticipantTile>();
      expect(tiles, findsWidgets);
      for (final tile in tiles.evaluate()) {
        final rect = tester.getRect(find.byWidget(tile.widget));
        expect(_overlaps(bubbleRect, rect), isFalse, reason: 'tile $rect');
      }
      final labels = find.descendant(
        of: tiles,
        matching: find.bySubtype<Text>(),
      );
      expect(labels, findsWidgets);
      for (final label in labels.evaluate()) {
        final rect = tester.getRect(find.byWidget(label.widget));
        expect(_overlaps(bubbleRect, rect), isFalse, reason: 'label $rect');
      }
      final card = tester.getRect(find.bySubtype<FloatingDockCard>().first);
      expect(bubbleRect.bottom, lessThanOrEqualTo(card.top));

      await teardown(tester, s.container, s.db);
    });
  }
}
