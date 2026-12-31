// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The colour picker: drag and keys move the value, hex entry parses, bad hex
/// shows an inline error and cannot be saved.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_design_system/src/components/forms/colour_picker_surfaces.dart';

Future<void> _pump(
  WidgetTester tester, {
  Color initial = const Color(0xFF3366CC),
  ValueChanged<Color>? onSave,
  VoidCallback? onCancel,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: AppColourPicker(
              recentColours: const [],
              initial: initial,
              onSave: onSave ?? (_) {},
              onCancel: onCancel ?? () {},
            ),
          ),
        ),
      ),
    ),
  );
}

String get _hexText =>
    (find.byType(EditableText).evaluate().single.widget as EditableText)
        .controller
        .text;

void main() {
  testWidgets('dragging the square follows the pointer to where it ends', (
    tester,
  ) async {
    await _pump(tester);
    final before = _hexText;
    final square = find.bySemanticsLabel('Saturation and brightness');
    final rect = tester.getRect(square);
    await tester.dragFrom(
      rect.topLeft + const Offset(4, 4),
      const Offset(60, 40),
    );
    await tester.pump();
    expect(_hexText, isNot(before));
    final hsv = HSVColor.fromColor(colourFromHexText(_hexText)!);
    expect(hsv.saturation, closeTo(64 / rect.width, 0.02));
    expect(hsv.value, closeTo(1 - 44 / rect.height, 0.02));
  });

  testWidgets('the top-left corner is white and the bottom is black', (
    tester,
  ) async {
    await _pump(tester);
    final rect =
        tester.getRect(find.bySemanticsLabel('Saturation and brightness'));
    await tester.tapAt(rect.topLeft);
    await tester.pump();
    expect(_hexText, '#FFFFFF');
    await tester.tapAt(rect.bottomLeft - const Offset(0, 0.01));
    await tester.pump();
    expect(_hexText, '#000000');
  });

  testWidgets('dragging the hue slider changes the hue', (tester) async {
    await _pump(tester, initial: const Color(0xFFFF0000));
    final rect = tester.getRect(find.bySemanticsLabel('Hue'));
    await tester.tapAt(Offset(rect.left + rect.width / 3, rect.center.dy));
    await tester.pump();
    expect(_hexText, '#00FF00');
  });

  testWidgets('arrow keys step the square and the hue slider', (tester) async {
    await _pump(tester, initial: const Color(0xFFFF0000));
    final before = _hexText;
    await tester.tap(find.bySemanticsLabel('Saturation and brightness'));
    await tester.pump();
    final afterTap = _hexText;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(_hexText, isNot(afterTap));
    expect(before, '#FF0000');
    final hueBefore = _hexText;
    await tester.tapAt(
      tester.getRect(find.bySemanticsLabel('Hue')).centerLeft +
          const Offset(1, 0),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(_hexText, isNot(hueBefore));
  });

  testWidgets('the surfaces report their value to a screen reader', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, initial: const Color(0xFFFF0000));
    expect(
      tester.getSemantics(find.bySemanticsLabel('Hue')).value,
      '0 degrees',
    );
    expect(
      tester
          .getSemantics(find.bySemanticsLabel('Saturation and brightness'))
          .value,
      '100% saturation, 100% brightness',
    );
    semantics.dispose();
  });

  testWidgets('a screen reader can change the brightness as well', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester);
    double brightness() =>
        HSVColor.fromColor(colourFromHexText(_hexText)!).value;
    final before = brightness();
    final square = find.semantics.byLabel('Saturation and brightness');
    tester.semantics.customAction(
      square,
      const CustomSemanticsAction(label: 'Darker'),
    );
    await tester.pump();
    expect(brightness(), closeTo(before - 0.1, 0.01));
    tester.semantics.customAction(
      square,
      const CustomSemanticsAction(label: 'Brighter'),
    );
    await tester.pump();
    expect(brightness(), closeTo(before, 0.01));
    semantics.dispose();
  });

  testWidgets('typed hex with or without # moves the picker and saves', (
    tester,
  ) async {
    Color? saved;
    await _pump(tester, onSave: (c) => saved = c);
    await tester.enterText(find.byType(EditableText), '12ab34');
    await tester.pump();
    await tester.tap(find.text('Done'));
    expect(saved, const Color(0xFF12AB34));
    await tester.enterText(find.byType(EditableText), '#FFAA00');
    await tester.pump();
    await tester.tap(find.text('Done'));
    expect(saved, const Color(0xFFFFAA00));
  });

  testWidgets('bad hex shows an inline error and Save does nothing', (
    tester,
  ) async {
    Color? saved;
    await _pump(tester, onSave: (c) => saved = c);
    await tester.enterText(find.byType(EditableText), '#12G');
    await tester.pump();
    expect(find.text('Use a hex colour like #3A7BD5.'), findsOneWidget);
    await tester.tap(find.text('Done'), warnIfMissed: false);
    expect(saved, isNull);
    await tester.enterText(find.byType(EditableText), '#123456');
    await tester.pump();
    expect(find.text('Use a hex colour like #3A7BD5.'), findsNothing);
  });

  testWidgets('Cancel reports without saving', (tester) async {
    var cancelled = false;
    Color? saved;
    await _pump(tester,
        onSave: (c) => saved = c, onCancel: () => cancelled = true);
    await tester.tap(find.text('Cancel'));
    expect(cancelled, isTrue);
    expect(saved, isNull);
  });

  testWidgets('onChanged reports each typed colour for a live preview', (
    tester,
  ) async {
    final seen = <Color>[];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: AppColourPicker(
            recentColours: const [],
            initial: const Color(0xFF3366CC),
            onChanged: seen.add,
            onSave: (_) {},
            onCancel: () {},
          ),
        ),
      ),
    );
    await tester.enterText(find.byKey(AppColourPicker.hexFieldKey), '#FFB000');
    await tester.enterText(find.byKey(AppColourPicker.hexFieldKey), '#FFB0');
    expect(seen, [const Color(0xFFFFB000)]);
  });

  testWidgets('confirmLabel names the button that keeps the colour', (
    tester,
  ) async {
    Color? kept;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: AppColourPicker(
            recentColours: const [],
            initial: const Color(0xFF3366CC),
            confirmLabel: 'Keep',
            onSave: (c) => kept = c,
            onCancel: () {},
          ),
        ),
      ),
    );
    expect(find.text('Done'), findsNothing);
    await tester.tap(find.text('Keep'));
    expect(kept, const Color(0xFF3366CC));
  });

  testWidgets('extraBuilder sees each colour as the square is dragged', (
    tester,
  ) async {
    final built = <Color>[];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: AppColourPicker(
            recentColours: const [],
            initial: const Color(0xFF3366CC),
            onSave: (_) {},
            onCancel: () {},
            extraBuilder: (context, colour) {
              built.add(colour);
              return Text('extra ${hexOfColour(colour)}');
            },
          ),
        ),
      ),
    );
    expect(find.text('extra #3366CC'), findsOneWidget);
    final square = tester.getRect(
      find.bySemanticsLabel('Saturation and brightness'),
    );
    final gesture = await tester.startGesture(square.center);
    await tester.pump();
    final first = built.last;
    await gesture.moveBy(const Offset(40, 20));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(built.last, isNot(first));
    expect(find.text('extra ${hexOfColour(built.last)}'), findsOneWidget);
    expect(find.text('extra $_hexText'), findsOneWidget);
  });

  testWidgets('a recent colour is taken into the picker, not saved', (
    tester,
  ) async {
    Color? saved;
    final seen = <Color>[];
    var none = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: AppColourPicker(
              initial: const Color(0xFF3366CC),
              recentColours: const [Color(0xFF12AB34)],
              choices: [
                ColourPickerChoice(label: 'None', onTap: () => none++),
              ],
              onChanged: seen.add,
              onSave: (c) => saved = c,
              onCancel: () {},
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel('Recent colour #12AB34'));
    await tester.pump();
    expect(_hexText, '#12AB34');
    expect(seen, [const Color(0xFF12AB34)]);
    expect(saved, isNull);
    await tester.tap(find.text('None'));
    expect(none, 1);
  });

  testWidgets('the preview chip lines up with the hex field border', (
    tester,
  ) async {
    await _pump(tester);
    final chip = tester.getRect(find.bySemanticsLabel(RegExp('^Preview #')));
    final hex = tester.getRect(find.byKey(AppColourPicker.hexFieldKey));

    expect(chip.center.dy, hex.center.dy);
  });

  testWidgets('beside puts the square left of the hex field and buttons', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(620, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: AppColourPicker(
            recentColours: const [],
            initial: const Color(0xFF3366CC),
            beside: true,
            onSave: (_) {},
            onCancel: () {},
            extraBuilder: (context, colour) => const Text('extra'),
          ),
        ),
      ),
    );
    final square = tester.getRect(
      find.bySemanticsLabel('Saturation and brightness'),
    );
    final hex = tester.getRect(find.byKey(AppColourPicker.hexFieldKey));
    final extra = tester.getRect(find.text('extra'));
    final confirm = tester.getRect(find.byKey(AppColourPicker.confirmKey));
    expect(hex.left, greaterThan(square.right));
    expect(hex.top, lessThan(square.center.dy));
    expect(extra.top, greaterThan(hex.bottom));
    expect(confirm.top, greaterThan(extra.bottom));
    expect(confirm.bottom, lessThan(square.bottom + 90));
  });

  for (final (width, beside) in [
    (320.0, false),
    (390.0, false),
    (620.0, true)
  ]) {
    testWidgets('both handles stay whole at every edge, $width wide', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: AppColourPicker(
              recentColours: const [],
              initial: const Color(0xFF000080),
              beside: beside,
              onSave: (_) {},
              onCancel: () {},
            ),
          ),
        ),
      );
      void expectWhole(Finder handle, Finder surface, String reason) {
        final ring = tester.getRect(handle);
        final box = tester.getRect(surface);
        expect(ring.left, greaterThanOrEqualTo(box.left), reason: reason);
        expect(ring.right, lessThanOrEqualTo(box.right), reason: reason);
        expect(ring.top, greaterThanOrEqualTo(box.top), reason: reason);
        expect(ring.bottom, lessThanOrEqualTo(box.bottom), reason: reason);
      }

      final square = find.bySemanticsLabel('Saturation and brightness');
      final hue = find.bySemanticsLabel('Hue');
      for (final (hex, corner) in [
        ('#FFFFFF', 'top left'),
        ('#FF0000', 'top right'),
        ('#000000', 'bottom'),
        ('#000080', 'right edge'),
        ('#FF0001', 'far hue'),
      ]) {
        await tester.enterText(find.byKey(AppColourPicker.hexFieldKey), hex);
        await tester.pump();
        expectWhole(find.byKey(SaturationValueSquare.thumbKey), square, corner);
        expectWhole(find.byKey(HueSlider.thumbKey), hue, corner);
      }
      final rect = tester.getRect(square);
      await tester.tapAt(rect.bottomRight - const Offset(0.01, 0.01));
      await tester.pump();
      expectWhole(
        find.byKey(SaturationValueSquare.thumbKey),
        square,
        'bottom right',
      );
    });
  }
}
