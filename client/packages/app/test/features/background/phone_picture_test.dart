// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture theme on a phone, by the pixels painted: the picture is behind
/// the conversation too, and stays there while one channel replaces another.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/providers/threads.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../snapshots/ui_snapshot_themes_fixture.dart';
import '../../support/painted_pixels.dart';
import '../../support/phone_theme_rig.dart';

/// The edge of a channel with no messages, where only the pane itself paints.
const _gutter = Rect.fromLTWH(0, 140, 6, 480);

/// The same edge inside a page's own bar.
const _header = Rect.fromLTWH(0, 50, 6, 44);

void main() {
  for (final id in ['low-orbit', 'heather']) {
    testWidgets('$id shows behind the conversation', (tester) async {
      await onPhone(tester, officialSlot(id), '/channels/c-empty', (_) async {
        final painted = await PaintedPixels.read(tester);
        expect(painted.colours(_gutter), greaterThan(40));
      });
    });
  }

  for (final id in ['low-orbit', 'heather']) {
    testWidgets('$id shows behind a thread', (tester) async {
      await onPhone(tester, officialSlot(id), '/thread/c-thread', (_) async {
        final painted = await PaintedPixels.read(tester);
        expect(painted.colours(_gutter), greaterThan(40));
        expect(painted.colours(_header), greaterThan(10));
      });
    });

    testWidgets('$id shows behind a thread docked beside its chat', (
      tester,
    ) async {
      const size = Size(1440, 900);
      await onPhone(tester, officialSlot(id), '/channels/c-general', (
        rig,
      ) async {
        rig.container.read(dockedThreadsProvider.notifier).state = const {
          'c-general': 'c-thread',
        };
        await settlePhone(tester);
        final painted = await PaintedPixels.read(tester);
        const pane = Rect.fromLTWH(1440 - 5, 140, 4, 480);
        expect(painted.colours(pane), greaterThan(40));
      }, size: size);
    });
  }

  testWidgets('a plain theme paints one colour behind a thread', (
    tester,
  ) async {
    await onPhone(tester, officialSlot('fig'), '/thread/c-thread', (_) async {
      final painted = await PaintedPixels.read(tester);
      expect(painted.colours(_gutter), 1);
    });
  });

  testWidgets('a plain theme paints one colour there', (tester) async {
    await onPhone(tester, officialSlot('fig'), '/channels/c-empty', (_) async {
      final painted = await PaintedPixels.read(tester);
      expect(painted.colours(_gutter), 1);
    });
  });

  testWidgets('a theme with a picture remounts nothing', (tester) async {
    await onPhone(tester, officialSlot('fig'), '/channels/c-empty', (
      rig,
    ) async {
      Element composer() => tester.element(find.text('Message #empty'));
      final before = composer();
      await rig.container
          .read(themeSelectionProvider.notifier)
          .pick(officialSlot('low-orbit'));
      await settlePhone(tester);
      final painted = await PaintedPixels.read(tester);
      expect(painted.colours(_gutter), greaterThan(40));
      expect(composer(), same(before));
    });
  });

  testWidgets('switching channels never takes the picture away', (
    tester,
  ) async {
    await onPhone(tester, officialSlot('low-orbit'), '/channels/c-empty', (
      rig,
    ) async {
      final atRest = (await PaintedPixels.read(tester)).mean(_gutter);
      rig.router.go('/channels/c-design');
      await tester.pump();
      for (
        var t = Duration.zero;
        t <= AppMotion.base * 1.2;
        t += const Duration(milliseconds: 20)
      ) {
        final now = (await PaintedPixels.read(tester)).mean(_gutter);
        expect(
          PaintedPixels.distance(now, atRest),
          lessThan(1),
          reason: '$t into the switch',
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    });
  });
}
