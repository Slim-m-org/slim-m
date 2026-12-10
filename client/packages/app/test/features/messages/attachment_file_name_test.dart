// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A long generated attachment name is cut in the middle, so the caption keeps
/// its size on one line, and the full name stays on the tooltip and semantics.
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/messages/providers/attachment_bytes.dart';
import 'package:slimm_app/src/features/messages/providers/attachment_preview_bytes.dart';
import 'package:slimm_app/src/features/messages/widgets/attachment_view.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/async_wait.dart';

const _name =
    'b14a5232e2c2eb653f5a529687f7fd7cd4362d4c910b67f5bf2718f6ad8ab450_exif.jpg';

const _png = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

const _image = api.Attachment(
  id: 'a1',
  filename: _name,
  contentType: 'image/png',
  size: 1572864,
);

const _file = api.Attachment(
  id: 'a2',
  filename: _name,
  contentType: 'application/pdf',
  size: 1572864,
);

Future<void> _pump(
  WidgetTester tester,
  api.Attachment attachment,
  double width,
) async {
  tester.view.physicalSize = Size(width, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        attachmentBytesProvider(
          attachment.id,
        ).overrideWith((ref) async => Uint8List.fromList(_png)),
        attachmentPreviewBytesProvider.overrideWith(
          (ref, key) async => Uint8List.fromList(_png),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(body: AttachmentView(attachment: attachment)),
      ),
    ),
  );
  await pumpFrames(tester);
}

void main() {
  final cases = {360.0: 'b14a52…exif.jpg', 1024.0: 'b14a5232e2…_exif.jpg'};
  for (final MapEntry(key: width, value: short) in cases.entries) {
    testWidgets('an image caption is the short name and size on one line at '
        '${width.toInt()} px', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _image, width);

      final caption = find.textContaining(short);
      expect(caption, findsOneWidget);
      expect(tester.widget<Text>(caption).data, endsWith(' · 1.5 MB'));
      expect(find.textContaining(_name), findsNothing);
      expect(tester.getSize(caption).height, lessThan(20));
      expect(find.byTooltip('$_name · 1.5 MB'), findsOneWidget);
      expect(find.bySemanticsLabel('$_name · 1.5 MB'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a file chip shows the short name at ${width.toInt()} px', (
      tester,
    ) async {
      await _pump(tester, _file, width);

      expect(find.text(short), findsOneWidget);
      expect(find.byTooltip(_name), findsOneWidget);
    });
  }
}
