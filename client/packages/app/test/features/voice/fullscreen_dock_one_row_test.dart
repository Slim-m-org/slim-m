// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The full screen dock keeps its call controls on one row down to the
/// narrowest phone, "..." among them rather than on a row of its own.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_leave_button.dart';
import 'package:slimm_app/src/features/voice/widgets/voice_call_controls.dart';
import 'package:slimm_design_system/design_system.dart' show AppIcons;

import '../../support/fullscreen_menu_rig.dart';

void main() {
  for (final pinned in [true, false]) {
    testWidgets('one row from 320 wide up, soundboard pinned=$pinned', (
      tester,
    ) async {
      await openMenuView(tester, window: const Size(390, 844), pinned: pinned);
      for (var width = 320.0; width <= 700; width += 10) {
        tester.view.physicalSize = Size(width, 844);
        await settleMenu(tester);
        expect(tester.takeException(), isNull, reason: '$width');
        // The call's own row: a bot's controls are a row of their own, and leave stands beside both.
        final buttons = {
          for (final element
              in find
                  .descendant(
                    of: find.bySubtype<CallControls>(),
                    matching: find.bySubtype<CallDockButton>(),
                  )
                  .evaluate())
            (element.widget as CallDockButton).icon: tester.getRect(
              find.byElementPredicate((e) => e == element),
            ),
        };
        expect(
          {for (final rect in buttons.values) rect.center.dy.round()},
          hasLength(1),
          reason: '$width: the call controls are one row',
        );
        expect(buttons, contains(AppIcons.mic), reason: '$width');
        expect(buttons, contains(AppIcons.moreHorizontal), reason: '$width');
        final leave = tester.getRect(find.bySubtype<CallLeaveButton>());
        expect(leave.right, lessThanOrEqualTo(width), reason: '$width');
        for (final rect in buttons.values) {
          expect(rect.left, greaterThanOrEqualTo(0), reason: '$width');
          expect(rect.right, lessThanOrEqualTo(leave.left), reason: '$width');
        }
      }
    });
  }
}
