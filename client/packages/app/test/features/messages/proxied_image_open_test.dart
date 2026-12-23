// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A picture from elsewhere on a bot's message opens in the viewer, from the
/// bytes that are here already: no attachment has it.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/attachment_bytes.dart';
import 'package:slimm_app/src/features/messages/providers/link_preview.dart';
import 'package:slimm_app/src/features/messages/widgets/embed_card.dart';
import 'package:slimm_app/src/features/messages/widgets/fullscreen_image_viewer.dart';
import 'package:slimm_app/src/features/messages/widgets/proxied_image.dart';

import 'message_row_harness.dart';

final _png = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
  ),
);

Future<List<String>> _pump(WidgetTester tester, Uint8List? bytes) async {
  final asked = <String>[];
  await tester.pumpWidget(
    harness(
      const EmbedCard(
        embed: api.Embed(
          title: 'Now playing',
          thumbnailToken: 'small',
          imageToken: 'large',
        ),
      ),
      overrides: [
        linkPreviewImageBytesProvider.overrideWith((ref, token) async => bytes),
        attachmentBytesProvider.overrideWith((ref, id) {
          asked.add(id);
          return Future.error(StateError('no attachment'));
        }),
      ],
    ),
  );
  await _settle(tester);
  return asked;
}

/// A picture decodes outside the test's own clock.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  final viewer = find.bySubtype<FullscreenImageViewer>();

  testWidgets('both pictures of an embed open, and close again', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final asked = await _pump(tester, _png);
    final pictures = find.bySemanticsLabel('Picture');
    expect(pictures, findsNWidgets(2));
    for (var i = 0; i < 2; i++) {
      await tester.tap(pictures.at(i));
      await _settle(tester);
      expect(tester.widget<FullscreenImageViewer>(viewer).bytes, _png);
      expect(find.text('picture.png'), findsOneWidget);
      expect(find.textContaining('Could not'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Close image'));
      await _settle(tester);
      expect(viewer, findsNothing);
    }
    expect(asked, isEmpty);
    semantics.dispose();
  });

  testWidgets('the viewer names it by what it shows', (tester) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      harness(
        const ProxiedImage(token: 'cat', description: 'A cat / on a mat?'),
        overrides: [
          linkPreviewImageBytesProvider.overrideWith(
            (ref, token) async => _png,
          ),
        ],
      ),
    );
    await _settle(tester);
    await tester.tap(find.bySemanticsLabel('A cat / on a mat?'));
    await _settle(tester);
    expect(find.text('A cat   on a mat.png'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('one that did not come is nothing to open', (tester) async {
    final semantics = tester.ensureSemantics();
    await _pump(tester, null);
    expect(find.bySemanticsLabel('Picture'), findsNothing);
    semantics.dispose();
  });
}
