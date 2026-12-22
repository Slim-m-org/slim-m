// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:ui' show ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/launch_cover.dart';

Widget _cover({required bool covered, bool reduced = false}) => MediaQuery(
  data: MediaQueryData(disableAnimations: reduced),
  child: LaunchCover(
    covered: covered,
    cover: const ColoredBox(
      color: Colors.black,
      child: Text('splash', textDirection: TextDirection.ltr),
    ),
    child: const Text('home', textDirection: TextDirection.ltr),
  ),
);

void main() {
  testWidgets('the cover takes taps while up and none while it fades', (
    tester,
  ) async {
    await tester.pumpWidget(_cover(covered: true));
    expect(find.text('home'), findsOneWidget, reason: 'built beneath');
    expect(find.text('splash'), findsOneWidget);
    expect(
      tester.widget<IgnorePointer>(find.byType(IgnorePointer).first).ignoring,
      isFalse,
    );

    await tester.pumpWidget(_cover(covered: false));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('splash'), findsOneWidget, reason: 'mid fade');
    expect(
      tester.widget<IgnorePointer>(find.byType(IgnorePointer).first).ignoring,
      isTrue,
    );

    await tester.pumpAndSettle();
    expect(find.text('splash'), findsNothing);
  });

  testWidgets('reduced motion drops the cover at once', (tester) async {
    await tester.pumpWidget(_cover(covered: true, reduced: true));
    await tester.pumpWidget(_cover(covered: false, reduced: true));
    expect(find.text('splash'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });

  testWidgets('the app beneath is hidden from a screen reader while covered', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(_cover(covered: true));
    expect(find.bySemanticsLabel('home'), findsNothing);
    expect(find.bySemanticsLabel('splash'), findsOneWidget);

    await tester.pumpWidget(_cover(covered: false));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.bySemanticsLabel('home'), findsOneWidget, reason: 'mid fade');
    semantics.dispose();
  });

  testWidgets('the view gaining focus mid fade finds a first focus', (
    tester,
  ) async {
    Widget app(String label) => MaterialApp(
      home: TextButton(onPressed: () {}, child: Text(label)),
    );
    await tester.pumpWidget(
      LaunchCover(covered: true, cover: app('splash'), child: app('home')),
    );

    tester.binding.handleViewFocusChanged(
      ViewFocusEvent(
        viewId: tester.view.viewId,
        state: ViewFocusState.focused,
        direction: ViewFocusDirection.forward,
      ),
    );

    expect(tester.takeException(), isNull);
  });

  for (final reduced in [false, true]) {
    testWidgets(
      'the view taking focus in the frame the splash goes finds no dead node'
      '${reduced ? ' (reduced motion)' : ''}',
      (tester) async {
        var announce = false;
        var announced = 0;
        Widget app(String label, {Widget? probe}) => MaterialApp(
          home: Column(
            children: [
              TextButton(onPressed: () {}, child: Text(label)),
              TextButton(onPressed: () {}, child: Text('$label two')),
              ?probe,
            ],
          ),
        );
        // Builds after the cover left the tree, in the same frame.
        void Function(VoidCallback)? rebuildProbe;
        Widget probe() => StatefulBuilder(
          builder: (context, setState) {
            rebuildProbe = setState;
            if (announce) {
              announce = false;
              announced++;
              tester.binding.handleViewFocusChanged(
                ViewFocusEvent(
                  viewId: tester.view.viewId,
                  state: ViewFocusState.focused,
                  direction: ViewFocusDirection.forward,
                ),
              );
            }
            return const SizedBox.shrink();
          },
        );
        Widget tree(bool covered) => MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: LaunchCover(
            covered: covered,
            cover: app('splash'),
            child: app('home', probe: probe()),
          ),
        );
        await tester.pumpWidget(tree(true));
        await tester.pump();

        if (reduced) {
          announce = true;
          await tester.pumpWidget(tree(false));
        } else {
          await tester.pumpWidget(tree(false));
          // Runs after the fade's own tick, so both rebuild when the fade ends.
          tester.binding.scheduleFrameCallback((_) {
            announce = true;
            rebuildProbe!(() {});
          });
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.pump();

        expect(announced, 1, reason: 'the focus event was delivered');
        expect(find.text('splash'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
