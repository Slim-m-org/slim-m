// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The space icon decodes near its painted size, the same way an avatar does;
/// drawn straight from its source it aliased on a scaled desktop.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/widgets/cover_resize_image.dart';
import 'package:slimm_app/src/widgets/image_decode.dart';
import 'package:slimm_app/src/widgets/space_icon.dart';
import 'package:slimm_design_system/design_system.dart';

import '../support/declared_size_png.dart';

void main() {
  testWidgets(
    'a 20px icon decodes half as many pixels again as its shape is baked at',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final bytes = Uint8List.fromList(List<int>.filled(16, 1));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            spaceIconBytesProvider(7).overrideWith((ref) async => bytes),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.light, AppTokens.light),
            home: const Scaffold(body: SpaceIcon(updatedAt: 7, size: 20)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final image = tester.widget<AppShapedImage>(find.byType(AppShapedImage));
      final resized = image.image as CoverResizeImage;
      expect(resized.source.bytes, bytes);
      expect(resized.width, 90);
      expect(resized.height, 90);
      expect(image.filterQuality, FilterQuality.medium);
    },
  );

  testWidgets('a wide picture has a pixel for every one of its square', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 3.5;
    addTearDown(tester.view.reset);
    late ImageProvider picture;
    await tester.pumpWidget(
      Builder(
        builder: (context) {
          picture = shapedPicture(context, solidPng(1200, 400), 40);
          return const SizedBox();
        },
      ),
    );
    Size? decoded;
    final stream = picture.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) {
      decoded = Size(info.image.width.toDouble(), info.image.height.toDouble());
      info.dispose();
    });
    stream.addListener(listener);
    for (var i = 0; i < 200 && decoded == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    stream.removeListener(listener);
    // Baked and painted at 140 pixels, and half as many again are decoded.
    expect(decoded, const Size(630, 210));
  });
}
