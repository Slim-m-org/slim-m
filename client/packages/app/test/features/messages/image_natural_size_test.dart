// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The natural-size probe reads a size and lets go of the frame it was handed.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/image_natural_size.dart';

class _Provider extends ImageProvider<_Provider> {
  _Provider(this.image);

  final ui.Image image;

  @override
  Future<_Provider> obtainKey(ImageConfiguration configuration) =>
      Future.value(this);

  @override
  ImageStreamCompleter loadImage(_Provider key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(
        Future.value(ImageInfo(image: image.clone())),
      );
}

void main() {
  testWidgets('the probe disposes every frame it is handed', (tester) async {
    final image = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xFF336699), ui.BlendMode.src);
      return recorder.endRecording().toImage(16, 8);
    });
    addTearDown(image!.dispose);
    final baseline = image.debugGetOpenHandleStackTraces()!.length;
    Size? seen;

    await tester.pumpWidget(
      ImageNaturalSize(
        image: _Provider(image),
        builder: (context, size, current) {
          seen = size;
          return const SizedBox();
        },
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    imageCache.clear();
    imageCache.clearLiveImages();

    expect(seen, const Size(16, 8));
    // Only the completer's own frame stays open, not one per listener.
    expect(image.debugGetOpenHandleStackTraces()!.length, baseline + 1);
  });
}
