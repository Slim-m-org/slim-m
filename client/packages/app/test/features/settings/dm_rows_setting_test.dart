// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Appearance row that chooses how many direct messages the rail shows.
library;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';

import 'themes_rig.dart';

void main() {
  testWidgets('says five by default, moves by keys to any number and to All, '
      'and keeps it', (tester) async {
    final rig = ThemesRig();
    await rig.open(tester, page: 'display');
    final label = find.text('Direct messages shown');
    await tester.ensureVisible(label);
    await settle(tester);
    expect(label, findsOneWidget);
    expect(
      find.text('How many recent conversations the channel list shows.'),
      findsOneWidget,
    );
    int chosen() => rig.container.read(railDmRowsControllerProvider);
    expect(chosen(), 5);

    final slider = find.bySemanticsLabel('Direct messages shown');
    await tester.tap(slider);
    await tester.pump();
    final tapped = chosen();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(chosen(), tapped + 1);

    await tester.drag(slider, const Offset(2000, 0));
    await tester.pump();
    expect(chosen(), railDmRowsAll);
    // The value, and the range's end label that keeps its place unseen.
    expect(find.text('All'), findsNWidgets(2));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(railDmRowsKey), railDmRowsAll);
  });

  for (final (stored, rows) in [
    ('many', railDmRows),
    (0, 1),
    (999, railDmRowsAll),
  ]) {
    test('a stored $stored restores as $rows', () async {
      SharedPreferences.setMockInitialValues({railDmRowsKey: stored});
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container.read(railDmRowsControllerProvider.notifier).restore();
      expect(container.read(railDmRowsControllerProvider), rows);
    });
  }
}
