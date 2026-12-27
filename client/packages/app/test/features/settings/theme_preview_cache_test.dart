// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A theme's picture is decoded into the image cache once, however often its
/// tile is opened: each entry also holds the whole file.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/background/providers/background_image_store.dart';
import 'package:slimm_app/src/features/background/providers/theme_picture_ref.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_preview.dart';
import 'package:slimm_design_system/design_system.dart';

import 'themes_fake_space.dart';

/// Reads a file anew each time, as a disk does.
class _Disk extends MemoryBackgroundImageStore {
  @override
  Future<Uint8List?> read(String name) async {
    final bytes = pictures[name];
    return bytes == null ? null : Uint8List.fromList(bytes);
  }
}

ThemeSlot _slot(String id) => ThemeSlot(
  source: MineThemeSource(id),
  document: themeDoc('Trees', picture: treatment),
  picture: KeptPicture(id),
);

void main() {
  testWidgets('opening a tile again adds nothing to the image cache', (
    tester,
  ) async {
    final store = _Disk()
      ..pictures['one'] = forestPicture
      ..pictures['two'] = forestPicture;
    final container = ProviderContainer(
      overrides: [backgroundImageStoreProvider.overrideWithValue(store)],
    );
    addTearDown(container.dispose);

    Future<void> show(Widget child) => tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: Center(child: SizedBox(width: 200, child: child)),
        ),
      ),
    );
    Future<void> open(String id) async {
      await show(ThemePreview(slot: _slot(id)));
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump();
      }
      expect(find.byKey(const Key('app_background_layer')), findsOneWidget);
      await show(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    }

    imageCache.clear();
    for (var i = 0; i < 4; i++) {
      await open('one');
    }
    expect(imageCache.currentSize, 1);
    await open('two');
    expect(imageCache.currentSize, 2, reason: 'another file is another one');
  });
}
