// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call stats rows share one value column and have room to read.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/call_stats_row.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  testWidgets('rows with and without an icon start their values together', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const Scaffold(
          body: SizedBox(
            width: 600,
            child: Column(
              children: [
                CallStatsRow(
                  key: ValueKey('route'),
                  label: 'Route',
                  value: 'Direct  host  udp',
                ),
                CallStatsRow(
                  key: ValueKey('audio'),
                  icon: AppIcons.mic,
                  label: 'Dev',
                  value: 'jitter 21 ms',
                ),
                CallStatsRow(
                  key: ValueKey('video'),
                  icon: AppIcons.screenShare,
                  label: 'You, sending screen share',
                  value: '960x540 20 fps',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final left = [
      for (final value in [
        'Direct  host  udp',
        'jitter 21 ms',
        '960x540 20 fps',
      ])
        tester.getTopLeft(find.text(value)).dx,
    ];
    expect(left[1], closeTo(left[0], 0.5));
    expect(left[2], closeTo(left[0], 0.5));
    for (final key in ['route', 'audio', 'video']) {
      expect(
        tester.getSize(find.byKey(ValueKey(key))).height,
        greaterThanOrEqualTo(32),
        reason: '$key row is too tight',
      );
    }
  });
}
