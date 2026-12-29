// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a screen reader gets from a menu with a title over one row.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

import 'package:slimm_app/src/features/voice/providers/raised_hands.dart';
import 'package:slimm_app/src/features/voice/widgets/device_choice_sheet.dart';
import 'package:slimm_app/src/features/voice/widgets/raised_hands_list.dart';

import '../features/voice/raised_hand_rig.dart';
import '../support/async_wait.dart';
import '../support/fake_api.dart';

List<String> _tree(SemanticsNode node, [int depth = 0]) {
  final data = node.getSemanticsData();
  final own = <String>[
    if (data.label.isNotEmpty)
      '${'  ' * depth}"${data.label.replaceAll('\n', ' | ')}"'
          '${data.flagsCollection.isButton ? ' button' : ''}'
          '${data.flagsCollection.isHeader ? ' header' : ''}',
  ];
  node.visitChildren((child) {
    own.addAll(_tree(child, depth + 1));
    return true;
  });
  return own;
}

List<String> _all(WidgetTester tester) => _tree(
  tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
);

void main() {
  for (final mayLower in [true, false]) {
    testWidgets('one raised hand in the list, may lower: $mayLower', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final rig = HandRig();
      await pumpInApp(
        tester,
        const RaisedHandsChip(channelId: handCall),
        overrides: [
          ...rig.overrides,
          mayLowerHandsProvider.overrideWith((ref, _) => mayLower),
        ],
        settle: false,
      );
      rig.others([handPerson('Ada', hand: 1), handPerson('Bo')]);
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(raisedHandsChipKey));
      await pumpFrames(tester);
      final said = _all(tester);
      expect(
        said.where((l) => l.contains('button') && l.contains('RAISED')),
        isEmpty,
      );
      semantics.dispose();
    });
  }

  testWidgets('a sheet menu with a title over one row', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpInApp(
      tester,
      AppSheetMenu(
        children: [
          const AppMenuLabel('Move Games into'),
          AppMenuItem(label: 'Archive', onTap: () {}),
        ],
      ),
      settle: false,
    );
    await tester.pump();
    final said = _all(tester);
    expect(
      said.where((l) => l.contains('button') && l.contains('MOVE')),
      isEmpty,
    );
    semantics.dispose();
  });

  testWidgets('one device to choose from', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpInApp(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showDeviceChoice<String>(
            context,
            title: 'Microphone',
            icon: AppIcons.mic,
            items: const ['Built-in'],
            labelOf: (d) => d,
          ),
          child: const Text('open'),
        ),
      ),
      settle: false,
    );
    await tester.tap(find.text('open'));
    await pumpFrames(tester);
    final said = _all(tester);
    expect(
      said.where((l) => l.contains('button') && l.contains('MICROPHONE')),
      isEmpty,
    );
    semantics.dispose();
  });

  for (final rows in [1, 2]) {
    testWidgets('a title over $rows row(s) is not part of a button', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpInApp(
        tester,
        AppMenu(
          children: [
            const AppMenuLabel('Move Ada to'),
            for (var i = 0; i < rows; i++)
              AppMenuItem(label: 'Room $i', onTap: () {}),
          ],
        ),
        settle: false,
      );
      await tester.pump();
      final said = _all(tester);
      expect(
        said.where((l) => l.contains('button') && l.contains('MOVE')),
        isEmpty,
      );
      semantics.dispose();
    });
  }
}
