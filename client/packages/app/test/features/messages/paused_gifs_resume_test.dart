// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Gifs still on screen go on where they were once the window has focus
/// again, however much they weigh together; one that has to be read again keeps its place.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/attachment_bytes.dart';
import 'package:slimm_app/src/features/messages/providers/attachment_preview_bytes.dart';
import 'package:slimm_app/src/features/messages/providers/link_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_view.dart';
import 'package:slimm_app/src/features/messages/widgets/link_preview_thumbnail.dart';
import 'package:slimm_app/src/features/messages/widgets/proxied_image.dart';
import 'package:slimm_app/src/providers/bounded_image_decode.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/moving_gif.dart';

const _mb = 1024 * 1024;
const _count = 4;
const _side = 60;
const _column = ValueKey('column');

ImageCache get _cache => PaintingBinding.instance.imageCache;

typedef _Media = Widget Function(String id);

final Map<String, _Media> _surfaces = {
  'an attachment': (id) => AttachmentView(
    attachment: api.Attachment(
      id: id,
      filename: '$id.gif',
      contentType: 'image/gif',
      size: 5 * _mb,
    ),
  ),
  'a picture of an embed': (id) => ProxiedImage(token: id),
  'a link preview': (id) =>
      LinkPreviewThumbnail(token: id, url: 'https://example.com/$id'),
};

Future<void> _show(
  WidgetTester tester,
  _Media media,
  Future<Uint8List> Function(String id) bytes,
) async {
  SharedPreferences.setMockInitialValues({});
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        attachmentPreviewBytesProvider.overrideWith(
          (ref, key) => bytes(key.id),
        ),
        attachmentBytesProvider.overrideWith((ref, id) => bytes(id)),
        linkPreviewImageBytesProvider.overrideWith((ref, id) => bytes(id)),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              key: _column,
              children: [for (var i = 0; i < _count; i++) media('gif-$i')],
            ),
          ),
        ),
      ),
    ),
  );
}

final _drawn = find.byWidgetPredicate((w) => w is RawImage && w.image != null);

Future<void> _untilAllDrawn(WidgetTester tester) async {
  for (var i = 0; i < 400; i++) {
    if (_drawn.evaluate().length == _count) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  fail('the gifs never decoded');
}

/// What plays each gif; another one means it started again.
List<Object?> _players(WidgetTester tester) => [
  for (final image in tester.widgetList<Image>(
    find.byWidgetPredicate((w) => w is Image && w.image is SizedPicture),
  ))
    image.image.resolve(ImageConfiguration.empty).completer,
];

double _height(WidgetTester tester) =>
    tester.getSize(find.byKey(_column)).height;

void _setFocused(bool focused) =>
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      focused ? AppLifecycleState.resumed : AppLifecycleState.inactive,
    );

void main() {
  setUp(() {
    _cache
      ..clear()
      ..clearLiveImages();
    addTearDown(() => _setFocused(true));
    addTearDown(() => _cache.maximumSizeBytes = 100 * _mb);
  });

  for (final MapEntry(key: name, value: media) in _surfaces.entries) {
    // The second cache is smaller than what is on screen.
    for (final cacheMb in const [100, 12]) {
      testWidgets('four gifs, each $name, go on after a focus loss with a '
          'cache of $cacheMb MB', (tester) async {
        _cache.maximumSizeBytes = cacheMb * _mb;
        final gifs = {
          for (var i = 0; i < _count; i++)
            'gif-$i': movingGif(side: _side, padding: 5 * _mb),
        };
        await _show(tester, media, (id) async => gifs[id]!);
        await _untilAllDrawn(tester);
        final (height, players) = (_height(tester), _players(tester));
        expect(players.toSet(), hasLength(_count));

        _setFocused(false);
        await tester.pump();
        await tester.pump();
        expect(_drawn, findsNWidgets(_count));

        _setFocused(true);
        await tester.pump();
        expect(_drawn, findsNWidgets(_count));
        expect(_height(tester), height);
        final after = _players(tester);
        for (var i = 0; i < _count; i++) {
          expect(identical(after[i], players[i]), isTrue, reason: 'gif $i');
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
    }

    testWidgets('$name read again keeps its place', (tester) async {
      final gifs = {
        for (var i = 0; i < _count; i++) 'gif-$i': movingGif(side: _side),
      };
      await _show(tester, media, (id) async => gifs[id]!);
      await _untilAllDrawn(tester);
      final height = _height(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      _cache.clear();

      final reads = {for (final id in gifs.keys) id: Completer<Uint8List>()};
      await _show(tester, media, (id) => reads[id]!.future);
      await tester.pump();
      expect(_height(tester), height, reason: 'while it is read');
      for (final MapEntry(key: id, value: read) in reads.entries) {
        read.complete(Uint8List.fromList(gifs[id]!));
      }
      await tester.pump();
      await tester.pump();
      expect(_drawn, findsNothing);
      expect(_height(tester), height, reason: 'while it is decoded');
      await _untilAllDrawn(tester);
      expect(_height(tester), height);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
}
