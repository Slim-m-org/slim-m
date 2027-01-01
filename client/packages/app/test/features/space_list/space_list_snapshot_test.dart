// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Captures of the question, the switcher and the setting, in both themes.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_providers.dart';
import 'package:slimm_app/src/features/space_list/widgets/space_list_question.dart';
import 'package:slimm_app/src/features/space_list/widgets/space_list_section.dart';

import '../../ui_snapshot_support.dart';
import 'space_list_app_rig.dart';
import 'space_list_rig.dart' show games, listOf, password;

const _viewports = {'desktop': Size(1400, 880), 'phone': Size(390, 844)};

const _setting = SingleChildScrollView(
  padding: EdgeInsets.all(16),
  child: SpaceListSection(),
);

void main() {
  setUpAll(loadRealFonts);

  for (final MapEntry(key: name, value: size) in _viewports.entries) {
    for (final dark in [false, true]) {
      final suffix = '${name}_${dark ? 'dark' : 'light'}';

      testWidgets('the question, $suffix', (tester) async {
        final app = await SpaceListApp.start(tester, on: false, size: size);
        await app.first.plant(listOf([games]), userId: 'ann');
        await app.show(
          tester,
          const SpaceListQuestionGate(child: SizedBox.expand()),
          dark: dark,
          boundary: snapshotBoundary,
        );
        noteSignedIn(
          app.containerOf(firstOrigin).read,
          username: 'ann',
          password: password,
        );
        await app.settle(tester);
        expect(find.text('Show them'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await writeSnapshot(tester, 'space_list_question_$suffix');
      });

      testWidgets('the switcher after a removal elsewhere, $suffix', (
        tester,
      ) async {
        final app = await SpaceListApp.start(tester, size: size);
        await app.removeElsewhere(tester, secondOrigin);
        await app.openSwitcher(tester, dark: dark, boundary: snapshotBoundary);
        expect(find.text('games.example\nSigned out'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await writeSnapshot(tester, 'space_list_switcher_$suffix');
      });

      testWidgets('the setting, on, $suffix', (tester) async {
        final app = await SpaceListApp.start(tester, size: size);
        await app.show(
          tester,
          _setting,
          dark: dark,
          boundary: snapshotBoundary,
        );
        expect(find.text('second.example'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await writeSnapshot(tester, 'space_list_setting_on_$suffix');
      });

      testWidgets('the setting without an account, $suffix', (tester) async {
        final app = await SpaceListApp.start(tester, on: false, size: size);
        await app.run(tester, () => app.h.host.signOut(firstOrigin));
        await app.show(
          tester,
          _setting,
          dark: dark,
          boundary: snapshotBoundary,
        );
        expect(find.textContaining('Needs an account'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await writeSnapshot(tester, 'space_list_setting_no_account_$suffix');
      });
    }
  }
}
