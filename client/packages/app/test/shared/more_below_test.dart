// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A setup page taller than its card says so: a thumb, a fade and a button.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/first_run/widgets/first_run_frame.dart';
import 'package:slimm_app/src/widgets/more_below.dart';
import 'package:slimm_design_system/design_system.dart';

final _button = find.bySemanticsLabel('More below');

Widget _frame(ValueNotifier<double> height, {Widget? body}) => MaterialApp(
  theme: buildTheme(Brightness.dark, AppTokens.dark),
  home: Scaffold(
    body: FirstRunFrame(
      step: 1,
      stepCount: 4,
      title: 'Voice defaults',
      cardHeight: 600,
      onBack: () {},
      onContinue: () {},
      onSkip: () {},
      body:
          body ??
          ValueListenableBuilder(
            valueListenable: height,
            builder: (_, value, _) =>
                SizedBox(key: const Key('body'), height: value),
          ),
    ),
  ),
);

Future<void> _show(
  WidgetTester tester,
  Widget frame, {
  double textScale = 1,
  bool reduceMotion = false,
}) async {
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  if (reduceMotion) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(frame);
  await _frames(tester);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 150));
  }
}

ScrollPosition _position(WidgetTester tester) =>
    Scrollable.of(tester.element(find.text('Voice defaults'))).position;

bool? _thumbAlways(WidgetTester tester) => tester
    .widget<Scrollbar>(
      find
          .ancestor(
            of: find.text('Voice defaults'),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollbar && w.controller != null,
            ),
          )
          .first,
    )
    .thumbVisibility;

void main() {
  testWidgets('nothing extra when everything fits', (tester) async {
    await _show(tester, _frame(ValueNotifier(80)));
    expect(_button, findsNothing);
    expect(_thumbAlways(tester), isFalse);
  });

  testWidgets('more below shows a thumb and a button that pages down', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _show(tester, _frame(ValueNotifier(1200)));
    expect(_button, findsOneWidget);
    expect(_thumbAlways(tester), isTrue);
    final footer = tester.getRect(find.text('Continue'));
    expect(tester.getRect(_button).bottom, lessThan(footer.top));

    final page = _position(tester).viewportDimension;
    await tester.tap(_button);
    await _frames(tester);
    expect(_position(tester).pixels, greaterThan(page / 2));
    expect(_position(tester).pixels, lessThanOrEqualTo(page));

    for (var i = 0; i < 4 && _button.evaluate().isNotEmpty; i++) {
      await tester.tap(_button);
      await _frames(tester);
    }
    expect(_position(tester).extentAfter, 0);
    expect(_button, findsNothing);
    expect(_thumbAlways(tester), isFalse);
    semantics.dispose();
  });

  testWidgets('follows a body that grows and shrinks, moving nothing', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final height = ValueNotifier<double>(80);
    await _show(tester, _frame(height));
    final title = tester.getRect(find.text('Voice defaults'));
    height.value = 1200;
    await _frames(tester);
    expect(_button, findsOneWidget);
    expect(tester.getRect(find.text('Voice defaults')), title);
    height.value = 80;
    await _frames(tester);
    expect(_button, findsNothing);
    semantics.dispose();
  });

  testWidgets('with reduced motion the press jumps', (tester) async {
    final semantics = tester.ensureSemantics();
    await _show(tester, _frame(ValueNotifier(1200)), reduceMotion: true);
    await tester.tap(_button);
    await tester.pump();
    expect(_position(tester).pixels, greaterThan(0));
    expect(tester.hasRunningAnimations, isFalse);
    semantics.dispose();
  });

  testWidgets('text at twice the size still fits the chrome', (tester) async {
    final semantics = tester.ensureSemantics();
    await _show(tester, _frame(ValueNotifier(900)), textScale: 2);
    expect(tester.takeException(), isNull);
    expect(_button, findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a control reached by keyboard is not under the fade', (
    tester,
  ) async {
    final body = Column(
      children: [
        for (var i = 0; i < 16; i++)
          SizedBox(
            height: 60,
            child: TextButton(onPressed: () {}, child: Text('row $i')),
          ),
      ],
    );
    await _show(tester, _frame(ValueNotifier(0), body: body));
    final footerTop = tester.getRect(find.text('Continue')).top;
    var checked = 0;
    for (var i = 0; i < 16; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await _frames(tester);
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) continue;
      final box = context.findRenderObject()! as RenderBox;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.top < 150 || rect.width > 500) continue;
      checked++;
      if (_position(tester).extentAfter > 0) {
        expect(rect.bottom, lessThan(footerTop - MoreBelow.coverHeight));
      }
    }
    expect(checked, greaterThan(8));
  });
}
