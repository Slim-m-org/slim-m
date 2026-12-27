// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

const _picture = Size(2560, 1440);
const _boxes = {
  'phone': Size(390, 844),
  'tablet': Size(820, 1180),
  'desktop': Size(1280, 900),
  'ultrawide': Size(3440, 1440),
};
const _style = AppBackgroundStyle(dim: 0, vignette: false, blur: 0);

/// Left half red, right half blue.
Future<ui.Image> _twoHalves() {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..drawRect(const Rect.fromLTWH(0, 0, 80, 90), Paint()..color = Colors.red)
    ..drawRect(
        const Rect.fromLTWH(80, 0, 80, 90), Paint()..color = Colors.blue);
  return recorder.endRecording().toImage(160, 90);
}

Future<List<int>> _firstPixel(ui.Image image, Offset focus) async {
  final recorder = ui.PictureRecorder();
  AppBackgroundPainter(
    image: image,
    style: AppBackgroundStyle(dim: 0, vignette: false, blur: 0, focus: focus),
    base: Colors.black,
  ).paint(Canvas(recorder), const Size(39, 84));
  final painted = await recorder.endRecording().toImage(39, 84);
  final bytes = await painted.toByteData();
  return bytes!.buffer.asUint8List(0, 3).toList();
}

void main() {
  for (final MapEntry(key: name, value: box) in _boxes.entries) {
    Rect source(Offset focus) =>
        AppBackgroundPainter.coverSource(_picture, box, focus);

    test('$name: the default is the plain centred crop', () {
      final crop = source(_style.focus);
      expect(crop.center.dx, closeTo(1280, 0.001));
      expect(crop.center.dy, closeTo(720, 0.001));
      expect(crop.width / crop.height, closeTo(box.width / box.height, 0.001));
    });

    test('$name: a crop never leaves the picture', () {
      const whole = Rect.fromLTWH(-0.001, -0.001, 2560.002, 1440.002);
      for (final focus in const [Offset.zero, Offset(1, 1), Offset(3, -2)]) {
        final crop = source(focus);
        expect(whole.contains(crop.topLeft), isTrue);
        expect(whole.contains(crop.bottomRight), isTrue);
      }
    });
  }

  test('a phone crop centres on the focus when there is room', () {
    final crop = AppBackgroundPainter.coverSource(
        _picture, _boxes['phone']!, const Offset(0.7, 0.5));
    expect(crop.center.dx, closeTo(2560 * 0.7, 0.001));
  });

  test('an ultrawide crop moves up and down, not sideways', () {
    final crop = AppBackgroundPainter.coverSource(
        _picture, _boxes['ultrawide']!, const Offset(0.7, 0));
    expect(crop.left, closeTo(0, 0.001));
    expect(crop.top, 0);
  });

  test('the painter paints the side the focus asks for', () async {
    final image = await _twoHalves();
    final left = await _firstPixel(image, const Offset(0, 0.5));
    final right = await _firstPixel(image, const Offset(1, 0.5));
    expect(left[0], greaterThan(left[2]));
    expect(right[2], greaterThan(right[0]));
  });

  test('a changed focus is a changed style', () {
    const moved = AppBackgroundStyle(
        dim: 0, vignette: false, blur: 0, focus: Offset(0.2, 0.5));
    expect(moved == _style, isFalse);
  });
}
