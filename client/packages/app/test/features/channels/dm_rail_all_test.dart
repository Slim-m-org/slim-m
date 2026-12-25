// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "All" with two hundred conversations: what a launch asks the server and
/// what one message costs.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/channels/providers/dm_list.dart';
import 'package:slimm_app/src/features/channels/widgets/dm_row.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/dm_rail_harness.dart';
import '../../ui_snapshot_support.dart';

void main() {
  testWidgets('two hundred listed rows ask about a few calls, and a call in '
      'any of them still shows', (tester) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
      count: 200,
      shownRows: railDmRowsAll,
    );
    await withFixtureTeardown(tester, fixture, () async {
      expect(builtDmRows(200), 200);
      expect(
        dmAsked.where((id) => id.startsWith('dm-')).length,
        railDmUnreadCap,
      );

      final phone = find.descendant(
        of: dmRow(3),
        matching: find.byIcon(AppIcons.startCall),
      );
      expect(phone, findsNothing);
      dmCalling = 'dm-3';
      dmLive.add(const api.VoiceActivityChanged(channelId: 'dm-3'));
      await dmFrames(tester);
      expect(phone, findsOneWidget);
    });
  });

  testWidgets('a message rebuilds its own row and not the other hundreds', (
    tester,
  ) async {
    final fixture = await pumpDmShell(
      tester,
      size: const Size(1280, 900),
      route: '/channels/c-general',
      count: 200,
      shownRows: railDmRowsAll,
    );
    await withFixtureTeardown(tester, fixture, () async {
      final rebuilt = <String>[];
      debugOnRebuildDirtyWidget = (element, _) {
        if (element.widget case DmRow(:final channel)) rebuilt.add(channel.id);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      await sayInDm(fixture.container, 50);
      await dmFrames(tester);
      debugOnRebuildDirtyWidget = null;
      expect(rebuilt, contains('dm-50'));
      expect(rebuilt.length, lessThan(railDmUnreadCap));
      expect(
        tester.getRect(dmRow(50)).top,
        lessThan(tester.getRect(dmRow(199)).top),
      );
    });
  });
}
