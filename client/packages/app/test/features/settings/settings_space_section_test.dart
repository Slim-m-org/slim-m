// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space settings screen must be gated on what `GET /me` actually
/// reports, not shown and left to answer 403: a caller with none of the
/// gating bits sees a reason and no row. What each bit opens is
/// `space_settings_pages_test.dart`.
///
/// Where personal and Space settings sit relative to each other, and that
/// neither leaks into the other, is `settings_taxonomy_test.dart`. Which
/// entry point reaches which screen, and that the rail hides the Space menu
/// entirely under the same gating, is `settings_entry_points_test.dart`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_notice.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_harness.dart';

void main() {
  setUpAll(mockAppVersion);

  testWidgets('an ordinary member with none of the gating bits sees a stated '
      'reason and not one gated row', (tester) async {
    await pumpSpaceSettings(tester, 0);

    expect(
      find.byType(SettingsNotice),
      findsOneWidget,
      reason:
          'this used to render nothing at all, which is a bare app bar over '
          'a blank page; see decision 0013',
    );
    expect(find.byType(AppListRow), findsNothing);
  });

  /// The screen used to zero out its own padding, which sat its bare rows
  /// flush against the edges of the content column - a tighter margin than
  /// any personal settings pane, whose `ListView` keeps the scaffold's
  /// default `s16` on every side. An embedded pane inherits that default
  /// through `SettingsPane.padding`; pinned on one that does not override it,
  /// since nothing else here would fail if the default regressed to zero.
  testWidgets('an embedded pane keeps the same outer padding a personal '
      'settings pane uses, not zero', (tester) async {
    await pumpSpaceSettings(tester, allPermissionBits);
    await tester.tap(find.text('Calls'));
    await tester.pumpAndSettle();

    final paneList = find.descendant(
      of: find.byType(AppFadeIn),
      matching: find.byType(ListView),
    );
    final listView = tester.widget<ListView>(paneList);
    // The 24 top inset sits above the pinned heading, not inside the list.
    expect(listView.padding, const EdgeInsets.fromLTRB(32, 0, 32, 40));
  });
}
