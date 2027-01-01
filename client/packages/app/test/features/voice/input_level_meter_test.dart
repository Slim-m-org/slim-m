// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// [InputLevelMeter]: the line is where the threshold says, the level splits
/// into below and above it, and an automatic line is read-only.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/voice/widgets/input_level_meter.dart';
import 'package:slimm_design_system/design_system.dart';

Widget _harness(Widget child) => MaterialApp(
  theme: buildTheme(Brightness.dark, AppTokens.dark),
  home: Scaffold(
    body: Center(child: SizedBox(width: 400, child: child)),
  ),
);

void main() {
  const above = ValueKey('input-level-above');
  const below = ValueKey('input-level-below');

  testWidgets('on a phone the bar is a full touch target tall', (tester) async {
    await tester.pumpWidget(
      AppTouchTargets(
        enabled: true,
        child: _harness(
          InputLevelMeter(
            key: inputLevelMeterKey,
            thresholdDb: -40,
            status: InputLevelStatus.waiting,
            compact: true,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    expect(
      tester.getSize(find.byKey(inputLevelMeterKey)).height,
      greaterThanOrEqualTo(AppSizes.rowTouch),
    );
  });

  testWidgets('a level past the line draws accent beyond it', (tester) async {
    await tester.pumpWidget(
      _harness(
        InputLevelMeter(
          key: inputLevelMeterKey,
          thresholdDb: -40,
          levelDb: -20,
          status: InputLevelStatus.sending,
          onChanged: (_) {},
        ),
      ),
    );
    expect(tester.getSize(find.byKey(above)).width, closeTo(100, 0.5));
    expect(tester.getSize(find.byKey(below)).width, closeTo(200, 0.5));
    expect(find.text('Sending'), findsOneWidget);
  });

  testWidgets('a level under the line draws no accent', (tester) async {
    await tester.pumpWidget(
      _harness(
        InputLevelMeter(
          key: inputLevelMeterKey,
          thresholdDb: -40,
          levelDb: -60,
          status: InputLevelStatus.notSent,
          onChanged: (_) {},
        ),
      ),
    );
    expect(tester.getSize(find.byKey(above)).width, 0);
    expect(find.text('Below the line, not sent'), findsOneWidget);
  });

  testWidgets('tapping the bar moves the line to that level', (tester) async {
    double? moved;
    await tester.pumpWidget(
      _harness(
        InputLevelMeter(
          key: inputLevelMeterKey,
          thresholdDb: -40,
          status: InputLevelStatus.waiting,
          onChanged: (db) => moved = db,
        ),
      ),
    );
    final left = tester.getTopLeft(find.byKey(inputLevelMeterKey)).dx;
    final y = tester
        .getCenter(find.byKey(const ValueKey('input-threshold-line')))
        .dy;
    await tester.tapAt(Offset(left + 100, y));
    expect(moved, -60);
  });

  testWidgets('an automatic line cannot be dragged and says so', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        const InputLevelMeter(
          key: inputLevelMeterKey,
          thresholdDb: -46,
          status: InputLevelStatus.waiting,
          auto: true,
          onChanged: null,
        ),
      ),
    );
    expect(
      find.text('Automatic: the line follows your room, now at -46 dB.'),
      findsOneWidget,
    );
    final line = tester.getCenter(
      find.byKey(const ValueKey('input-threshold-line')),
    );
    await tester.tapAt(Offset(line.dx + 80, line.dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the value shows only on hover, press and keyboard focus', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        InputLevelMeter(
          key: inputLevelMeterKey,
          thresholdDb: -44,
          status: InputLevelStatus.waiting,
          compact: true,
          onChanged: (_) {},
        ),
      ),
    );
    final bar = tester.getRect(find.byKey(inputLevelMeterKey));
    expect(find.text('-44 dB'), findsNothing);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(bar.center);
    await tester.pump();
    expect(find.text('-44 dB'), findsOneWidget);
    expect(tester.getRect(find.byKey(inputLevelMeterKey)), bar);
    await mouse.moveTo(Offset.zero);
    await tester.pump();
    expect(find.text('-44 dB'), findsNothing);

    final finger = await tester.startGesture(bar.center);
    await tester.pump();
    expect(find.text('-44 dB'), findsOneWidget);
    await finger.up();
    await tester.pump();
    expect(find.text('-44 dB'), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(find.text('-44 dB'), findsOneWidget);
  });

  testWidgets('the value stays inside the bar at both ends', (tester) async {
    for (final db in [-80.0, 0.0]) {
      await tester.pumpWidget(
        _harness(
          InputLevelMeter(
            key: inputLevelMeterKey,
            thresholdDb: db,
            status: InputLevelStatus.waiting,
            compact: true,
            onChanged: (_) {},
          ),
        ),
      );
      final bar = tester.getRect(find.byKey(inputLevelMeterKey));
      final finger = await tester.startGesture(bar.center);
      await tester.pump();
      final label = tester.getRect(find.text('${db.round()} dB'));
      expect(label.left, greaterThanOrEqualTo(bar.left), reason: '$db');
      expect(label.right, lessThanOrEqualTo(bar.right), reason: '$db');
      await finger.up();
    }
  });
}
