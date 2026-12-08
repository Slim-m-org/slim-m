// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A canvas popover opened in a pane narrower than itself stays whole above the side panel beside it.
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_object_context_menu.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_wheel.dart';
import 'package:slimm_app/src/features/canvas/screens/canvas_tool_wheel_layer.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_voice_canvas/voice_canvas.dart';

const _paneWidth = 120.0;

Future<void> _pumpBesidePanel(
  WidgetTester tester,
  Widget canvasLayer, {
  double paneWidth = _paneWidth,
}) async {
  tester.view.physicalSize = const Size(900, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: Row(
        children: [
          SizedBox(
            width: paneWidth,
            // The shell's pane navigator: its own Overlay is clipped to the pane and the panel paints above it.
            child: Navigator(
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => Scaffold(body: canvasLayer),
              ),
            ),
          ),
          const Expanded(child: ColoredBox(color: Color(0xFF123456))),
        ],
      ),
    ),
  );
}

void _expectUsable(WidgetTester tester, Finder item) {
  expect(item, findsOneWidget);
  final rect = tester.getRect(item);
  expect(rect.right, greaterThan(_paneWidth), reason: 'spills past the pane');
  final hit = tester.hitTestOnBinding(rect.center).path.map((e) => e.target);
  expect(hit, contains(tester.renderObject(item)));
}

void main() {
  testWidgets('the object menu paints above a side panel', (tester) async {
    final document = CanvasDocument()..setViewport(const Size(_paneWidth, 600));
    await _pumpBesidePanel(
      tester,
      CanvasObjectContextMenu(
        document: document,
        canManage: true,
        selfId: 'me',
        requests: CanvasObjectMenuRequests(),
        tool: CanvasTool.pan,
        onBringToFront: (_) {},
        onSendToBack: (_) {},
        onDeleteSelected: (_) {},
        onAddNoteAt: (_) {},
        onRecenter: () {},
        onToolChanged: (_) {},
      ),
    );

    await tester.tapAt(const Offset(60, 100), buttons: kSecondaryMouseButton);
    await tester.pump(const Duration(milliseconds: 400));

    _expectUsable(tester, find.text('Add note'));
  });

  testWidgets('the tool wheel paints above a side panel', (tester) async {
    final document = CanvasDocument()..setViewport(const Size(80, 600));
    final controller = CanvasToolWheelController();
    await _pumpBesidePanel(
      tester,
      CanvasToolWheelLayer(
        document: document,
        controller: controller,
        shapeKind: CanvasShapeKind.rectangle,
        tool: CanvasTool.pan,
        canDraw: true,
        isObjectAt: (_) => false,
        onToolChanged: (_) {},
      ),
      paneWidth: 80,
    );

    controller.requestOpen();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byWidgetPredicate((w) => w is CanvasToolWheel), findsOneWidget);

    final icons = find.descendant(
      of: find.byWidgetPredicate((w) => w is CanvasToolWheel),
      matching: find.byWidgetPredicate((w) => w is Icon),
    );
    expect(icons, findsAtLeastNWidgets(CanvasWheelItem.values.length));
    for (final icon in icons.evaluate()) {
      final point = tester.getCenter(find.byWidget(icon.widget));
      final hit = tester.hitTestOnBinding(point).path.map((e) => e.target);
      expect(hit, contains(icon.renderObject), reason: '$point');
    }
  });
}
