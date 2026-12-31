// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The picture cache holds a picture's name and pixels, never its file; it is
/// told what an animation really weighs, and lets unseen ones go.
library;

import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/providers/bounded_image_decode.dart';
import 'package:slimm_app/src/providers/held_picture.dart';
import 'package:slimm_app/src/widgets/cover_resize_image.dart';

import '../support/declared_size_png.dart';
import '../support/moving_gif.dart';

const _mb = 1024 * 1024;

ImageCache get _cache => PaintingBinding.instance.imageCache;

/// Shows [picture] the way a widget does, and answers how to take it away.
Future<VoidCallback> _show(WidgetTester tester, ImageProvider picture) async {
  var shown = false;
  final stream = picture.resolve(ImageConfiguration.empty);
  final listener = ImageStreamListener((info, _) {
    info.dispose();
    shown = true;
  });
  stream.addListener(listener);
  // An animation hands out its first frame in a frame of the app.
  for (var i = 0; i < 300 && !shown; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(shown, isTrue, reason: 'the picture never decoded');
  return () => stream.removeListener(listener);
}

Future<Object> _keyOf(ImageProvider picture) =>
    picture.obtainKey(ImageConfiguration.empty);

void main() {
  setUp(() {
    _cache
      ..clear()
      ..clearLiveImages()
      ..maximumSizeBytes = 100 * _mb;
  });

  group('a key', () {
    test('is the same for one file read twice, once it has a name', () async {
      final bytes = solidPng(4, 4);
      final again = Uint8List.fromList(bytes);
      namePicture(bytes, 'space-a/picture');
      namePicture(again, 'space-a/picture');

      expect(
        await _keyOf(SizedPicture(bytes, width: 2)),
        await _keyOf(SizedPicture(again, width: 2)),
      );
      expect(
        await _keyOf(CoverResizeImage(BoundedMemoryImage(bytes), edge: 2)),
        await _keyOf(CoverResizeImage(BoundedMemoryImage(again), edge: 2)),
      );
    });

    test('tells two Spaces, two sizes and two lengths apart', () async {
      final bytes = solidPng(4, 4);
      final other = Uint8List.fromList(bytes);
      final original = solidPng(40, 40);
      namePicture(bytes, 'space-a/person');
      namePicture(other, 'space-b/person');
      namePicture(original, 'space-a/person');

      final key = await _keyOf(SizedPicture(bytes, width: 2));
      expect(await _keyOf(SizedPicture(other, width: 2)), isNot(key));
      expect(await _keyOf(SizedPicture(bytes, width: 3)), isNot(key));
      expect(await _keyOf(SizedPicture(original, width: 2)), isNot(key));
    });

    test('of a file nobody named belongs to that very file', () async {
      final bytes = solidPng(4, 4);
      final key = await _keyOf(BoundedMemoryImage(bytes));
      expect(await _keyOf(BoundedMemoryImage(bytes)), key);
      expect(
        await _keyOf(BoundedMemoryImage(Uint8List.fromList(bytes))),
        isNot(key),
      );
    });
  });

  testWidgets('a still weighs its pixels and an animation its file as well', (
    tester,
  ) async {
    (await _show(tester, SizedPicture(solidPng(64, 64), width: 16)))();
    expect(_cache.currentSizeBytes, 16 * 16 * 4);

    _cache.clear();
    final gif = movingGif(side: 16, padding: _mb);
    final leave = await _show(tester, SizedPicture(gif, width: 16));
    expect(_cache.currentSizeBytes, 2 * 16 * 16 * 4 + gif.length);
    leave();
    await tester.pump();
  });

  testWidgets('animations nobody sees go past their share, the longest unseen '
      'first, and a still stays', (tester) async {
    _cache.maximumSizeBytes = 18 * _mb;
    final still = SizedPicture(solidPng(64, 64), width: 16);
    (await _show(tester, still))();
    final gifs = [
      for (var i = 0; i < 4; i++)
        SizedPicture(movingGif(padding: _mb + i), width: 8),
    ];
    final leave = [for (final gif in gifs) await _show(tester, gif)];
    expect(_cache.liveImageCount, 4);

    for (final gone in leave) {
      gone();
    }
    await tester.pump();

    final kept = [
      for (final gif in gifs) _cache.containsKey(await _keyOf(gif)),
    ];
    expect(kept, [false, false, true, true]);
    expect(_cache.containsKey(await _keyOf(still)), isTrue);
    expect(offScreenAnimations.heldBytes, lessThanOrEqualTo(3 * _mb));
  });

  testWidgets('an animation on screen is never let go', (tester) async {
    _cache.maximumSizeBytes = 12 * _mb;
    final shown = SizedPicture(movingGif(padding: 2 * _mb), width: 8);
    final leave = await _show(tester, shown);
    for (var i = 0; i < 4; i++) {
      final gif = SizedPicture(movingGif(padding: _mb + i), width: 8);
      (await _show(tester, gif))();
    }
    await tester.pump();

    expect(_cache.statusForKey(await _keyOf(shown)).live, isTrue);
    expect(offScreenAnimations.heldBytes, lessThanOrEqualTo(2 * _mb));
    leave();
    await tester.pump();
  });

  testWidgets('one seen again is not counted as unseen', (tester) async {
    final gif = SizedPicture(movingGif(padding: _mb), width: 8);
    final before = offScreenAnimations.heldBytes;
    (await _show(tester, gif))();
    expect(offScreenAnimations.heldBytes - before, greaterThan(_mb));

    final leave = await _show(tester, gif);
    expect(offScreenAnimations.heldBytes, before);
    leave();
    _cache.clear();
    // The cache lets go of a picture after the next frame.
    tester.binding.scheduleFrame();
    await tester.pump();
    expect(offScreenAnimations.heldBytes, before);
  });
}
