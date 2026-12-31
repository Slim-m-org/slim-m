// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The list and the notices with many hands, long names and large text on small screens.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/providers/own_hand.dart';
import 'package:slimm_app/src/features/voice/providers/raised_hands.dart';
import 'package:slimm_app/src/features/voice/widgets/raised_hand_notices.dart';
import 'package:slimm_app/src/features/voice/widgets/raised_hands_list.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';
import '../../support/fake_api.dart';
import 'raised_hand_rig.dart';

class _Notice extends ConsumerWidget {
  const _Notice();

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ownHandNotice(ref)?.child ??
      handNewsNotice(ref)?.child ??
      const SizedBox.shrink();
}

void main() {
  for (final (size, count, scale) in const [
    (Size(320, 568), 9, 1.0),
    (Size(375, 667), 12, 1.0),
    (Size(390, 844), 12, 1.0),
    (Size(390, 844), 12, 2.0),
    (Size(390, 844), 16, 1.0),
    (Size(390, 844), 18, 1.0),
    (Size(390, 844), 20, 1.0),
    (Size(568, 320), 5, 1.0),
    (Size(1280, 800), 25, 1.0),
  ]) {
    testWidgets('$count hands can all be reached at $size, text x$scale', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final rig = HandRig();
      await pumpInApp(
        tester,
        const RaisedHandsChip(channelId: handCall),
        overrides: [
          ...rig.overrides,
          mayLowerHandsProvider.overrideWith((ref, _) => true),
        ],
        settle: false,
      );
      rig.others([
        for (var i = 0; i < count; i++) handPerson('Person $i', hand: i + 1),
      ]);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(raisedHandsChipKey));
      await pumpFrames(tester);
      final all = find.text('Lower all hands');
      final overflow = tester.takeException();
      await tester.ensureVisible(all);
      await pumpFrames(tester);
      expect(overflow, isNull);
      expect(tester.getRect(all).bottom, lessThanOrEqualTo(size.height));
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('the sheet keeps one left edge and clears its foot, x$scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final rig = HandRig();
      await pumpInApp(
        tester,
        const RaisedHandsChip(channelId: handCall),
        overrides: [
          ...rig.overrides,
          mayLowerHandsProvider.overrideWith((ref, _) => true),
        ],
        settle: false,
      );
      rig.others([
        for (var i = 0; i < 3; i++) handPerson('Person $i', hand: i + 1),
      ]);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(raisedHandsChipKey));
      await pumpFrames(tester);

      await tester.ensureVisible(find.text('Lower all hands'));
      await pumpFrames(tester);
      final title = tester.getRect(find.text('Raised hands'));
      final number = tester.getRect(
        find
            .ancestor(
              of: find.text('1'),
              matching: find.byWidgetPredicate(
                (w) => w is SizedBox && w.width == AppSpacing.s16,
              ),
            )
            .first,
      );
      final all = tester.getRect(find.text('Lower all hands'));
      expect(number.left, title.left);
      expect(all.left, title.left);
      expect(844 - all.bottom, greaterThanOrEqualTo(12));
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('Keep it up fits at 320 wide, text x$scale', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final rig = HandRig();
      final container = await pumpInApp(
        tester,
        const Column(
          children: [
            _Notice(),
            RaisedHandsChip(channelId: handCall),
          ],
        ),
        overrides: [
          ...rig.overrides,
          mayLowerHandsProvider.overrideWith((ref, _) => true),
        ],
        settle: false,
      );
      await container
          .read(ownHandProvider.notifier)
          .set(handCall, raised: true);
      rig.others([
        for (var i = 0; i < 12; i++)
          handPerson('Bartholomew Longfellow the $i', hand: i + 1),
      ]);
      rig.speak(true);
      await tester.pump(kHandAnsweredAfter);
      await tester.pump();
      expect(
        find.text('Keep it up').evaluate().length +
            find.byTooltip('Keep it up').evaluate().length,
        greaterThan(0),
      );
      expect(tester.takeException(), isNull);
      container.read(ownHandProvider.notifier).keepUp();
      rig.voice.hangUp();
      await tester.pump(const Duration(seconds: 20));
    });
  }
}
