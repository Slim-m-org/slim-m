// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An open phone sheet redraws with its region and keeps what a hand is doing in it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/context_menu_region.dart';
import 'package:slimm_design_system/design_system.dart';

import '../support/async_wait.dart' show pumpFrames;

class _Host extends StatefulWidget {
  const _Host({super.key});

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  int count = 0;
  double level = 0;

  void bump() => setState(() => count++);

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: ContextMenuRegion(
      itemsBuilder: (context, close) => [
        AppMenuItem(label: 'Count $count', onTap: close),
        const TextField(key: Key('field')),
        Slider(value: level, onChanged: (v) => setState(() => level = v)),
        for (var i = 0; i < 30; i++) AppMenuItem(label: 'Row $i', onTap: close),
      ],
      child: const SizedBox(width: 120, height: 48, child: Text('row')),
    ),
  );
}

void main() {
  testWidgets('typing, a held slider and the scroll survive a redraw', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final host = GlobalKey<_HostState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: _Host(key: host)),
      ),
    );
    await tester.longPress(find.text('row'));
    await pumpFrames(tester, frames: 30);

    await tester.enterText(find.byKey(const Key('field')), 'half a wor');
    host.currentState!.bump();
    await pumpFrames(tester);
    expect(find.text('Count 1'), findsOneWidget);
    expect(find.text('half a wor'), findsOneWidget);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    final slider = find.byWidgetPredicate(
      (w) => w is Slider && w.onChanged != null,
    );
    // Only the thumb can be dragged, and it starts at the left end.
    final hand = await tester.startGesture(
      tester.getRect(slider).centerLeft + const Offset(24, 0),
    );
    await hand.moveBy(const Offset(40, 0));
    await pumpFrames(tester);
    host.currentState!.bump();
    await pumpFrames(tester);
    final before = host.currentState!.level;
    await hand.moveBy(const Offset(40, 0));
    await pumpFrames(tester);
    expect(host.currentState!.level, greaterThan(before));
    await hand.up();

    await tester.drag(find.text('Row 1'), const Offset(0, -200));
    await pumpFrames(tester, frames: 30);
    final place = tester.getTopLeft(find.text('Row 8'));
    host.currentState!.bump();
    await pumpFrames(tester);
    expect(tester.getTopLeft(find.text('Row 8')), place);
  });
}
