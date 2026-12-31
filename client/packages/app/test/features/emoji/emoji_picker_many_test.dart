// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The pickers of a Space that copied 600 emoji from Discord, 60 of them its
/// moving stickers: only those near the view are built, and only those in it move.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/composer/widgets/composer_emoji_browse.dart';
import 'package:slimm_app/src/features/emoji/providers/emoji_catalog_provider.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker_grid.dart';
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker_sheets.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_design_system/design_system.dart';

/// Two 1x1 frames, red then blue, 100ms apart, looping forever.
final _twoFrameGif = base64Decode(
  'R0lGODlhAQABAIAAAP8AAAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAAQABAAAC'
  'AkQBACH5BAAKAAAALAAAAAABAAEAAAICTAEAOw==',
);

/// Stickers come after the emoji of a server, all of them moving here.
final _copied = [
  for (var i = 0; i < 600; i++)
    api.CustomEmoji(
      id: 'e$i',
      name: i < 540 ? 'emoji_$i' : 'wumpus_waves_hello_${i - 540}',
      uploaderId: null,
      createdAt: i,
    ),
];

final _pickers = <String, ({Size size, Widget Function() build})>{
  'the phone panel': (
    size: const Size(390, 844),
    build: () => SizedBox(
      height: 336,
      child: SpaceEmojiSheetBody(compact: true, onSelect: (_) {}),
    ),
  ),
  'the composer picker': (
    size: const Size(1280, 900),
    build: () => SizedBox(
      width: 320,
      child: ComposerEmojiPicker(onSelect: (_) {}, onClose: () {}),
    ),
  ),
  'the reaction picker': (
    size: const Size(1280, 900),
    build: () => EmojiPickerPanel(onSelect: (_) {}, onClose: () {}),
  ),
};

Future<void> _pump(WidgetTester tester, Size size, Widget picker) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        customEmojiProvider.overrideWith((ref) async => _copied),
        customEmojiImageProvider.overrideWith((ref, id) async => _twoFrameGif),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: Align(alignment: Alignment.topLeft, child: picker),
        ),
      ),
    ),
  );
  await _frames(tester);
}

/// A turn each for the real decode and the fake frame timer.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Finder get _cells => find.byWidgetPredicate(
  (w) => w is EmojiCell && w.emoji.token.startsWith(':'),
  skipOffstage: false,
);

void main() {
  setUp(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  for (final MapEntry(key: name, value: picker) in _pickers.entries) {
    testWidgets('$name builds and moves only what is near its view', (
      tester,
    ) async {
      await _pump(tester, picker.size, picker.build());
      expect(_cells.evaluate().length, inInclusiveRange(20, 200));

      final scroll = Scrollable.of(tester.element(_cells.first));
      // Row by row, as a wheel does, so that rows on both sides stay built.
      for (var row = 0; row < 12; row++) {
        scroll.position.jumpTo(scroll.position.pixels + 44);
        await tester.pump();
      }
      await _frames(tester);
      final view = scroll.context.findRenderObject()! as RenderBox;
      var moving = 0, still = 0;
      for (final image in tester.allRenderObjects.whereType<RenderImage>()) {
        final at = image.localToGlobal(Offset.zero, ancestor: view);
        final seen = (at & image.size).overlaps(Offset.zero & view.size);
        final context = (image.debugCreator! as DebugCreator).element;
        // The preview below the composer's grid shows one of them as well.
        if (Scrollable.maybeOf(context) != scroll) continue;
        expect(TickerMode.valuesOf(context).enabled, seen, reason: '$at');
        seen ? moving++ : still++;
      }
      expect(moving, greaterThan(0));
      expect(still, greaterThan(0), reason: 'rows past the edge are built');
      expect(moving + still, lessThan(200));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('$name finds a sticker by its name', (tester) async {
      await _pump(tester, picker.size, picker.build());
      await tester.enterText(
        find.byWidgetPredicate(
          (w) => w is AppInput && w.placeholder!.startsWith('Search'),
        ),
        'waves_hello_5',
      );
      await _frames(tester);
      expect(
        [
          for (final cell in tester.widgetList<EmojiCell>(_cells))
            cell.emoji.token,
        ],
        unorderedEquals([
          for (final i in [5, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59])
            ':wumpus_waves_hello_$i:',
        ]),
      );
      await tester.pumpWidget(const SizedBox());
    });
  }
}
