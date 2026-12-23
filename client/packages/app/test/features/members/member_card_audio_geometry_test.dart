// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The card's call audio block shares one left edge and one slider column with the rows below it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/widgets/member_profile.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/member_card_rig.dart';
import '../../ui_snapshot_support.dart' show loadRealFonts;

Finder _slider(String label) =>
    find.byWidgetPredicate((w) => w is AppSlider && w.semanticLabel == label);

Finder _rowIcon(String label) => find
    .descendant(
      of: find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate(
          (w) => w is AppMenuItem && w.label == label,
        ),
      ),
      matching: find.byWidgetPredicate((w) => w is Icon && w.size == 16),
    )
    .first;

void main() {
  setUpAll(loadRealFonts);

  for (final (name, compact, size) in [
    ('popover', false, const Size(800, 2400)),
    ('phone', true, const Size(390, 2400)),
  ]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('$name at text scale $scale', (tester) async {
        final rig = MemberCardRig(sharing: true);
        await rig.pumpCard(
          tester,
          compact: compact,
          size: size,
          textScale: scale,
        );
        await rig.joinCall(tester);

        final edge = tester.getRect(_rowIcon('Mute for me')).left;
        for (final finder in [
          find.text('Volume for you'),
          find.text('Stream volume'),
          _rowIcon('Mute stream sound'),
          _rowIcon('Notify me off hours'),
        ]) {
          expect(tester.getRect(finder).left, moreOrLessEquals(edge));
        }

        final voice = tester.getRect(_slider('Volume for you'));
        final screen = tester.getRect(_slider('Stream volume'));
        expect(screen.left, moreOrLessEquals(voice.left));
        expect(screen.right, moreOrLessEquals(voice.right));
        if (scale == 1.0) {
          for (final label in ['Volume for you', 'Stream volume']) {
            expect(
              tester.getRect(find.text(label)).center.dy,
              moreOrLessEquals(
                tester.getRect(_slider(label)).center.dy,
                epsilon: 1,
              ),
              reason: 'title and slider share a line',
            );
          }
        }
        final percents = find.text('100%');
        expect(percents, findsNWidgets(2));
        expect(
          tester.getRect(percents.first).right,
          moreOrLessEquals(tester.getRect(percents.last).right),
        );
        expect(tester.takeException(), isNull);
        await rig.leave(tester);
      });
    }
  }

  testWidgets('a card with both sliders fits a 720 high window', (
    tester,
  ) async {
    final rig = MemberCardRig(sharing: true, permissions: modPerms);
    await rig.pumpCard(tester, size: const Size(1280, 720));
    await rig.joinCall(tester);
    final top = tester
        .getRect(
          find.byWidgetPredicate(
            (w) => w is MemberProfileBody && w.profile.id == bot.id,
          ),
        )
        .top;
    final bottom = tester.getRect(find.text('Block')).bottom;
    expect(bottom - top, lessThanOrEqualTo(720));
    await rig.leave(tester);
  });
}
