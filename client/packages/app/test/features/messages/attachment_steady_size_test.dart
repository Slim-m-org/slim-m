// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture scrolled back to keeps its height while its file is read again
/// and decoded, and a gif shows its still until it moves.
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
import 'package:slimm_app/src/features/messages/widgets/attachment_view.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/declared_size_png.dart';
import '../../support/moving_gif.dart';
import '../../support/plain_jpeg.dart';

const _row = ValueKey('row');

/// The files of one attachment, each answered when the test says so.
class _Files {
  Completer<Uint8List> preview = Completer();
  Completer<Uint8List> original = Completer();
}

class _Chat {
  _Chat(this.tester, this.attachment, this.files);

  final WidgetTester tester;
  final api.Attachment attachment;
  final _Files files;

  late final _container = ProviderContainer(
    overrides: [
      preferencesProvider.overrideWith(
        (ref) => SharedPreferences.getInstance(),
      ),
      attachmentPreviewBytesProvider.overrideWith((ref, key) {
        ref.keepAlive();
        return files.preview.future;
      }),
      attachmentBytesProvider(attachment.id).overrideWith((ref) {
        ref.keepAlive();
        return files.original.future;
      }),
    ],
  );

  Future<void> show() async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: _container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: AttachmentView(key: _row, attachment: attachment),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> leave() => tester.pumpWidget(const SizedBox());

  double get height => tester.getSize(find.byKey(_row)).height;

  Iterable<RawImage> get _drawn => tester.widgetList<RawImage>(
    find.byWidgetPredicate((w) => w is RawImage && w.image != null),
  );

  bool get showsPicture => _drawn.isNotEmpty;

  /// Lets real decoding happen until a picture [width] wide is drawn alone.
  Future<void> decoded(int width) async {
    for (var i = 0; i < 300; i++) {
      final drawn = _drawn.toList();
      if (drawn.length == 1 && drawn.single.image!.width == width) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    fail('never drew a picture $width wide');
  }
}

void main() {
  setUp(() => PaintingBinding.instance.imageCache.clear());

  for (final (name, file, width) in [
    ('wide', solidPng(300, 120), 300),
    ('tall', solidPng(90, 1200), 90),
    ('tiny', solidPng(3, 3), 3),
    ('turned', plainJpeg(300, 120, orientation: 6), 120),
  ]) {
    testWidgets('a $name photo keeps its height while it comes back', (
      tester,
    ) async {
      final photo = api.Attachment(
        id: 'steady-$name',
        filename: 'photo.png',
        contentType: 'image/png',
        size: 4000,
      );
      final first = _Files()
        ..preview.complete(file)
        ..original.complete(file);
      final seen = _Chat(tester, photo, first);
      await seen.show();
      await seen.decoded(width);
      final before = seen.height;

      await seen.leave();
      PaintingBinding.instance.imageCache.clear();
      final chat = _Chat(tester, photo, _Files());
      await chat.show();
      await tester.pump();
      expect(find.text('Loading'), findsOneWidget);
      expect(chat.height, before, reason: 'while its file is read');

      chat.files.preview.complete(Uint8List.fromList(file));
      await tester.pump();
      await tester.pump();
      expect(chat.showsPicture, isFalse);
      expect(chat.height, before, reason: 'while it is decoded');

      await chat.decoded(width);
      expect(chat.height, before);
    });
  }

  testWidgets('a gif let go while away shows its still at once, then moves', (
    tester,
  ) async {
    const loop = api.Attachment(
      id: 'steady-gif',
      filename: 'loop.gif',
      contentType: 'image/gif',
      size: 4000000,
    );
    final still = solidPng(120, 120);
    final moving = movingGif(side: 120);
    final files = _Files()..preview.complete(still);
    final chat = _Chat(tester, loop, files);
    await chat.show();
    await chat.decoded(120);
    final before = chat.height;
    files.original.complete(moving);
    await tester.pump();
    await tester.pump();
    final animation = tester
        .widget<Image>(
          find.byWidgetPredicate(
            (w) => w is Image && w.semanticLabel == loop.filename,
          ),
        )
        .image;
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    await chat.leave();
    expect(await animation.evict(), isTrue);

    await chat.show();
    expect(chat.showsPicture, isTrue, reason: 'the still, never a blank');
    expect(chat.height, before);
    await chat.decoded(120);
    expect(chat.height, before);
    await chat.leave();
  });
}
